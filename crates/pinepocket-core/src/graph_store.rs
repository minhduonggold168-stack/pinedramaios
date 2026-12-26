use std::path::Path;

use chrono::Utc;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::error::PineError;
use crate::opsec::scrub_secrets_and_pii;
use crate::receipts::{
    verify_receipt_integrity, Receipt, ReceiptStatus, ReceiptVerificationResult,
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssetNode {
    pub id: String,
    pub kind: String,
    pub name: String,
    pub path_or_uri: String,
    pub compartment_id: String,
    pub sha256: Option<String>,
    pub metadata_json: String,
    pub excluded_from_backup: bool,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AssetEdge {
    pub id: String,
    pub from_asset_id: String,
    pub to_asset_id: String,
    pub relation: String,
    pub created_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecutionStep {
    pub id: String,
    pub plan_id: String,
    pub step_index: i32,
    pub intent: String,
    pub worker: String,
    pub status: String,
    pub duration_ms: i64,
    pub receipt_id: Option<String>,
    pub error_code: Option<String>,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GraphStats {
    pub assets: i64,
    pub asset_edges: i64,
    pub receipts: i64,
    pub execution_steps: i64,
}

pub struct GraphStore {
    conn: Connection,
}

impl GraphStore {
    pub fn open(path: &Path) -> Result<Self, PineError> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        let conn = Connection::open(path)?;
        let store = Self { conn };
        store.init_schema()?;
        Ok(store)
    }

    pub fn open_in_memory() -> Result<Self, PineError> {
        let conn = Connection::open_in_memory()?;
        let store = Self { conn };
        store.init_schema()?;
        Ok(store)
    }

    fn init_schema(&self) -> Result<(), PineError> {
        self.conn.execute_batch(
            "
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS assets (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                name TEXT NOT NULL,
                path_or_uri TEXT NOT NULL,
                compartment_id TEXT NOT NULL,
                sha256 TEXT,
                metadata_json TEXT NOT NULL,
                excluded_from_backup INTEGER NOT NULL DEFAULT 1,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS asset_edges (
                id TEXT PRIMARY KEY,
                from_asset_id TEXT NOT NULL,
                to_asset_id TEXT NOT NULL,
                relation TEXT NOT NULL,
                created_at TEXT NOT NULL,
                FOREIGN KEY (from_asset_id) REFERENCES assets(id) ON DELETE CASCADE,
                FOREIGN KEY (to_asset_id) REFERENCES assets(id) ON DELETE CASCADE
            );

            CREATE TABLE IF NOT EXISTS receipts (
                receipt_id TEXT PRIMARY KEY,
                timestamp_utc TEXT NOT NULL,
                tool_name TEXT NOT NULL,
                sanitized_params_json TEXT NOT NULL,
                status TEXT NOT NULL,
                exit_code INTEGER NOT NULL,
                artifact_sha256 TEXT NOT NULL,
                receipt_hash TEXT NOT NULL,
                summary TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS execution_steps (
                id TEXT PRIMARY KEY,
                plan_id TEXT NOT NULL,
                step_index INTEGER NOT NULL,
                intent TEXT NOT NULL,
                worker TEXT NOT NULL,
                status TEXT NOT NULL,
                duration_ms INTEGER NOT NULL DEFAULT 0,
                receipt_id TEXT,
                error_code TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_assets_kind ON assets(kind);
            CREATE INDEX IF NOT EXISTS idx_steps_plan ON execution_steps(plan_id, step_index);
            CREATE INDEX IF NOT EXISTS idx_receipts_ts ON receipts(timestamp_utc DESC);
            ",
        )?;
        Ok(())
    }

    pub fn upsert_asset(&self, asset: &AssetNode) -> Result<AssetNode, PineError> {
        let now = Utc::now().to_rfc3339();
        let id = if asset.id.trim().is_empty() {
            format!("asset_{}", Uuid::new_v4().simple())
        } else {
            asset.id.trim().to_string()
        };
        let created_at = if asset.created_at.trim().is_empty() {
            now.clone()
        } else {
            asset.created_at.clone()
        };
        let safe_meta = scrub_secrets_and_pii(&asset.metadata_json);
        let safe_uri = scrub_secrets_and_pii(&asset.path_or_uri);

        self.conn.execute(
            "INSERT INTO assets (
                id, kind, name, path_or_uri, compartment_id, sha256,
                metadata_json, excluded_from_backup, created_at, updated_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
             ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                name = excluded.name,
                path_or_uri = excluded.path_or_uri,
                compartment_id = excluded.compartment_id,
                sha256 = excluded.sha256,
                metadata_json = excluded.metadata_json,
                excluded_from_backup = excluded.excluded_from_backup,
                updated_at = excluded.updated_at",
            params![
                id,
                asset.kind.trim(),
                asset.name.trim(),
                safe_uri,
                asset.compartment_id.trim(),
                asset.sha256,
                safe_meta,
                if asset.excluded_from_backup { 1 } else { 0 },
                created_at,
                now
            ],
        )?;

        Ok(AssetNode {
            id,
            kind: asset.kind.trim().to_string(),
            name: asset.name.trim().to_string(),
            path_or_uri: safe_uri,
            compartment_id: asset.compartment_id.trim().to_string(),
            sha256: asset.sha256.clone(),
            metadata_json: safe_meta,
            excluded_from_backup: asset.excluded_from_backup,
            created_at,
            updated_at: now,
        })
    }

    pub fn link_assets(
        &self,
        from_asset_id: &str,
        to_asset_id: &str,
        relation: &str,
    ) -> Result<AssetEdge, PineError> {
        let edge = AssetEdge {
            id: format!("edge_{}", Uuid::new_v4().simple()),
            from_asset_id: from_asset_id.trim().to_string(),
            to_asset_id: to_asset_id.trim().to_string(),
            relation: relation.trim().to_string(),
            created_at: Utc::now().to_rfc3339(),
        };
        self.conn.execute(
            "INSERT INTO asset_edges (id, from_asset_id, to_asset_id, relation, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5)",
            params![
                edge.id,
                edge.from_asset_id,
                edge.to_asset_id,
                edge.relation,
                edge.created_at
            ],
        )?;
        Ok(edge)
    }

    pub fn list_assets(&self, kind_filter: Option<&str>) -> Result<Vec<AssetNode>, PineError> {
        let sql = if kind_filter.is_some() {
            "SELECT id, kind, name, path_or_uri, compartment_id, sha256,
                    metadata_json, excluded_from_backup, created_at, updated_at
             FROM assets WHERE kind = ?1 ORDER BY updated_at DESC"
        } else {
            "SELECT id, kind, name, path_or_uri, compartment_id, sha256,
                    metadata_json, excluded_from_backup, created_at, updated_at
             FROM assets ORDER BY updated_at DESC"
        };
        let mut stmt = self.conn.prepare(sql)?;
        let map_row = |row: &rusqlite::Row<'_>| -> rusqlite::Result<AssetNode> {
            Ok(AssetNode {
                id: row.get(0)?,
                kind: row.get(1)?,
                name: row.get(2)?,
                path_or_uri: row.get(3)?,
                compartment_id: row.get(4)?,
                sha256: row.get(5)?,
                metadata_json: row.get(6)?,
                excluded_from_backup: row.get::<_, i64>(7)? != 0,
                created_at: row.get(8)?,
                updated_at: row.get(9)?,
            })
        };
        let mut out = Vec::new();
        if let Some(kind) = kind_filter {
            let rows = stmt.query_map(params![kind], map_row)?;
            for item in rows {
                out.push(item?);
            }
        } else {
            let rows = stmt.query_map([], map_row)?;
            for item in rows {
                out.push(item?);
            }
        }
        Ok(out)
    }

    pub fn list_asset_edges(&self, asset_id: Option<&str>) -> Result<Vec<AssetEdge>, PineError> {
        let sql = if asset_id.is_some() {
            "SELECT id, from_asset_id, to_asset_id, relation, created_at
             FROM asset_edges WHERE from_asset_id = ?1 OR to_asset_id = ?1 ORDER BY created_at DESC"
        } else {
            "SELECT id, from_asset_id, to_asset_id, relation, created_at
             FROM asset_edges ORDER BY created_at DESC"
        };
        let mut stmt = self.conn.prepare(sql)?;
        let map_row = |row: &rusqlite::Row<'_>| -> rusqlite::Result<AssetEdge> {
            Ok(AssetEdge {
                id: row.get(0)?,
                from_asset_id: row.get(1)?,
                to_asset_id: row.get(2)?,
                relation: row.get(3)?,
                created_at: row.get(4)?,
            })
        };
        let mut out = Vec::new();
        if let Some(id) = asset_id {
            let rows = stmt.query_map(params![id], map_row)?;
            for item in rows {
                out.push(item?);
            }
        } else {
            let rows = stmt.query_map([], map_row)?;
            for item in rows {
                out.push(item?);
            }
        }
        Ok(out)
    }

    /// Inserts an immutable receipt. Existing receipt IDs cannot be overwritten.
    pub fn insert_receipt(&self, receipt: &Receipt) -> Result<(), PineError> {
        if !verify_receipt_integrity(receipt) {
            return Err(PineError::InvalidInput(
                "Receipt SHA-256 hash không khớp nội dung.".to_string(),
            ));
        }
        self.conn.execute(
            "INSERT INTO receipts (
                receipt_id, timestamp_utc, tool_name, sanitized_params_json,
                status, exit_code, artifact_sha256, receipt_hash, summary
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                receipt.receipt_id,
                receipt.timestamp_utc,
                receipt.tool_name,
                receipt.sanitized_params_json,
                receipt.status.as_str(),
                receipt.exit_code,
                receipt.artifact_sha256,
                receipt.receipt_hash,
                receipt.summary
            ],
        )?;
        Ok(())
    }

    pub fn get_receipt(&self, receipt_id: &str) -> Result<Option<Receipt>, PineError> {
        let mut stmt = self.conn.prepare(
            "SELECT receipt_id, timestamp_utc, tool_name, sanitized_params_json,
                    status, exit_code, artifact_sha256, receipt_hash, summary
             FROM receipts WHERE receipt_id = ?1",
        )?;
        let row = stmt
            .query_row(params![receipt_id], |r| {
                let status_raw: String = r.get(4)?;
                let status = ReceiptStatus::parse_strict(&status_raw).ok_or_else(|| {
                    rusqlite::Error::FromSqlConversionFailure(
                        4,
                        rusqlite::types::Type::Text,
                        Box::new(std::io::Error::new(
                            std::io::ErrorKind::InvalidData,
                            format!("Invalid receipt status: {status_raw}"),
                        )),
                    )
                })?;
                Ok(Receipt {
                    receipt_id: r.get(0)?,
                    timestamp_utc: r.get(1)?,
                    tool_name: r.get(2)?,
                    sanitized_params_json: r.get(3)?,
                    status,
                    exit_code: r.get(5)?,
                    artifact_sha256: r.get(6)?,
                    receipt_hash: r.get(7)?,
                    summary: r.get(8)?,
                })
            })
            .optional()?;
        Ok(row)
    }

    pub fn list_receipts(&self, limit: usize) -> Result<Vec<Receipt>, PineError> {
        let bounded = limit.clamp(1, 500) as i64;
        let mut stmt = self.conn.prepare(
            "SELECT receipt_id, timestamp_utc, tool_name, sanitized_params_json,
                    status, exit_code, artifact_sha256, receipt_hash, summary
             FROM receipts ORDER BY timestamp_utc DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![bounded], |r| {
            let status_raw: String = r.get(4)?;
            let status = ReceiptStatus::parse_strict(&status_raw).ok_or_else(|| {
                rusqlite::Error::FromSqlConversionFailure(
                    4,
                    rusqlite::types::Type::Text,
                    Box::new(std::io::Error::new(
                        std::io::ErrorKind::InvalidData,
                        format!("Invalid receipt status: {status_raw}"),
                    )),
                )
            })?;
            Ok(Receipt {
                receipt_id: r.get(0)?,
                timestamp_utc: r.get(1)?,
                tool_name: r.get(2)?,
                sanitized_params_json: r.get(3)?,
                status,
                exit_code: r.get(5)?,
                artifact_sha256: r.get(6)?,
                receipt_hash: r.get(7)?,
                summary: r.get(8)?,
            })
        })?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item?);
        }
        Ok(out)
    }

    /// ARTEX anti-hallucination gate: UI may only report "Đã xong" when every claimed receipt ID exists, passes hash verification, and succeeded.
    pub fn verify_claimed_receipts(
        &self,
        claimed_ids: &[String],
    ) -> Result<ReceiptVerificationResult, PineError> {
        if claimed_ids.is_empty() {
            return Ok(ReceiptVerificationResult {
                verified: false,
                checked_ids: Vec::new(),
                valid_ids: Vec::new(),
                missing_or_invalid_ids: Vec::new(),
                reason: "Không có Receipt thật — cấm xác nhận hoàn tất (unverified_no_receipt)."
                    .to_string(),
            });
        }
        let mut valid_ids = Vec::new();
        let mut missing_or_invalid_ids = Vec::new();
        for id in claimed_ids {
            match self.get_receipt(id)? {
                Some(rcpt)
                    if verify_receipt_integrity(&rcpt)
                        && rcpt.status == ReceiptStatus::Success
                        && rcpt.exit_code == 0 =>
                {
                    valid_ids.push(id.clone());
                }
                _ => missing_or_invalid_ids.push(id.clone()),
            }
        }
        let verified = missing_or_invalid_ids.is_empty() && !valid_ids.is_empty();
        let reason = if verified {
            format!("Đã xác thực {}/{} Receipt SHA-256.", valid_ids.len(), claimed_ids.len())
        } else {
            format!(
                "Chưa xác thực: thiếu/lỗi {} Receipt ({}).",
                missing_or_invalid_ids.len(),
                missing_or_invalid_ids.join(", ")
            )
        };
        Ok(ReceiptVerificationResult {
            verified,
            checked_ids: claimed_ids.to_vec(),
            valid_ids,
            missing_or_invalid_ids,
            reason,
        })
    }

    pub fn record_execution_step(&self, step: &ExecutionStep) -> Result<ExecutionStep, PineError> {
        let now = Utc::now().to_rfc3339();
        let id = if step.id.trim().is_empty() {
            format!("step_{}", Uuid::new_v4().simple())
        } else {
            step.id.trim().to_string()
        };
        let created_at = if step.created_at.trim().is_empty() {
            now.clone()
        } else {
            step.created_at.clone()
        };
        let safe_intent = scrub_secrets_and_pii(&step.intent);

        self.conn.execute(
            "INSERT INTO execution_steps (
                id, plan_id, step_index, intent, worker, status,
                duration_ms, receipt_id, error_code, created_at, updated_at
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            params![
                id,
                step.plan_id.trim(),
                step.step_index,
                safe_intent,
                step.worker.trim(),
                step.status.trim(),
                step.duration_ms.max(0),
                step.receipt_id,
                step.error_code,
                created_at,
                now
            ],
        )?;

        Ok(ExecutionStep {
            id,
            plan_id: step.plan_id.trim().to_string(),
            step_index: step.step_index,
            intent: safe_intent,
            worker: step.worker.trim().to_string(),
            status: step.status.trim().to_string(),
            duration_ms: step.duration_ms.max(0),
            receipt_id: step.receipt_id.clone(),
            error_code: step.error_code.clone(),
            created_at,
            updated_at: now,
        })
    }

    pub fn update_execution_step(
        &self,
        step_id: &str,
        status: &str,
        duration_ms: i64,
        receipt_id: Option<&str>,
        error_code: Option<&str>,
    ) -> Result<bool, PineError> {
        let now = Utc::now().to_rfc3339();
        let changed = self.conn.execute(
            "UPDATE execution_steps
             SET status = ?1, duration_ms = ?2, receipt_id = ?3, error_code = ?4, updated_at = ?5
             WHERE id = ?6",
            params![status.trim(), duration_ms.max(0), receipt_id, error_code, now, step_id],
        )?;
        Ok(changed > 0)
    }

    pub fn list_execution_steps(&self, plan_id: Option<&str>) -> Result<Vec<ExecutionStep>, PineError> {
        let sql = if plan_id.is_some() {
            "SELECT id, plan_id, step_index, intent, worker, status,
                    duration_ms, receipt_id, error_code, created_at, updated_at
             FROM execution_steps WHERE plan_id = ?1 ORDER BY step_index ASC"
        } else {
            "SELECT id, plan_id, step_index, intent, worker, status,
                    duration_ms, receipt_id, error_code, created_at, updated_at
             FROM execution_steps ORDER BY updated_at DESC LIMIT 200"
        };
        let mut stmt = self.conn.prepare(sql)?;
        let map_row = |row: &rusqlite::Row<'_>| -> rusqlite::Result<ExecutionStep> {
            Ok(ExecutionStep {
                id: row.get(0)?,
                plan_id: row.get(1)?,
                step_index: row.get(2)?,
                intent: row.get(3)?,
                worker: row.get(4)?,
                status: row.get(5)?,
                duration_ms: row.get(6)?,
                receipt_id: row.get(7)?,
                error_code: row.get(8)?,
                created_at: row.get(9)?,
                updated_at: row.get(10)?,
            })
        };
        let mut out = Vec::new();
        if let Some(pid) = plan_id {
            let rows = stmt.query_map(params![pid], map_row)?;
            for item in rows {
                out.push(item?);
            }
        } else {
            let rows = stmt.query_map([], map_row)?;
            for item in rows {
                out.push(item?);
            }
        }
        Ok(out)
    }

    pub fn stats(&self) -> Result<GraphStats, PineError> {
        let assets: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM assets", [], |r| r.get(0))?;
        let asset_edges: i64 =
            self.conn
                .query_row("SELECT COUNT(*) FROM asset_edges", [], |r| r.get(0))?;
        let receipts: i64 = self
            .conn
            .query_row("SELECT COUNT(*) FROM receipts", [], |r| r.get(0))?;
        let execution_steps: i64 =
            self.conn
                .query_row("SELECT COUNT(*) FROM execution_steps", [], |r| r.get(0))?;
        Ok(GraphStats {
            assets,
            asset_edges,
            receipts,
            execution_steps,
        })
    }
}
