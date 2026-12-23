import React, { useEffect, useState } from "react";
import { Sparkles, FolderOpen, Play } from "lucide-react";
import { call, localFileUrl, onEvent, pickLocalFiles } from "../lib/tauri";

interface Props {
  activeSessionId: string | null;
  onVideoCreated: () => void;
}

const STEPS = ["script", "tts", "subtitles", "broll", "render"];
const STEP_LABELS: Record<string, string> = {
  script: "Kịch bản",
  tts: "Giọng AI",
  subtitles: "Phụ đề",
  broll: "B-roll",
  render: "Xuất MP4",
};

export const PromptToVideoView: React.FC<Props> = ({ activeSessionId, onVideoCreated }) => {
  const [mode, setMode] = useState<"prompt" | "script" | "narrate_video">("prompt");
  const [prompt, setPrompt] = useState("");
  const [scriptText, setScriptText] = useState("");
  const [sourceVideo, setSourceVideo] = useState("");
  const [voice, setVoice] = useState("vi-VN-HoaiMyNeural");
  const [ratePct, setRatePct] = useState(0);
  const [aspectRatio, setAspectRatio] = useState("9:16");
  const [subtitleStyle, setSubtitleStyle] = useState("tiktok");
  const [preset, setPreset] = useState("proxy_preview");
  const [brollPaths, setBrollPaths] = useState<string[]>([]);
  const [running, setRunning] = useState(false);
  const [progress, setProgress] = useState<{ step: string; percent: number; message: string }>({
    step: "",
    percent: 0,
    message: "Sẵn sàng tạo video AI",
  });
  const [resultPath, setResultPath] = useState<string | null>(null);
  const [fallbackWarning, setFallbackWarning] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    void onEvent<{ step: string; percent: number; message: string }>(
      "prompt-to-video-progress",
      (p) => setProgress(p)
    ).then((fn) => {
      unlisten = fn;
    });
    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  const pickBroll = async () => {
    const files = await pickLocalFiles(true, [
      { name: "Video / Ảnh nền", extensions: ["mp4", "mov", "mkv", "png", "jpg", "webp"] },
    ]);
    if (files.length) setBrollPaths(files);
  };

  const pickSourceVideo = async () => {
    const files = await pickLocalFiles(false, [
      { name: "Video gốc", extensions: ["mp4", "mov", "mkv"] },
    ]);
    if (files[0]) setSourceVideo(files[0]);
  };

  const handleGenerate = async () => {
    setRunning(true);
    setError(null);
    setFallbackWarning(null);
    setResultPath(null);
    setProgress({ step: "script", percent: 5, message: "Đang khởi động pine-media-worker..." });
    try {
      const res = await call<{
        ok: boolean;
        output_path?: string;
        fallback_warning?: string | null;
        error?: string;
      }>("create_prompt_video", {
        sessionId: activeSessionId,
        request: {
          mode,
          prompt: prompt || scriptText || "Video PinePlay v1.0.1",
          script_text: mode === "script" ? scriptText : null,
          source_video: mode === "narrate_video" ? sourceVideo : null,
          voice,
          rate: `${ratePct >= 0 ? "+" : ""}${ratePct}%`,
          pitch: "+0Hz",
          aspect_ratio: aspectRatio,
          subtitle_style: subtitleStyle,
          broll_paths: brollPaths,
          preset,
          output_path: "",
        },
      });
      if (res.ok && res.output_path) {
        setResultPath(res.output_path);
        setFallbackWarning(res.fallback_warning || null);
        setProgress({ step: "render", percent: 100, message: "Hoàn tất và đã gửi vào phiên chat!" });
        onVideoCreated();
      } else {
        setError(res.error || "Tạo video thất bại.");
      }
    } catch (e) {
      setError(String(e));
    } finally {
      setRunning(false);
    }
  };

  return (
    <div className="h-full overflow-y-auto p-5 space-y-4">
      <div className="flex items-center justify-between">
        <div>
          <h2 className="text-lg font-bold flex items-center gap-2 text-white">
            <Sparkles className="w-5 h-5 text-studio-accent" /> Prompt → Video AI (Edge-TTS + Phụ đề + -14 LUFS)
          </h2>
          <p className="text-xs text-slate-400">
            Tạo video tự động 100% qua Python sidecar <code>pine-media-worker</code> và tự gửi thẻ xem trước vào khung Chat.
          </p>
        </div>
      </div>

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <div className="rounded-xl border border-studio-border bg-studio-panel p-4 space-y-3">
          <div className="flex gap-1.5">
            {(
              [
                ["prompt", "Từ Prompt"],
                ["script", "Từ Văn bản"],
                ["narrate_video", "Video gốc + Lời bình"],
              ] as const
            ).map(([k, lbl]) => (
              <button
                key={k}
                onClick={() => setMode(k)}
                className={`px-3 py-1.5 rounded-lg text-xs font-semibold border ${
                  mode === k
                    ? "bg-studio-accent text-slate-950 border-studio-accent"
                    : "bg-studio-card text-slate-300 border-studio-border"
                }`}
              >
                {lbl}
              </button>
            ))}
          </div>

          {mode === "narrate_video" && (
            <div className="flex gap-2">
              <input
                value={sourceVideo}
                onChange={(e) => setSourceVideo(e.target.value)}
                placeholder="Đường dẫn video gốc..."
                className="flex-1 px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs outline-none"
              />
              <button onClick={() => void pickSourceVideo()} className="px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs font-semibold">
                Chọn
              </button>
            </div>
          )}

          {mode === "script" ? (
            <textarea
              rows={5}
              value={scriptText}
              onChange={(e) => setScriptText(e.target.value)}
              placeholder="Dán kịch bản tiếng Việt có dấu hoặc đường dẫn tệp .txt..."
              className="w-full px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs outline-none focus:border-studio-accent resize-none"
            />
          ) : (
            <textarea
              rows={4}
              value={prompt}
              onChange={(e) => setPrompt(e.target.value)}
              placeholder="VD: 5 mẹo dựng video TikTok giữ chân người xem 3 giây đầu..."
              className="w-full px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs outline-none focus:border-studio-accent resize-none"
            />
          )}

          <div className="grid grid-cols-2 gap-3 text-xs">
            <label className="space-y-1">
              <span className="text-slate-400">Giọng đọc AI (Edge-TTS)</span>
              <select
                value={voice}
                onChange={(e) => setVoice(e.target.value)}
                className="w-full px-2.5 py-2 rounded-lg bg-studio-card border border-studio-border outline-none"
              >
                <option value="vi-VN-HoaiMyNeural">Tiếng Việt — Hoài My (Nữ)</option>
                <option value="vi-VN-NamMinhNeural">Tiếng Việt — Nam Minh (Nam)</option>
                <option value="en-US-AriaNeural">English — Aria (Female)</option>
                <option value="en-US-GuyNeural">English — Guy (Male)</option>
              </select>
            </label>

            <label className="space-y-1">
              <span className="text-slate-400">Tốc độ đọc ({ratePct >= 0 ? `+${ratePct}` : ratePct}%)</span>
              <input
                type="range"
                min={-20}
                max={30}
                value={ratePct}
                onChange={(e) => setRatePct(Number(e.target.value))}
                className="w-full accent-sky-400 mt-2"
              />
            </label>

            <label className="space-y-1">
              <span className="text-slate-400">Tỷ lệ khung hình</span>
              <select
                value={aspectRatio}
                onChange={(e) => setAspectRatio(e.target.value)}
                className="w-full px-2.5 py-2 rounded-lg bg-studio-card border border-studio-border outline-none"
              >
                <option value="9:16">9:16 (TikTok / Reels / Shorts)</option>
                <option value="16:9">16:9 (YouTube)</option>
                <option value="1:1">1:1 (Square)</option>
              </select>
            </label>

            <label className="space-y-1">
              <span className="text-slate-400">Kiểu phụ đề</span>
              <select
                value={subtitleStyle}
                onChange={(e) => setSubtitleStyle(e.target.value)}
                className="w-full px-2.5 py-2 rounded-lg bg-studio-card border border-studio-border outline-none"
              >
                <option value="tiktok">TikTok Bold</option>
                <option value="documentary">Documentary</option>
                <option value="minimal">Minimal</option>
              </select>
            </label>

            <label className="space-y-1 col-span-2">
              <span className="text-slate-400">Preset xuất</span>
              <select
                value={preset}
                onChange={(e) => setPreset(e.target.value)}
                className="w-full px-2.5 py-2 rounded-lg bg-studio-card border border-studio-border outline-none"
              >
                <option value="proxy_preview">Proxy Preview (Nhanh)</option>
                <option value="master_nvenc_1080p">Master 1080p (NVENC / libx264 fallback)</option>
                <option value="master_nvenc_4k">Master 4K (NVENC / libx264 fallback)</option>
              </select>
            </label>
          </div>

          <div className="flex items-center justify-between gap-2 pt-1">
            <button
              onClick={() => void pickBroll()}
              className="px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs font-semibold flex items-center gap-1.5 hover:border-studio-accent"
            >
              <FolderOpen className="w-3.5 h-3.5" /> Chọn B-roll ({brollPaths.length})
            </button>
            <button
              disabled={running}
              onClick={() => void handleGenerate()}
              className="px-4 py-2 rounded-lg bg-studio-accent text-slate-950 text-xs font-bold flex items-center gap-1.5 hover:bg-sky-300 disabled:opacity-50"
            >
              <Play className="w-3.5 h-3.5" /> {running ? "Đang tạo..." : "Tạo Video Ngay"}
            </button>
          </div>
        </div>

        <div className="rounded-xl border border-studio-border bg-studio-panel p-4 flex flex-col gap-3">
          <div className="text-xs font-semibold text-slate-300">Tiến độ 5 bước</div>
          <div className="grid grid-cols-5 gap-1.5">
            {STEPS.map((st, idx) => {
              const activeIdx = STEPS.indexOf(progress.step);
              const done = progress.percent === 100 || (activeIdx >= 0 && idx < activeIdx);
              const active = idx === activeIdx && progress.percent < 100;
              return (
                <div
                  key={st}
                  className={`text-center py-1.5 rounded-lg text-[10px] font-semibold border ${
                    done
                      ? "bg-emerald-500/20 border-emerald-500/50 text-emerald-300"
                      : active
                      ? "bg-sky-500/20 border-sky-500/50 text-sky-300"
                      : "bg-studio-card border-studio-border text-slate-500"
                  }`}
                >
                  {STEP_LABELS[st]}
                </div>
              );
            })}
          </div>
          <div className="w-full h-2 rounded-full bg-studio-card overflow-hidden">
            <div
              className="h-full bg-studio-accent transition-all duration-300"
              style={{ width: `${progress.percent}%` }}
            />
          </div>
          <div className="text-xs text-slate-400">{progress.message}</div>
          {fallbackWarning && (
            <div className="p-3 rounded-lg border border-amber-500/40 bg-amber-500/10 text-amber-200 text-xs">
              ⚠ {fallbackWarning}
            </div>
          )}
          {error && (
            <div className="p-3 rounded-lg border border-red-500/40 bg-red-500/10 text-red-200 text-xs">
              {error}
            </div>
          )}
          <div className="flex-1 min-h-[200px] rounded-lg border border-studio-border bg-black/50 flex items-center justify-center overflow-hidden">
            {resultPath ? (
              <video src={localFileUrl(resultPath)} controls className="w-full h-full max-h-72 bg-black" />
            ) : (
              <span className="text-xs text-slate-500">Video hoàn chỉnh sẽ hiển thị ở đây</span>
            )}
          </div>
        </div>
      </div>
    </div>
  );
};
