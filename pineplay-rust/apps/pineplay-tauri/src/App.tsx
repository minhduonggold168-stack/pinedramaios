import React, { useEffect, useState } from "react";
import { Moon, Layers } from "lucide-react";
import { ActivityBar } from "./components/ActivityBar";
import { WebAppHost } from "./components/WebAppHost";
import { PromptToVideoView } from "./components/PromptToVideoView";
import { StudioTimelineView } from "./components/StudioTimelineView";
import { ThreeMotionView } from "./components/ThreeMotionView";
import { SystemMcpView } from "./components/SystemMcpView";
import { ChatWorkspace } from "./components/ChatWorkspace";
import { call, isTauri, onEvent } from "./lib/tauri";
import type {
  InlineMediaItem,
  ResourceProfile,
  ResourceSnapshot,
  SystemOverview,
  ViewId,
  WebAppSpec,
} from "./types";
import { WEBAPP_IDS } from "./types";

const DEFAULT_WEBAPPS: Record<string, WebAppSpec> = {
  youtube: { id: "youtube", label: "YouTube", home_url: "https://www.youtube.com" },
  tiktok: { id: "tiktok", label: "TikTok", home_url: "https://www.tiktok.com" },
  facebook: { id: "facebook", label: "Facebook", home_url: "https://www.facebook.com" },
  messenger: { id: "messenger", label: "Messenger", home_url: "https://www.messenger.com" },
  discord: { id: "discord", label: "Discord", home_url: "https://discord.com/app" },
  github: { id: "github", label: "GitHub", home_url: "https://github.com" },
};

