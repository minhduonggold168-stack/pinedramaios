import React, { useEffect, useRef, useState } from "react";
import { RotateCw, Search, ExternalLink } from "lucide-react";
import { call, isTauri } from "../lib/tauri";

interface Props {
  appId: string;
  label: string;
  homeUrl: string;
  pendingUrl?: string | null;
  onConsumedPendingUrl?: () => void;
}

export const WebAppHost: React.FC<Props> = ({
  appId,
  label,
  homeUrl,
  pendingUrl,
  onConsumedPendingUrl,
}) => {
  const hostRef = useRef<HTMLDivElement>(null);
  const [input, setInput] = useState("");
  const [currentUrl, setCurrentUrl] = useState(homeUrl);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    setCurrentUrl(homeUrl);
    setInput("");
    setError(null);
  }, [appId, homeUrl]);

  useEffect(() => {
    if (!isTauri()) return;
    const el = hostRef.current;
    if (!el) return;

    const syncBounds = async (show: boolean, urlOverride?: string) => {
      const rect = el.getBoundingClientRect();
      if (rect.width < 40 || rect.height < 40) return;
      try {
        if (show) {
          const resolved = await call<string>("webapp_show", {
            appId,
            url: urlOverride ?? null,
            x: rect.left,
            y: rect.top,
            w: rect.width,
            h: rect.height,
          });
          setCurrentUrl(resolved);
          setError(null);
        } else {
          await call("webapp_set_bounds", {
            appId,
            x: rect.left,
            y: rect.top,
            w: rect.width,
            h: rect.height,
          });
        }
      } catch (e) {
        setError(String(e));
      }
    };

    void syncBounds(true, pendingUrl ?? undefined);
    if (pendingUrl && onConsumedPendingUrl) onConsumedPendingUrl();

    const ro = new ResizeObserver(() => {
      void syncBounds(false);
    });
    ro.observe(el);
    const onWinResize = () => {
      void syncBounds(false);
    };
    window.addEventListener("resize", onWinResize);

    return () => {
      ro.disconnect();
      window.removeEventListener("resize", onWinResize);
    };
  }, [appId, pendingUrl]);

  const handleNavigate = async (e: React.FormEvent) => {
    e.preventDefault();
    const target = input.trim() || homeUrl;
    if (!isTauri()) {
      setCurrentUrl(target);
      return;
    }
    try {
      const resolved = await call<string>("webapp_navigate", { appId, target });
      setCurrentUrl(resolved);
    } catch (err) {
      setError(String(err));
    }
  };

  return (
    <div className="flex flex-col h-full w-full bg-studio-bg">
      <form
        onSubmit={handleNavigate}
        className="h-11 shrink-0 px-3 flex items-center gap-2 bg-studio-panel border-b border-studio-border"
      >
        <span className="text-xs font-semibold text-sky-400 shrink-0">{label}</span>
        <div className="flex-1 flex items-center gap-2 bg-studio-card border border-studio-border rounded-lg px-2.5 h-7">
          <Search className="w-3.5 h-3.5 text-slate-500 shrink-0" />
          <input
            type="text"
            value={input}
            onChange={(e) => setInput(e.target.value)}
            placeholder={`Tìm kiếm hoặc dán URL cho ${label}...`}
            className="flex-1 bg-transparent text-xs text-slate-100 outline-none placeholder:text-slate-500"
          />
        </div>
        <button
          type="submit"
          className="h-7 px-2.5 rounded-lg bg-studio-accent text-slate-950 text-xs font-semibold hover:bg-sky-300"
        >
          Đi
        </button>
        <button
          type="button"
          onClick={() => isTauri() && void call("webapp_navigate", { appId, target: currentUrl })}
          className="h-7 w-7 flex items-center justify-center rounded-lg bg-studio-card border border-studio-border text-slate-300 hover:border-studio-accent"
          title="Tải lại"
        >
          <RotateCw className="w-3.5 h-3.5" />
        </button>
        <button
          type="button"
          onClick={() => isTauri() && void call("webapp_navigate", { appId, target: homeUrl })}
          className="h-7 w-7 flex items-center justify-center rounded-lg bg-studio-card border border-studio-border text-slate-300 hover:border-studio-accent"
          title="Trang chủ"
        >
          <ExternalLink className="w-3.5 h-3.5" />
        </button>
      </form>

      <div ref={hostRef} className="flex-1 relative bg-[#03060c] flex items-center justify-center">
        {error ? (
          <div className="max-w-md p-4 rounded-xl border border-red-500/40 bg-red-500/10 text-red-200 text-xs">
            Lỗi Native WebView ({label}): {error}
          </div>
        ) : (
          <div className="text-center text-slate-500 text-xs px-6">
            <div className="font-semibold text-slate-300 mb-1">
              Native Child WebView: {label}
            </div>
            <div className="truncate max-w-md">{currentUrl}</div>
            <div className="mt-1 text-[11px]">
              Phiên đăng nhập &amp; cookie lưu bền vững tại <code>%LOCALAPPDATA%\PinePlay\webview-profiles\{appId}</code>.
            </div>
          </div>
        )}
      </div>
    </div>
  );
};
