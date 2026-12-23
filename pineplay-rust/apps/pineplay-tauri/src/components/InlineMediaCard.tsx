import React from "react";
import { Film, FolderOpen, Maximize2, Plus, Volume2, Image as ImgIcon, Box } from "lucide-react";
import type { InlineMediaItem } from "../types";
import { call, localFileUrl } from "../lib/tauri";

interface Props {
  item: InlineMediaItem;
  onAddToTimeline: (item: InlineMediaItem) => void;
  onZoom: (item: InlineMediaItem) => void;
}

export const InlineMediaCard: React.FC<Props> = ({ item, onAddToTimeline, onZoom }) => {
  const src = localFileUrl(item.path);
  return (
    <div className="mt-2 rounded-xl border border-studio-border bg-studio-bg/90 overflow-hidden">
      <div className="px-2.5 py-1.5 flex items-center justify-between gap-2 border-b border-studio-border bg-studio-panel/70">
        <div className="flex items-center gap-1.5 text-[11px] font-semibold text-sky-300 min-w-0">
          {item.kind === "video" && <Film className="w-3.5 h-3.5 shrink-0" />}
          {item.kind === "audio" && <Volume2 className="w-3.5 h-3.5 shrink-0" />}
          {item.kind === "image" && <ImgIcon className="w-3.5 h-3.5 shrink-0" />}
          {(item.kind === "glb" || item.kind === "svg") && <Box className="w-3.5 h-3.5 shrink-0" />}
          <span className="truncate">{item.label}</span>
        </div>
        <span className="text-[10px] text-slate-500 shrink-0">{item.tool_name}</span>
      </div>

      <div className="p-2 flex items-center justify-center bg-black/40">
        {item.kind === "video" && (
          <video src={src} controls className="w-full max-h-48 rounded-lg bg-black" />
        )}
        {item.kind === "audio" && (
          <audio src={src} controls className="w-full h-9" />
        )}
        {(item.kind === "image" || item.kind === "svg") && (
          <img src={src} alt={item.label} className="max-h-44 rounded-lg object-contain checkerboard" />
        )}
        {item.kind === "glb" && (
          item.preview_path ? (
            <img
              src={localFileUrl(item.preview_path)}
              alt={item.label}
              className="max-h-44 rounded-lg object-contain checkerboard"
            />
          ) : (
            <div className="w-full py-5 text-center text-xs text-slate-300">
              <Box className="w-7 h-7 mx-auto text-sky-400 mb-1" />
              Mô hình 3D <strong>{item.label}</strong> — nhấn Phóng to để xoay Three.js
            </div>
          )
        )}
      </div>

      <div className="px-2 py-1.5 flex items-center gap-1.5 border-t border-studio-border flex-wrap">
        <button
          onClick={() => onAddToTimeline(item)}
          className="px-2 py-1 rounded bg-sky-500/20 border border-sky-500/40 text-sky-200 text-[10px] font-semibold flex items-center gap-1 hover:bg-sky-500/30"
        >
          <Plus className="w-3 h-3" /> Đưa lên Timeline
        </button>
        <button
          onClick={() => void call("open_in_explorer", { path: item.path })}
          className="px-2 py-1 rounded bg-white/5 border border-studio-border text-slate-300 text-[10px] font-semibold flex items-center gap-1 hover:border-studio-accent"
        >
          <FolderOpen className="w-3 h-3" /> Mở thư mục
        </button>
        <button
          onClick={() => onZoom(item)}
          className="px-2 py-1 rounded bg-white/5 border border-studio-border text-slate-300 text-[10px] font-semibold flex items-center gap-1 hover:border-studio-accent"
        >
          <Maximize2 className="w-3 h-3" /> Phóng to
        </button>
      </div>
    </div>
  );
};
