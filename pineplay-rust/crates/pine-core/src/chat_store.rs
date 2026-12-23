use std::path::Path;
use std::sync::Mutex;

use chrono::Utc;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::types::CoreError;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InlineMediaItem {
    pub kind: String, // "video" | "audio" | "image" | "glb" | "svg"
    pub path: String,
    pub label: String,
    #[serde(default)]
    pub tool_name: String,
    #[serde(default)]
    pub preview_path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChatSessionRecord {
    pub id: String,
    pub title: String,
    pub pinned: bool,
    pub status: String, // "idle" | "running" | "pending_confirm" | "error"
    pub created_at: String,
    pub updated_at: String,
    #[serde(default)]
    pub message_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChatMessageRecord {
    pub id: String,
    pub session_id: String,
    pub role: String,
    pub content: String,
    pub attachments: Vec<String>,
    pub inline_media: Vec<InlineMediaItem>,
    pub created_at: String,
}

pub struct ChatStore {
    conn: Mutex<Connection>,
}

impl ChatStore {
    pub fn open(db_path: impl AsRef<Path>) -> Result<Self, CoreError> {
        let p = db_path.as_ref();
        if let Some(parent) = p.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let conn = Connection::open(p)
            .map_err(|e| CoreError::SchemaLoad(format!("Mở SQLite `{}` thất bại: {e}", p.display())))?;
        let store = Self {
            conn: Mutex::new(conn),
        };
        store.init_schema()?;
        Ok(store)
    }

    pub fn open_in_memory() -> Result<Self, CoreError> {
        let conn = Connection::open_in_memory()
            .map_err(|e| CoreError::SchemaLoad(format!("Mở SQLite memory thất bại: {e}")))?;
        let store = Self {
            conn: Mutex::new(conn),
        };
        store.init_schema()?;
        Ok(store)
    }

    fn init_schema(&self) -> Result<(), CoreError> {
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA busy_timeout = 5000;
             PRAGMA foreign_keys = ON;
             CREATE TABLE IF NOT EXISTS chat_sessions (
                 id TEXT PRIMARY KEY,
                 title TEXT NOT NULL,
                 pinned INTEGER NOT NULL DEFAULT 0,
                 status TEXT NOT NULL DEFAULT 'idle',
                 created_at TEXT NOT NULL,
                 updated_at TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS chat_messages (
                 id TEXT PRIMARY KEY,
                 session_id TEXT NOT NULL,
                 role TEXT NOT NULL,
                 content TEXT NOT NULL,
                 attachments_json TEXT NOT NULL DEFAULT '[]',
                 inline_media_json TEXT NOT NULL DEFAULT '[]',
                 created_at TEXT NOT NULL,
                 FOREIGN KEY (session_id) REFERENCES chat_sessions(id) ON DELETE CASCADE
             );
             CREATE INDEX IF NOT EXISTS idx_chat_messages_session ON chat_messages(session_id, created_at);",
        )
        .map_err(|e| CoreError::SchemaLoad(format!("Khởi tạo schema SQLite lỗi: {e}")))?;
        Ok(())
    }

    pub fn create_session(&self, title: &str) -> Result<ChatSessionRecord, CoreError> {
        let now = Utc::now().to_rfc3339();
        let id = format!("sess_{}", Uuid::new_v4().simple());
        let clean_title = if title.trim().is_empty() {
            "Phiên mới".to_string()
        } else {
            title.trim().chars().take(80).collect()
        };
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute(
            "INSERT INTO chat_sessions (id, title, pinned, status, created_at, updated_at) VALUES (?1, ?2, 0, 'idle', ?3, ?3)",
            params![id, clean_title, now],
        )
        .map_err(|e| CoreError::SchemaLoad(format!("Tạo phiên chat lỗi: {e}")))?;
        Ok(ChatSessionRecord {
            id,
            title: clean_title,
            pinned: false,
            status: "idle".into(),
            created_at: now.clone(),
            updated_at: now,
            message_count: 0,
        })
    }

    pub fn list_sessions(&self, query: Option<&str>) -> Result<Vec<ChatSessionRecord>, CoreError> {
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        let filter = query.unwrap_or("").trim().to_lowercase();
        let mut stmt = conn
            .prepare(
                "SELECT s.id, s.title, s.pinned, s.status, s.created_at, s.updated_at,
                        (SELECT COUNT(*) FROM chat_messages m WHERE m.session_id = s.id)
                 FROM chat_sessions s
                 ORDER BY s.pinned DESC, s.updated_at DESC",
            )
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;

        let rows = stmt
            .query_map([], |row| {
                let pinned_i: i64 = row.get(2)?;
                let count_i: i64 = row.get(6)?;
                Ok(ChatSessionRecord {
                    id: row.get(0)?,
                    title: row.get(1)?,
                    pinned: pinned_i != 0,
                    status: row.get(3)?,
                    created_at: row.get(4)?,
                    updated_at: row.get(5)?,
                    message_count: count_i.max(0) as usize,
                })
            })
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;

        let mut out = Vec::new();
        for item in rows {
            let rec = item.map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
            if filter.is_empty() || rec.title.to_lowercase().contains(&filter) {
                out.push(rec);
            }
        }
        Ok(out)
    }

    pub fn rename_session(&self, session_id: &str, new_title: &str) -> Result<(), CoreError> {
        let now = Utc::now().to_rfc3339();
        let clean: String = new_title.trim().chars().take(80).collect();
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute(
            "UPDATE chat_sessions SET title = ?1, updated_at = ?2 WHERE id = ?3",
            params![clean, now, session_id],
        )
        .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        Ok(())
    }

    pub fn set_pinned(&self, session_id: &str, pinned: bool) -> Result<(), CoreError> {
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute(
            "UPDATE chat_sessions SET pinned = ?1 WHERE id = ?2",
            params![if pinned { 1i64 } else { 0i64 }, session_id],
        )
        .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        Ok(())
    }

    pub fn set_status(&self, session_id: &str, status: &str) -> Result<(), CoreError> {
        let now = Utc::now().to_rfc3339();
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute(
            "UPDATE chat_sessions SET status = ?1, updated_at = ?2 WHERE id = ?3",
            params![status, now, session_id],
        )
        .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        Ok(())
    }

    pub fn delete_session(&self, session_id: &str) -> Result<(), CoreError> {
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute("DELETE FROM chat_messages WHERE session_id = ?1", params![session_id])
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        conn.execute("DELETE FROM chat_sessions WHERE id = ?1", params![session_id])
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        Ok(())
    }

    pub fn append_message(
        &self,
        session_id: &str,
        role: &str,
        content: &str,
        attachments: &[String],
        inline_media: &[InlineMediaItem],
    ) -> Result<ChatMessageRecord, CoreError> {
        let now = Utc::now().to_rfc3339();
        let id = format!("msg_{}", Uuid::new_v4().simple());
        let att_json = serde_json::to_string(attachments).unwrap_or_else(|_| "[]".into());
        let media_json = serde_json::to_string(inline_media).unwrap_or_else(|_| "[]".into());
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        conn.execute(
            "INSERT INTO chat_messages (id, session_id, role, content, attachments_json, inline_media_json, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
            params![id, session_id, role, content, att_json, media_json, now],
        )
        .map_err(|e| CoreError::SchemaLoad(format!("Lưu tin nhắn SQLite lỗi: {e}")))?;
        conn.execute(
            "UPDATE chat_sessions SET updated_at = ?1 WHERE id = ?2",
            params![now, session_id],
        )
        .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;

        Ok(ChatMessageRecord {
            id,
            session_id: session_id.to_string(),
            role: role.to_string(),
            content: content.to_string(),
            attachments: attachments.to_vec(),
            inline_media: inline_media.to_vec(),
            created_at: now,
        })
    }

    pub fn list_messages(&self, session_id: &str) -> Result<Vec<ChatMessageRecord>, CoreError> {
        let conn = self.conn.lock().map_err(|_| CoreError::SchemaLoad("SQLite lock poisoned".into()))?;
        let mut stmt = conn
            .prepare(
                "SELECT id, session_id, role, content, attachments_json, inline_media_json, created_at
                 FROM chat_messages WHERE session_id = ?1 ORDER BY rowid ASC",
            )
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        let rows = stmt
            .query_map(params![session_id], |row| {
                let att_raw: String = row.get(4)?;
                let media_raw: String = row.get(5)?;
                Ok(ChatMessageRecord {
                    id: row.get(0)?,
                    session_id: row.get(1)?,
                    role: row.get(2)?,
                    content: row.get(3)?,
                    attachments: serde_json::from_str(&att_raw).unwrap_or_default(),
                    inline_media: serde_json::from_str(&media_raw).unwrap_or_default(),
                    created_at: row.get(6)?,
                })
            })
            .map_err(|e| CoreError::SchemaLoad(e.to_string()))?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item.map_err(|e| CoreError::SchemaLoad(e.to_string()))?);
        }
        Ok(out)
    }

    /// Returns only the last `max_turns` messages (`user`/`assistant`/`tool`) for Ollama sliding window.
    pub fn recent_llm_messages(
        &self,
        session_id: &str,
        max_turns: usize,
    ) -> Result<Vec<(String, String)>, CoreError> {
        let all = self.list_messages(session_id)?;
        let limit = max_turns.max(1);
        let skip = all.len().saturating_sub(limit);
        Ok(all
            .into_iter()
            .skip(skip)
            .map(|m| (m.role, m.content))
            .collect())
    }
}
