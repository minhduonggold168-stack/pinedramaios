use thiserror::Error;

#[derive(Debug, Error)]
pub enum PineError {
    #[error("Invalid input: {0}")]
    InvalidInput(String),

    #[error("Storage error: {0}")]
    Storage(String),

    #[error("Blocked by policy: {0}")]
    BlockedByPolicy(String),

    #[error("Blocked in Air-Gapped mode: {0}")]
    AirGappedBlocked(String),

    #[error("Scope violation: {0}")]
    ScopeViolation(String),

    #[error("Budget exceeded: {0}")]
    BudgetExceeded(String),

    #[error("Retry limit exhausted: {0}")]
    RetryExhausted(String),

    #[error("Metadata scrub error: {0}")]
    MetadataScrub(String),

    #[error("Serialization error: {0}")]
    Serialization(String),

    #[error("I/O error: {0}")]
    Io(String),

    #[error("Not found: {0}")]
    NotFound(String),
}

impl From<serde_json::Error> for PineError {
    fn from(value: serde_json::Error) -> Self {
        Self::Serialization(value.to_string())
    }
}

impl From<rusqlite::Error> for PineError {
    fn from(value: rusqlite::Error) -> Self {
        Self::Storage(value.to_string())
    }
}

impl From<std::io::Error> for PineError {
    fn from(value: std::io::Error) -> Self {
        Self::Io(value.to_string())
    }
}

impl From<url::ParseError> for PineError {
    fn from(value: url::ParseError) -> Self {
        Self::InvalidInput(value.to_string())
    }
}
