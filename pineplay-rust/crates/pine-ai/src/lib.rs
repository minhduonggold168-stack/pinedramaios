pub mod agent;
pub mod ollama;
pub mod parser;

pub use agent::{
    AgentError, AgentEvent, AgentOutcome, AgentRunner, ExecutedToolRecord, ToolExecutionResult,
    ToolExecutor, MAX_AGENT_STEPS, MAX_SCULTA_SELF_REPAIR_ROUNDS,
};
pub use ollama::{
    apply_sliding_window, is_vram_oom_error, CancelSignal, ChatMessage, LlmBackend, LlmError,
    LlmRequestOptions, OllamaClient, OllamaConfig, OllamaHealth, TokenCallback,
    DEFAULT_KEEP_ALIVE, DEFAULT_NUM_BATCH, DEFAULT_NUM_CTX, DEFAULT_SLIDING_WINDOW_TURNS,
    RETRY_SLIDING_WINDOW_TURNS,
};
pub use parser::{extract_media_search_call, parse_tool_calls, ParsedAssistantTurn};
