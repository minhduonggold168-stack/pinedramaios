import React from "react";
import {
  Youtube,
  Music2,
  Globe,
  MessageCircle,
  Gamepad2,
  Github,
  Sparkles,
  Film,
  Box,
  Settings2,
  Eraser,
} from "lucide-react";
import type { ResourceProfile, ResourceSnapshot, ViewId } from "../types";

interface Props {
  activeView: ViewId;
  onSelect: (id: ViewId) => void;
  ollamaOk: boolean;
  studioOnlyMode: boolean;
  resource: ResourceSnapshot | null;
  onCleanupRam: () => void;
  onChangeProfile: (p: ResourceProfile) => void;
  onToggleStudioOnly: () => void;
}

const WEB_ITEMS: { id: ViewId; label: string; icon: React.ReactNode }[] = [
  { id: "youtube", label: "YouTube", icon: <Youtube className="w-4 h-4" /> },
  { id: "tiktok", label: "TikTok", icon: <Music2 className="w-4 h-4" /> },
  { id: "facebook", label: "Facebook", icon: <Globe className="w-4 h-4" /> },
  { id: "messenger", label: "Messenger", icon: <MessageCircle className="w-4 h-4" /> },
  { id: "discord", label: "Discord", icon: <Gamepad2 className="w-4 h-4" /> },
  { id: "github", label: "GitHub", icon: <Github className="w-4 h-4" /> },
];

const STUDIO_ITEMS: { id: ViewId; label: string; icon: React.ReactNode }[] = [
  { id: "prompt_video", label: "Prompt → Video", icon: <Sparkles className="w-4 h-4" /> },
  { id: "studio", label: "Studio Timeline", icon: <Film className="w-4 h-4" /> },
  { id: "preview3d", label: "3D & Motion", icon: <Box className="w-4 h-4" /> },
  { id: "system", label: "Hệ thống & MCP", icon: <Settings2 className="w-4 h-4" /> },
];

const PROFILE_LABEL: Record<ResourceProfile, string> = {
  eco: "Eco",
  balanced: "Balanced",
  studio_full: "Full",
};

