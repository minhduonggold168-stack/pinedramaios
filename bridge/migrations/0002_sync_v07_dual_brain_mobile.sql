-- Idempotent D1 migration for PinePlay v0.7 Dual-Brain & Mobile Sync
-- Preserves 100% compatibility with existing tables:
--   app_config, users, sessions, user_sync_items, router_logs, router_feedback
-- Do NOT run against --remote automatically; review and run manually when ready.

CREATE TABLE IF NOT EXISTS router_logs (
  id TEXT PRIMARY KEY,
  created_at TEXT NOT NULL,
  session_id TEXT,
  source_app TEXT,
  model TEXT,
  model_version TEXT,
  user_text TEXT NOT NULL,
  route TEXT,
  phu_dinh TEXT,
  latency_ms REAL,
  llm_latency_ms REAL,
  prompt_tokens INTEGER,
  completion_tokens INTEGER,
  think_raw TEXT,
  raw_llm_output TEXT,
  decision_action TEXT,
  decision_requires_confirm INTEGER DEFAULT 0,
  decision_json TEXT,
  error TEXT,
  extra_json TEXT,
  user_feedback TEXT,
  corrected_decision_json TEXT,
  corrected_think TEXT
);

CREATE TABLE IF NOT EXISTS router_feedback (
  feedback_id TEXT PRIMARY KEY,
  log_id TEXT NOT NULL,
  created_at TEXT NOT NULL,
  feedback TEXT NOT NULL,
  corrected_decision_json TEXT,
  corrected_think TEXT,
  note TEXT
);

CREATE TABLE IF NOT EXISTS router_log_meta (
  log_id TEXT PRIMARY KEY,
  schema_version INTEGER NOT NULL DEFAULT 2,
  source_device TEXT NOT NULL DEFAULT 'pc',
  hw_tier TEXT,
  brain_mode TEXT,
  risk_tier TEXT,
  free_ram_mb INTEGER,
  model_version TEXT,
  shadow_mismatch TEXT,
  extra_json TEXT,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS remote_device_commands (
  command_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  schema_version INTEGER NOT NULL DEFAULT 2,
  source_device TEXT NOT NULL DEFAULT 'mobile',
  action TEXT NOT NULL,
  args_json TEXT NOT NULL,
  risk_tier TEXT NOT NULL,
  requires_confirm INTEGER NOT NULL DEFAULT 1,
  status TEXT NOT NULL DEFAULT 'pending_confirm',
  result_text TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_router_logs_created_at ON router_logs(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_router_feedback_log_id ON router_feedback(log_id);
CREATE INDEX IF NOT EXISTS idx_router_log_meta_source ON router_log_meta(source_device, hw_tier);
CREATE INDEX IF NOT EXISTS idx_remote_cmd_user_status ON remote_device_commands(user_id, status, updated_at DESC);