export default function App() {
  const [activeView, setActiveView] = useState<ViewId>("prompt_video");
  const [pendingWebUrl, setPendingWebUrl] = useState<string | null>(null);
  const [activeSessionId, setActiveSessionId] = useState<string | null>(null);
  const [chatWidth, setChatWidth] = useState(400);
  const [dragging, setDragging] = useState(false);
  const [mediaBin, setMediaBin] = useState<InlineMediaItem[]>([]);
  const [zoomAssetPath, setZoomAssetPath] = useState<string | null>(null);
  const [refreshTick, setRefreshTick] = useState(0);
  const [ollamaOk, setOllamaOk] = useState(false);
  const [resource, setResource] = useState<ResourceSnapshot | null>(null);
  const [studioOnlyMode, setStudioOnlyMode] = useState(false);
  const [toastMsg, setToastMsg] = useState<string | null>(null);

  const flashToast = (msg: string) => {
    setToastMsg(msg);
    setTimeout(() => setToastMsg((prev) => (prev === msg ? null : prev)), 3200);
  };

  const selectView = async (id: ViewId) => {
    if (studioOnlyMode && WEBAPP_IDS.has(id)) {
      flashToast("Đang bật Studio thuần — tắt công tắc để mở lại 6 Web App.");
      return;
    }
    setActiveView(id);
    if (!WEBAPP_IDS.has(id) && isTauri()) {
      await call("webapp_hide_all").catch(() => {});
    }
  };

  useEffect(() => {
    if (!isTauri()) return;
    void call<SystemOverview>("get_system_overview")
      .then((ov) => {
        setOllamaOk(ov.health.ollama.model_loaded);
        setResource(ov.resource);
        setStudioOnlyMode(Boolean(ov.settings.studio_only_mode));
      })
      .catch(() => {});

    let unRes: (() => void) | undefined;
    let unHealth: (() => void) | undefined;
    void onEvent<ResourceSnapshot>("resource-status", (snap) => {
      setResource(snap);
      setStudioOnlyMode(snap.studio_only_mode);
    }).then((fn) => {
      unRes = fn;
    });
    void onEvent<{ ollama: { model_loaded: boolean } }>("health-updated", (h) => {
      setOllamaOk(h.ollama.model_loaded);
    }).then((fn) => {
      unHealth = fn;
    });
    return () => {
      if (unRes) unRes();
      if (unHealth) unHealth();
    };
  }, []);

  useEffect(() => {
    if (!dragging) return;
    const onMove = (e: MouseEvent) => {
      const w = Math.max(300, Math.min(760, window.innerWidth - e.clientX));
      setChatWidth(w);
    };
    const onUp = () => setDragging(false);
    window.addEventListener("mousemove", onMove);
    window.addEventListener("mouseup", onUp);
    return () => {
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("mouseup", onUp);
    };
  }, [dragging]);

  const handleChangeProfile = async (profile: ResourceProfile) => {
    if (!isTauri()) return;
    try {
      const snap = await call<ResourceSnapshot>("set_resource_profile", {
        profile,
        studioOnlyMode,
      });
      setResource(snap);
      flashToast(`Đã chuyển hồ sơ tài nguyên: ${profile}`);
    } catch (e) {
      flashToast(String(e));
    }
  };

  const handleToggleStudioOnly = async () => {
    const next = !studioOnlyMode;
    setStudioOnlyMode(next);
    if (next && WEBAPP_IDS.has(activeView)) {
      setActiveView("prompt_video");
    }
    if (!isTauri()) return;
    try {
      const snap = await call<ResourceSnapshot>("set_resource_profile", {
        profile: resource?.profile ?? "eco",
        studioOnlyMode: next,
      });
      setResource(snap);
      flashToast(next ? "Đã bật Studio thuần & đóng hết WebView." : "Đã mở lại 6 Web App nhúng.");
    } catch (e) {
      flashToast(String(e));
    }
  };

  const handleSleepWebviews = async () => {
    if (WEBAPP_IDS.has(activeView)) setActiveView("prompt_video");
    if (!isTauri()) return;
    try {
      const snap = await call<ResourceSnapshot>("webapp_sleep_all");
      setResource(snap);
      flashToast("Đã ngủ toàn bộ WebView (giữ nguyên đăng nhập & URL).");
    } catch (e) {
      flashToast(String(e));
    }
  };

  const handleCleanupRam = async () => {
    if (WEBAPP_IDS.has(activeView)) setActiveView("prompt_video");
    if (!isTauri()) return;
    try {
      const res = await call<{ message: string; resource: ResourceSnapshot }>(
        "cleanup_ram_and_webviews"
      );
      setResource(res.resource);
      flashToast(res.message);
    } catch (e) {
      flashToast(String(e));
    }
  };

  const handleMediaSearch = (platform: string, _query: string, url?: string) => {
    if (studioOnlyMode) {
      flashToast("Đang bật Studio thuần — không mở WebView.");
      return;
    }
    const id = WEBAPP_IDS.has(platform) ? (platform as ViewId) : "youtube";
    setPendingWebUrl(url || DEFAULT_WEBAPPS[id].home_url);
    void selectView(id);
  };

  const handleAddToTimeline = (item: InlineMediaItem) => {
    setMediaBin((prev) => [item, ...prev.filter((x) => x.path !== item.path)]);
    void selectView("studio");
  };

  const handleZoomMedia = (item: InlineMediaItem) => {
    setZoomAssetPath(item.path);
    void selectView(item.kind === "video" ? "studio" : "preview3d");
  };

  const activeWebSpec = !studioOnlyMode && WEBAPP_IDS.has(activeView) ? DEFAULT_WEBAPPS[activeView] : null;

  return (
    <div className="w-screen h-screen flex overflow-hidden bg-studio-bg text-slate-100">
      <ActivityBar
        activeView={activeView}
        onSelect={(id) => void selectView(id)}
        ollamaOk={ollamaOk}
        studioOnlyMode={studioOnlyMode}
        resource={resource}
        onCleanupRam={() => void handleCleanupRam()}
        onChangeProfile={(p) => void handleChangeProfile(p)}
        onToggleStudioOnly={() => void handleToggleStudioOnly()}
      />

      <main className="flex-1 min-w-0 h-full flex flex-col overflow-hidden">
        {/* Slim Resource / WebView Utility Strip */}
        <div className="h-8 shrink-0 px-3 border-b border-studio-border bg-studio-panel/80 flex items-center justify-between gap-2 text-[11px]">
          <div className="flex items-center gap-2 min-w-0">
            {resource?.ram_saver_active && (
              <span className="px-1.5 py-0.5 rounded bg-amber-500/20 border border-amber-500/40 text-amber-200 text-[10px] font-semibold shrink-0">
                Tiết kiệm RAM
              </span>
            )}
            {toastMsg ? (
              <span className="text-sky-200 truncate">{toastMsg}</span>
            ) : (
              <span className="text-slate-500 truncate">
                WebView2 dùng chung profile • Lazy-load ({resource?.hot_webviews ?? 0}/{resource?.max_hot_webviews ?? 1})
              </span>
            )}
          </div>
          <div className="flex items-center gap-1.5 shrink-0">
            <button
              onClick={() => void handleToggleStudioOnly()}
              className={`px-2 py-0.5 rounded border text-[10px] font-semibold flex items-center gap-1 ${
                studioOnlyMode
                  ? "bg-sky-500/20 border-sky-400/50 text-sky-200"
                  : "bg-studio-card border-studio-border text-slate-300 hover:border-studio-accent"
              }`}
              title="Tắt toàn bộ 6 Web App nhúng khi dùng rust-browser riêng"
            >
              <Layers className="w-3 h-3" /> Studio thuần
            </button>
            <button
              onClick={() => void handleSleepWebviews()}
              className="px-2 py-0.5 rounded bg-studio-card border border-studio-border text-slate-300 text-[10px] font-semibold flex items-center gap-1 hover:border-amber-400 hover:text-amber-200"
              title="Đóng toàn bộ WebView để trả RAM, vẫn giữ phiên đăng nhập & URL"
            >
              <Moon className="w-3 h-3" /> Ngủ hết WebView
            </button>
          </div>
        </div>

        <div className="flex-1 min-h-0 overflow-hidden">
          {activeWebSpec && (
            <WebAppHost
              appId={activeWebSpec.id}
              label={activeWebSpec.label}
              homeUrl={activeWebSpec.home_url}
              pendingUrl={pendingWebUrl}
              onConsumedPendingUrl={() => setPendingWebUrl(null)}
            />
          )}
          {activeView === "prompt_video" && (
            <PromptToVideoView
              activeSessionId={activeSessionId}
              onVideoCreated={() => setRefreshTick((t) => t + 1)}
            />
          )}
          {activeView === "studio" && (
            <StudioTimelineView
              mediaBin={mediaBin}
              onRequestRender={() => void selectView("system")}
            />
          )}
          {activeView === "preview3d" && <ThreeMotionView initialAssetPath={zoomAssetPath} />}
          {activeView === "system" && <SystemMcpView onHealthUpdate={setOllamaOk} />}
        </div>
      </main>

      {/* Resizable Divider */}
      <div
        onMouseDown={() => setDragging(true)}
        className="w-1 cursor-col-resize bg-transparent hover:bg-studio-accent/60 transition shrink-0"
      />

      <div style={{ width: chatWidth }} className="shrink-0 h-full min-w-[300px]">
        <ChatWorkspace
          activeSessionId={activeSessionId}
          onSelectSession={setActiveSessionId}
          refreshTick={refreshTick}
          onMediaSearch={handleMediaSearch}
          onAddToTimeline={handleAddToTimeline}
          onZoomMedia={handleZoomMedia}
          onOpenRemote={() => void selectView("system")}
        />
      </div>
    </div>
  );
}
