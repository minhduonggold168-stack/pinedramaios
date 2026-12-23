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
} from "lucide-react";
import type { ViewId } from "../types";

interface Props {
  activeView: ViewId;
  onSelect: (id: ViewId) => void;
  ollamaOk: boolean;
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

export const ActivityBar: React.FC<Props> = ({ activeView, onSelect, ollamaOk }) => {
  return (
    <aside className="w-48 shrink-0 bg-studio-panel border-r border-studio-border flex flex-col justify-between py-3 px-2">
      <div className="space-y-4 overflow-y-auto">
        <div className="px-2 flex items-center gap-2">
          <span className="w-2.5 h-2.5 rounded-full bg-studio-accent shadow-[0_0_10px_#38bdf8]" />
          <div className="leading-tight">
            <div className="font-bold text-sm text-white">PinePlay</div>
            <div className="text-[10px] text-sky-400 font-semibold">v1.0.0 Studio</div>
          </div>
        </div>

        <div>
          <div className="px-2 mb-1.5 text-[10px] font-bold uppercase tracking-wider text-slate-500">
            Web Apps (Native)
          </div>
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

      <div className="px-2 pt-2 border-t border-studio-border">
        <div
          className={`flex items-center gap-2 text-[11px] px-2 py-1.5 rounded-lg border ${
            ollamaOk
              ? "border-emerald-500/40 bg-emerald-500/10 text-emerald-300"
              : "border-amber-500/40 bg-amber-500/10 text-amber-300"
          }`}
        >
          <span className={`w-2 h-2 rounded-full ${ollamaOk ? "bg-emerald-400" : "bg-amber-400"}`} />
          <span className="truncate">{ollamaOk ? "PineCore-9B OK" : "Ollama kiểm tra"}</span>
        </div>
      </div>
    </aside>
  );
};
