use std::fs::File;
use std::io::Read;
use std::path::Path;

use chrono::Utc;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::error::PineError;
use crate::opsec::scrub_secrets_and_pii;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReceiptStatus {
    Success,
    Failed,
    Blocked,
    Cancelled,
}

impl ReceiptStatus {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Success => "success",
            Self::Failed => "failed",
            Self::Blocked => "blocked",
            Self::Cancelled => "cancelled",
        }
    }

    pub fn parse_strict(raw: &str) -> Option<Self> {
        match raw {
            "success" => Some(Self::Success),
            "failed" => Some(Self::Failed),
            "blocked" => Some(Self::Blocked),
            "cancelled" => Some(Self::Cancelled),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Receipt {
    pub receipt_id: String,
    pub timestamp_utc: String,
    pub tool_name: String,
    pub sanitized_params_json: String,
    pub status: ReceiptStatus,
    pub exit_code: i32,
    pub artifact_sha256: String,
    pub receipt_hash: String,
    pub summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CreateReceiptInput {
    pub tool_name: String,
    pub params_json: String,
    pub status: ReceiptStatus,
    pub exit_code: i32,
    pub artifact_sha256: Option<String>,
    pub summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReceiptVerificationResult {
    pub verified: bool,
    pub checked_ids: Vec<String>,
    pub valid_ids: Vec<String>,
    pub missing_or_invalid_ids: Vec<String>,
    pub reason: String,
}

pub fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())
}

pub fn sha256_file(path: &Path) -> Result<String, PineError> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

pub fn compute_receipt_hash(
    receipt_id: &str,
    timestamp_utc: &str,
    tool_name: &str,
    sanitized_params_json: &str,
    status: ReceiptStatus,
    exit_code: i32,
    artifact_sha256: &str,
    summary: &str,
) -> String {
    let canonical = format!(
        "{receipt_id}\n{timestamp_utc}\n{tool_name}\n{sanitized_params_json}\n{}\n{exit_code}\n{artifact_sha256}\n{summary}",
        status.as_str()
    );
    sha256_bytes(canonical.as_bytes())
}

pub fn build_receipt(input: CreateReceiptInput) -> Receipt {
    let receipt_id = format!("rcpt_{}", Uuid::new_v4().simple());
    let timestamp_utc = Utc::now().to_rfc3339();
    let tool_name = scrub_secrets_and_pii(input.tool_name.trim());
    let sanitized_params_json = scrub_secrets_and_pii(&input.params_json);
    let summary = scrub_secrets_and_pii(input.summary.trim());
    let artifact_sha256 = input
        .artifact_sha256
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| sha256_bytes(summary.as_bytes()));
    let receipt_hash = compute_receipt_hash(
        &receipt_id,
        &timestamp_utc,
        &tool_name,
        &sanitized_params_json,
        input.status,
        input.exit_code,
        &artifact_sha256,
        &summary,
    );

    Receipt {
        receipt_id,
        timestamp_utc,
        tool_name,
        sanitized_params_json,
        status: input.status,
        exit_code: input.exit_code,
        artifact_sha256,
        receipt_hash,
        summary,
    }
}

pub fn verify_receipt_integrity(receipt: &Receipt) -> bool {
    let expected = compute_receipt_hash(
        &receipt.receipt_id,
        &receipt.timestamp_utc,
        &receipt.tool_name,
        &receipt.sanitized_params_json,
        receipt.status,
        receipt.exit_code,
        &receipt.artifact_sha256,
        &receipt.summary,
    );
    !receipt.receipt_hash.is_empty() && receipt.receipt_hash == expected
}
