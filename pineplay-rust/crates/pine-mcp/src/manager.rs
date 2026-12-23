use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

pub const MCP_IDLE_SHUTDOWN_SECS: u64 = 180;

#[derive(Debug, Default)]
struct McpState {
    last_used: Option<Instant>,
    active_calls: usize,
    idle_cleanups: u64,
}

/// On-demand lifecycle tracker for MCP sidecars (`Windows-MCP`, `stealth-browser-mcp`).
/// Processes are spawned per-call and killed after reply, and idle tracking ensures
/// zero lingering state after `MCP_IDLE_SHUTDOWN_SECS`.
pub struct McpProcessManager {
    state: Mutex<McpState>,
}

impl McpProcessManager {
    pub fn global() -> &'static McpProcessManager {
        static GLOBAL: OnceLock<McpProcessManager> = OnceLock::new();
        GLOBAL.get_or_init(|| McpProcessManager {
            state: Mutex::new(McpState::default()),
        })
    }

    pub fn begin_call(&self) {
        if let Ok(mut st) = self.state.lock() {
            st.active_calls += 1;
            st.last_used = Some(Instant::now());
        }
    }

    pub fn end_call(&self) {
        if let Ok(mut st) = self.state.lock() {
            st.active_calls = st.active_calls.saturating_sub(1);
            st.last_used = Some(Instant::now());
        }
    }

    pub fn active_calls(&self) -> usize {
        self.state.lock().map(|s| s.active_calls).unwrap_or(0)
    }

    pub fn shutdown_idle_if_needed(&self, idle_secs: u64) -> bool {
        if let Ok(mut st) = self.state.lock() {
            if st.active_calls == 0 {
                if let Some(last) = st.last_used {
                    if last.elapsed() >= Duration::from_secs(idle_secs) {
                        st.last_used = None;
                        st.idle_cleanups += 1;
                        return true;
                    }
                }
            }
        }
        false
    }

    pub fn shutdown_all(&self) -> bool {
        if let Ok(mut st) = self.state.lock() {
            let had_activity = st.last_used.is_some() || st.active_calls > 0;
            st.last_used = None;
            st.idle_cleanups += 1;
            return had_activity;
        }
        false
    }
}

pub fn shutdown_idle_mcp_if_needed(idle_secs: u64) -> bool {
    McpProcessManager::global().shutdown_idle_if_needed(idle_secs)
}

pub fn shutdown_all_mcp() -> bool {
    McpProcessManager::global().shutdown_all()
}
