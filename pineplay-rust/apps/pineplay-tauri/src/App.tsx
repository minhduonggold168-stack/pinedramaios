import React, { useEffect, useState } from "react";
import { ActivityBar } from "./components/ActivityBar";
import { WebAppHost } from "./components/WebAppHost";
import { PromptToVideoView } from "./components/PromptToVideoView";
import { StudioTimelineView } from "./components/StudioTimelineView";
import { ThreeMotionView } from "./components/ThreeMotionView";
import { SystemMcpView } from "./components/SystemMcpView";
import { ChatWorkspace } from "./components/ChatWorkspace";
import { call, isTauri } from "./lib/tauri";
import type { InlineMediaItem, ViewId, WebAppSpec } from "./types";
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

  const selectView = async (id: ViewId) => {
    setActiveView(id);
    if (!WEBAPP_IDS.has(id) && isTauri()) {
      await call("webapp_hide_all").catch(() => {});
    }
  };

  useEffect(() => {
    if (!isTauri()) return;
    void call<{ ollama: { model_loaded: boolean } }>("check_system_health")
      .then((h) => setOllamaOk(h.ollama.model_loaded))
      .catch(() => {});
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

  const handleMediaSearch = (platform: string, _query: string, url?: string) => {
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

  const activeWebSpec = WEBAPP_IDS.has(activeView) ? DEFAULT_WEBAPPS[activeView] : null;

  return (
    <div className="w-screen h-screen flex overflow-hidden bg-studio-bg text-slate-100">
      <ActivityBar activeView={activeView} onSelect={(id) => void selectView(id)} ollamaOk={ollamaOk} />

      <main className="flex-1 min-w-0 h-full overflow-hidden">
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
