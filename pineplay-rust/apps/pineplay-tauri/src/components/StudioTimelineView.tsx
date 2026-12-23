import React, { useEffect, useRef, useState } from "react";
import { Film, Play, Pause, Rewind, FastForward, Trash2, Plus, Download } from "lucide-react";
import type { InlineMediaItem, TimelineProject } from "../types";
import { call, localFileUrl, pickLocalFiles } from "../lib/tauri";

interface Props {
  mediaBin: InlineMediaItem[];
  onRequestRender: () => void;
}

export const StudioTimelineView: React.FC<Props> = ({ mediaBin, onRequestRender }) => {
  const videoRef = useRef<HTMLVideoElement>(null);
  const [timeline, setTimeline] = useState<TimelineProject>({
    project_name: "PinePlay v1.0.0 Studio",
    width: 1920,
    height: 1080,
    fps: 30,
    aspect_ratio: "16:9",
    clips: [],
  });
  const [previewSrc, setPreviewSrc] = useState("");

  const refresh = async () => {
    try {
      const tl = await call<TimelineProject>("get_timeline_state");
      setTimeline(tl);
    } catch {}
  };

  useEffect(() => {
    void refresh();
  }, []);

  useEffect(() => {
    const onKey = (ev: KeyboardEvent) => {
      const tag = (document.activeElement as HTMLElement | null)?.tagName || "";
      if (["INPUT", "TEXTAREA", "SELECT"].includes(tag)) return;
      const v = videoRef.current;
      if (!v) return;
      const k = ev.key.toLowerCase();
      if (k === "j") v.currentTime = Math.max(0, v.currentTime - 5);
      else if (k === "k") v.pause();
      else if (k === "l") v.currentTime = Math.min(v.duration || 9999, v.currentTime + 5);
      else if (ev.code === "Space") {
        ev.preventDefault();
        v.paused ? void v.play().catch(() => {}) : v.pause();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const addClip = async (track: "video" | "broll" | "audio", source: string) => {
    try {
      const tl = await call<TimelineProject>("timeline_add_clip_ui", {
        track,
        source,
        inSec: 0,
        outSec: 5,
        atSec: timeline.clips.length * 4,
      });
      setTimeline(tl);
      if (track === "video") setPreviewSrc(localFileUrl(source));
    } catch {}
  };

  const removeClip = async (clipId: string) => {
    try {
      const tl = await call<TimelineProject>("timeline_remove_clip_ui", { clipId });
      setTimeline(tl);
    } catch {}
  };

  const pickVideoFile = async () => {
    const files = await pickLocalFiles(false, [
      { name: "Video / Audio / Overlay", extensions: ["mp4", "mov", "mkv", "mp3", "wav", "png", "svg"] },
    ]);
    if (!files[0]) return;
    const p = files[0];
    const lower = p.toLowerCase();
    const track = lower.endsWith(".mp3") || lower.endsWith(".wav") ? "audio" : lower.endsWith(".png") || lower.endsWith(".svg") ? "broll" : "video";
    await addClip(track, p);
  };

  return (
    <div className="h-full flex flex-col p-3 gap-3">
      <div className="flex-1 min-h-0 grid grid-cols-[220px_1fr] gap-3">
        {/* Media Bin */}
        <div className="rounded-xl border border-studio-border bg-studio-panel p-2.5 flex flex-col gap-2 overflow-hidden">
          <div className="flex items-center justify-between">
            <span className="text-xs font-bold text-slate-200">Media Bin</span>
            <button
              onClick={() => void pickVideoFile()}
              className="p-1 rounded bg-studio-card border border-studio-border hover:border-studio-accent"
              title="Thêm tệp vào Timeline"
            >
              <Plus className="w-3.5 h-3.5" />
            </button>
          </div>
          <div className="flex-1 overflow-y-auto space-y-1.5">
            {mediaBin.length === 0 ? (
              <div className="text-[11px] text-slate-500 p-2">
                Chưa có clip từ Chat. Bấm <strong>+</strong> hoặc nút <strong>Đưa lên Timeline</strong> từ thẻ kết quả AI.
              </div>
            ) : (
              mediaBin.map((m, i) => (
                <div key={`${m.path}_${i}`} className="p-2 rounded-lg bg-studio-card border border-studio-border text-[11px] space-y-1">
                  <div className="font-semibold text-slate-200 truncate">{m.label}</div>
                  <div className="flex gap-1">
                    <button
                      onClick={() =>
                        void addClip(
                          m.kind === "audio" ? "audio" : m.kind === "video" ? "video" : "broll",
                          m.path
                        )
                      }
                      className="px-1.5 py-0.5 rounded bg-sky-500/20 text-sky-300 text-[10px] font-semibold"
                    >
                      + Track
                    </button>
                    {m.kind === "video" && (
                      <button
                        onClick={() => setPreviewSrc(localFileUrl(m.path))}
                        className="px-1.5 py-0.5 rounded bg-white/5 text-slate-300 text-[10px]"
                      >
                        Xem
                      </button>
                    )}
                  </div>
                </div>
              ))
            )}
          </div>
        </div>

        {/* Preview Stage */}
        <div className="rounded-xl border border-studio-border bg-studio-panel flex flex-col overflow-hidden">
          <div className="flex-1 min-h-0 bg-black flex items-center justify-center">
            {previewSrc ? (
              <video ref={videoRef} src={previewSrc} controls className="w-full h-full object-contain" />
            ) : (
              <div className="text-center text-slate-500 text-xs">
                <Film className="w-8 h-8 mx-auto mb-1 opacity-40" />
                Chọn clip hoặc mở tệp để xem trước (phím tắt <code>J</code> / <code>K</code> / <code>L</code> / <code>Space</code>)
              </div>
            )}
          </div>
          <div className="h-10 px-3 border-t border-studio-border flex items-center justify-between gap-2">
            <div className="flex items-center gap-1.5">
              <button onClick={() => videoRef.current && (videoRef.current.currentTime -= 5)} className="px-2 py-1 rounded bg-studio-card border border-studio-border text-xs flex items-center gap-1">
                <Rewind className="w-3 h-3" /> J
              </button>
              <button onClick={() => videoRef.current?.pause()} className="px-2 py-1 rounded bg-studio-card border border-studio-border text-xs flex items-center gap-1">
                <Pause className="w-3 h-3" /> K
              </button>
              <button onClick={() => videoRef.current && (videoRef.current.paused ? void videoRef.current.play() : videoRef.current.pause())} className="px-2.5 py-1 rounded bg-studio-accent text-slate-950 text-xs font-semibold flex items-center gap-1">
                <Play className="w-3 h-3" /> Space
              </button>
              <button onClick={() => videoRef.current && (videoRef.current.currentTime += 5)} className="px-2 py-1 rounded bg-studio-card border border-studio-border text-xs flex items-center gap-1">
                L <FastForward className="w-3 h-3" />
              </button>
            </div>
            <button
              onClick={onRequestRender}
              className="px-3 py-1 rounded-lg bg-amber-500/20 border border-amber-500/50 text-amber-200 text-xs font-semibold flex items-center gap-1 hover:bg-amber-500/30"
            >
              <Download className="w-3.5 h-3.5" /> Xuất Render (Duyệt Vàng)
            </button>
          </div>
        </div>
      </div>

      {/* Multi-Track Lanes */}
      <div className="h-44 shrink-0 rounded-xl border border-studio-border bg-studio-panel p-3 flex flex-col gap-2">
        <div className="flex items-center justify-between text-xs">
          <span className="font-bold text-white">{timeline.project_name}</span>
          <span className="text-slate-400">
            {timeline.width}×{timeline.height} • {timeline.fps}fps • {timeline.aspect_ratio} • {timeline.clips.length} clip
          </span>
        </div>
        {(["video", "broll", "audio"] as const).map((tk) => {
          const items = timeline.clips.filter((c) => c.track === tk);
          const color =
            tk === "video"
              ? "bg-sky-500/25 border-sky-500/60 text-sky-100"
              : tk === "broll"
              ? "bg-purple-500/25 border-purple-500/60 text-purple-100"
              : "bg-emerald-500/25 border-emerald-500/60 text-emerald-100";
          return (
            <div key={tk} className="grid grid-cols-[88px_1fr] gap-2 items-center">
              <span className="text-[10px] font-bold uppercase tracking-wider text-slate-400">
                {tk === "broll" ? "B-ROLL / 3D" : tk}
              </span>
              <div className="h-8 rounded-lg bg-studio-card border border-studio-border flex items-center gap-1.5 px-1.5 overflow-x-auto">
                {items.map((c) => (
                  <span
                    key={c.clip_id}
                    className={`px-2 py-0.5 rounded border text-[11px] flex items-center gap-1.5 shrink-0 ${color}`}
                  >
                    {c.clip_id} ({c.in_sec.toFixed(1)}–{c.out_sec.toFixed(1)}s)
                    <button onClick={() => void removeClip(c.clip_id)} className="opacity-70 hover:opacity-100">
                      <Trash2 className="w-3 h-3" />
                    </button>
                  </span>
                ))}
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
};
