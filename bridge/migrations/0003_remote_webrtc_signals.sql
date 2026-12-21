-- Idempotent D1 migration for PinePlay v0.7 WebRTC Remote Screen Signaling
-- NEVER store video frames or screenshots in D1; signals hold SDP/ICE text only (max 16 KB, TTL 60s).
-- Preserves all existing tables intact.

CREATE TABLE IF NOT EXISTS remote_webrtc_signals (
  signal_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  sender TEXT NOT NULL,
  target TEXT NOT NULL,
  kind TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_remote_signals_lookup
  ON remote_webrtc_signals(user_id, target, expires_at);
