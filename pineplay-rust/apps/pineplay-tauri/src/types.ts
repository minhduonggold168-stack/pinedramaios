export type ViewId =
  | "youtube"
  | "tiktok"
  | "facebook"
  | "messenger"
  | "discord"
  | "github"
  | "prompt_video"
  | "studio"
  | "preview3d"
  | "system";

export const WEBAPP_IDS = new Set<string>([
  "youtube",
  "tiktok",
  "facebook",
  "messenger",
  "discord",
  "github",
]);

export interface WebAppSpec {
  id: string;
  label: string;
  home_url: string;
}

export type ResourceProfile = "eco" | "balanced" | "studio_full";

export interface ResourceSnapshot {
  profile: ResourceProfile;
  studio_only_mode: boolean;
  avail_phys_mb: number;
  total_phys_mb: number;
  avail_pagefile_mb: number;
  total_pagefile_mb: number;
  memory_load_pct: number;
  external_ffmpeg_active: boolean;
  external_ffmpeg_count: number;
  ollama_loaded: boolean;
  hot_webviews: number;
  max_hot_webviews: number;
  active_render: boolean;
  ram_saver_active: boolean;
  updated_at: string;
}

export interface InlineMediaItem {
  kind: "video" | "audio" | "image" | "glb" | "svg" | string;
  path: string;
  label: string;
  tool_name: string;
  preview_path?: string | null;
}

export interface ChatSessionRecord {
  id: string;
  title: string;
  pinned: boolean;
  status: string;
  created_at: string;
  updated_at: string;
  message_count: number;
}

export interface ChatMessageRecord {
  id: string;
  session_id: string;
  role: string;
  content: string;
  attachments: string[];
  inline_media: InlineMediaItem[];
  created_at: string;
}

export interface PendingConfirmation {
  id: string;
  tool_name: string;
  arguments: Record<string, unknown>;
  summary: string;
  risk_tier: string;
}

export interface AgentOutcome {
  status: "completed" | "pending_confirm" | "blocked" | "max_steps_reached" | "cancelled";
  reply: string;
  media_search?: { platform?: string; query?: string; url?: string } | null;
  pending?: PendingConfirmation;
  inline_media?: InlineMediaItem[];
  reason?: string;
  tool_name?: string;
}

export interface TimelineClip {
  clip_id: string;
  track: "video" | "audio" | "broll";
  source: string;
  in_sec: number;
  out_sec: number;
  at_sec: number;
}

export interface TimelineProject {
  project_name: string;
  width: number;
  height: number;
  fps: number;
  aspect_ratio: string;
  clips: TimelineClip[];
}

export interface HealthCard {
  id: string;
  name: string;
  ok: boolean;
  status: string;
  detail: string;
}

export interface SystemHealthReport {
  cards: HealthCard[];
  runtime_paths: {
    root: string;
    bin_dir: string;
    runtime_dir: string;
    outputs_dir: string;
    webview_profiles_dir: string;
    db_path: string;
  };
  ollama: {
    reachable: boolean;
    model_loaded: boolean;
    target_model: string;
    message: string;
  };
  cached?: boolean;
}

export interface SystemOverview {
  health: SystemHealthReport;
  settings: AppSettings;
  resource: ResourceSnapshot;
  windows_mcp_tools: WindowsMcpToolSpec[];
}

export interface WindowsMcpToolSpec {
  name: string;
  category: string;
  description: string;
  is_shell_or_registry: boolean;
  default_enabled: boolean;
}

export interface AppSettings {
  ollama: {
    base_url: string;
    model: string;
    timeout_secs: number;
    temperature: number;
    num_ctx: number;
    num_batch: number;
    keep_alive?: string;
    cloud_advisor_enabled: boolean;
  };
  mcp_hub: {
    windows_mcp_enabled: boolean;
    allow_windows_shell_registry: boolean;
    windows_mcp_tools_enabled: Record<string, boolean>;
    web_agent_enabled: boolean;
    prefer_lightpanda: boolean;
    stealth_browser_bin: string | null;
    craft_mcp: {
      enabled: boolean;
      photocraft_bin: string | null;
      filmcraft_bin: string | null;
      photocraft_http_url: string | null;
      filmcraft_http_url: string | null;
      timeout_secs: number;
    };
  };
  rustdesk: {
    id_server: string;
    relay_server: string | null;
    public_key_ed25519: string;
    enabled: boolean;
    binary_path: string | null;
  };
  bridge: {
    base_url: string;
    bearer_token: string | null;
    enabled: boolean;
  };
  workspace_root: string;
  pexels_api_key: string | null;
  resource_profile: ResourceProfile;
  studio_only_mode: boolean;
}