export const ActivityBar: React.FC<Props> = ({
  activeView,
  onSelect,
  ollamaOk,
  studioOnlyMode,
  resource,
  onCleanupRam,
  onChangeProfile,
  onToggleStudioOnly,
}) => {
  const curProfile: ResourceProfile = resource?.profile ?? "eco";
  const physGb = resource ? (resource.avail_phys_mb / 1024).toFixed(1) : "--";
  const commitGb = resource ? (resource.avail_pagefile_mb / 1024).toFixed(1) : "--";
  const hotWv = resource?.hot_webviews ?? 0;
  const maxWv = resource?.max_hot_webviews ?? 1;
  const lowCommit = resource ? resource.avail_pagefile_mb < 2200 : false;

  return (
    <aside className="w-52 shrink-0 bg-studio-panel border-r border-studio-border flex flex-col justify-between py-3 px-2">
      <div className="space-y-4 overflow-y-auto">
        <div className="px-2 flex items-center gap-2">
          <span className="w-2.5 h-2.5 rounded-full bg-studio-accent shadow-[0_0_10px_#38bdf8]" />
          <div className="leading-tight">
            <div className="font-bold text-sm text-white">PinePlay</div>
            <div className="text-[10px] text-sky-400 font-semibold">
              v1.0.1 {PROFILE_LABEL[curProfile]}
            </div>
          </div>
        </div>

        <div>
          <div className="px-2 mb-1.5 text-[10px] font-bold uppercase tracking-wider text-slate-500">
            Web Apps (Native)
          </div>
          {studioOnlyMode ? (
            <button
              onClick={onToggleStudioOnly}
              className="w-full text-left px-2.5 py-2 rounded-lg border border-dashed border-sky-500/40 bg-sky-500/5 text-[10px] text-sky-300 hover:bg-sky-500/10"
            >
              Studio thuần đang bật (nhấn để mở lại 6 Web App)
            </button>
          ) : (
            <div className="space-y-0.5">
              {WEB_ITEMS.map((item) => {
                const active = activeView === item.id;
                return (
                  <button
                    key={item.id}
                    onClick={() => onSelect(item.id)}
                    className={`w-full flex items-center gap-2.5 px-2.5 py-2 rounded-lg text-xs font-medium transition ${
                      active
                        ? "bg-studio-accent text-slate-950 font-semibold"
                        : "text-slate-300 hover:bg-white/5 hover:text-white"
                    }`}
                  >
                    {item.icon}
                    <span className="truncate">{item.label}</span>
                  </button>
                );
              })}
            </div>
          )}
        </div>

        <div>
          <div className="px-2 mb-1.5 text-[10px] font-bold uppercase tracking-wider text-slate-500">
            Sáng tạo &amp; AI
          </div>
          <div className="space-y-0.5">
            {STUDIO_ITEMS.map((item) => {
              const active = activeView === item.id;
              return (
                <button
                  key={item.id}
                  onClick={() => onSelect(item.id)}
                  className={`w-full flex items-center gap-2.5 px-2.5 py-2 rounded-lg text-xs font-medium transition ${
                    active
                      ? "bg-studio-accent text-slate-950 font-semibold"
                      : "text-slate-300 hover:bg-white/5 hover:text-white"
                  }`}
                >
                  {item.icon}
                  <span className="truncate">{item.label}</span>
                </button>
              );
            })}
          </div>
        </div>
      </div>

      {/* Compact Resource Status Bar */}
      <div className="px-1.5 pt-2 border-t border-studio-border space-y-1.5">
        <div
          className={`p-2 rounded-lg border text-[10px] leading-snug space-y-1 ${
            lowCommit
              ? "border-red-500/45 bg-red-500/10 text-red-200"
              : resource?.ram_saver_active
              ? "border-amber-500/40 bg-amber-500/10 text-amber-200"
              : "border-studio-border bg-studio-card text-slate-300"
          }`}
        >
          <div className="flex items-center justify-between gap-1 font-semibold">
            <span className="flex items-center gap-1">
              <span
                className={`w-1.5 h-1.5 rounded-full ${
                  ollamaOk ? "bg-emerald-400" : "bg-amber-400"
                }`}
              />
              [{PROFILE_LABEL[curProfile]}]
            </span>
            <span className="text-[9px] opacity-80">
              AI: {resource?.ollama_loaded ? "Đã nạp" : "Đang nghỉ"}
            </span>
          </div>
          <div className="flex items-center justify-between text-[10px]">
            <span>RAM: {physGb} GB</span>
            <span>Commit: {commitGb} GB</span>
          </div>
          <div className="flex items-center justify-between text-[10px]">
            <span>
              WebView: {hotWv}/{maxWv}
            </span>
            {resource?.external_ffmpeg_active && (
              <span className="text-amber-300 font-semibold">ffmpeg ngoài</span>
            )}
          </div>
          <div className="flex items-center gap-1 pt-0.5">
            {(["eco", "balanced", "studio_full"] as ResourceProfile[]).map((p) => (
              <button
                key={p}
                onClick={() => onChangeProfile(p)}
                className={`flex-1 py-0.5 rounded text-[9px] font-semibold border transition ${
                  curProfile === p
                    ? "bg-studio-accent text-slate-950 border-studio-accent"
                    : "bg-black/25 text-slate-400 border-studio-border hover:text-white"
                }`}
              >
                {p === "eco" ? "Eco" : p === "balanced" ? "Bal" : "Full"}
              </button>
            ))}
          </div>
          <button
            onClick={onCleanupRam}
            className="w-full py-1 rounded bg-white/5 border border-studio-border text-[10px] font-semibold text-slate-200 hover:border-red-400 hover:text-red-200 flex items-center justify-center gap-1"
            title="Xả Ollama (keep_alive: 0) và ngủ toàn bộ WebView ẩn"
          >
            <Eraser className="w-3 h-3" /> Dọn RAM
          </button>
        </div>
      </div>
    </aside>
  );
};
