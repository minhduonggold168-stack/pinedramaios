import React, { useEffect, useState } from "react";
import { Plus, Columns2, Pin, Trash2, Search, Eraser, Monitor, PanelLeft } from "lucide-react";
import type { ChatSessionRecord, InlineMediaItem } from "../types";
import { call, onNativeFileDrop } from "../lib/tauri";
import { ChatPane } from "./ChatPane";

interface Props {
  activeSessionId: string | null;
  onSelectSession: (id: string) => void;
  refreshTick: number;
  onMediaSearch: (platform: string, query: string, url?: string) => void;
  onAddToTimeline: (item: InlineMediaItem) => void;
  onZoomMedia: (item: InlineMediaItem) => void;
  onOpenRemote: () => void;
}

export const ChatWorkspace: React.FC<Props> = ({
  activeSessionId,
  onSelectSession,
  refreshTick,
  onMediaSearch,
  onAddToTimeline,
  onZoomMedia,
  onOpenRemote,
}) => {
  const [sessions, setSessions] = useState<ChatSessionRecord[]>([]);
  const [search, setSearch] = useState("");
  const [showSidebar, setShowSidebar] = useState(false);
  const [splitMode, setSplitMode] = useState(false);
  const [secondaryId, setSecondaryId] = useState<string | null>(null);
  const [droppedFiles, setDroppedFiles] = useState<string[]>([]);
  const [ramMsg, setRamMsg] = useState("");

  const loadSessions = async (q = search) => {
    try {
      const list = await call<ChatSessionRecord[]>("chat_list_sessions", {
        query: q.trim() || null,
      });
      setSessions(list);
      if (list.length > 0 && !activeSessionId) {
        onSelectSession(list[0].id);
      }
      if (list.length > 1 && !secondaryId) {
        setSecondaryId(list[1].id);
      }
    } catch {}
  };

  useEffect(() => {
    void loadSessions();
  }, [refreshTick]);

  useEffect(() => {
    let unlisten: (() => void) | undefined;
    void onNativeFileDrop((paths) => {
      setDroppedFiles(paths);
    }).then((fn) => {
      unlisten = fn;
    });
    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  const createSession = async () => {
    const s = await call<ChatSessionRecord>("chat_create_session", {
      title: `Phiên #${sessions.length + 1}`,
    });
    await loadSessions();
    onSelectSession(s.id);
    if (splitMode && !secondaryId) setSecondaryId(s.id);
  };

  const toggleSplit = async () => {
    if (!splitMode && sessions.length < 2) {
      const s2 = await call<ChatSessionRecord>("chat_create_session", { title: "Phiên song song" });
      await loadSessions();
      setSecondaryId(s2.id);
    }
    setSplitMode((v) => !v);
  };

  const unloadRam = async () => {
    try {
      const msg = await call<string>("unload_ollama_ram");
      setRamMsg(msg);
      setTimeout(() => setRamMsg(""), 3000);
    } catch (e) {
      setRamMsg(String(e));
    }
  };

  const activeSession = sessions.find((s) => s.id === activeSessionId) || sessions[0];
  const secondarySession = sessions.find((s) => s.id === secondaryId) || sessions[1];

  return (
    <aside className="flex flex-col h-full w-full bg-studio-panel border-l border-studio-border min-w-0">
      {/* Drawer Header */}
      <div className="h-11 shrink-0 px-2.5 border-b border-studio-border flex items-center justify-between gap-1">
        <div className="flex items-center gap-1 min-w-0">
          <button
            onClick={() => setShowSidebar((v) => !v)}
            className={`p-1.5 rounded-lg border ${showSidebar ? "border-studio-accent text-sky-300 bg-sky-500/10" : "border-studio-border text-slate-300"}`}
            title="Danh sách phiên chat (SQLite)"
          >
            <PanelLeft className="w-3.5 h-3.5" />
          </button>
          <button
            onClick={() => void createSession()}
            className="px-2 py-1 rounded-lg bg-studio-card border border-studio-border text-[11px] font-semibold flex items-center gap-1 hover:border-studio-accent shrink-0"
          >
            <Plus className="w-3 h-3" /> Mới
          </button>
          <button
            onClick={() => void toggleSplit()}
            className={`p-1.5 rounded-lg border ${splitMode ? "border-studio-accent text-sky-300 bg-sky-500/10" : "border-studio-border text-slate-300"}`}
            title="Chia đôi cửa sổ chat (Split Chat)"
          >
            <Columns2 className="w-3.5 h-3.5" />
          </button>
        </div>

        <div className="flex items-center gap-1 shrink-0">
          <button
            onClick={onOpenRemote}
            className="p-1.5 rounded-lg border border-studio-border text-slate-300 hover:border-studio-accent"
            title="Màn hình từ xa (RustDesk 60 FPS)"
          >
            <Monitor className="w-3.5 h-3.5" />
          </button>
          <button
            onClick={() => void unloadRam()}
            className="p-1.5 rounded-lg border border-studio-border text-slate-300 hover:border-red-400 hover:text-red-300"
            title="Dọn RAM (keep_alive: 0)"
          >
            <Eraser className="w-3.5 h-3.5" />
          </button>
        </div>
      </div>

      {ramMsg && (
        <div className="px-3 py-1 bg-sky-500/10 border-b border-sky-500/30 text-[10px] text-sky-200">
          {ramMsg}
        </div>
      )}

      <div className="flex-1 min-h-0 flex">
        {showSidebar && (
          <div className="w-44 shrink-0 border-r border-studio-border bg-studio-bg/70 flex flex-col p-2 gap-2">
            <div className="flex items-center gap-1.5 px-2 h-7 rounded bg-studio-card border border-studio-border">
              <Search className="w-3 h-3 text-slate-500" />
              <input
                value={search}
                onChange={(e) => {
                  setSearch(e.target.value);
                  void loadSessions(e.target.value);
                }}
                placeholder="Tìm phiên..."
                className="flex-1 bg-transparent text-[11px] outline-none"
              />
            </div>
            <div className="flex-1 overflow-y-auto space-y-1">
              {sessions.map((s) => (
                <div
                  key={s.id}
                  onClick={() => onSelectSession(s.id)}
                  className={`p-2 rounded-lg border text-[11px] cursor-pointer space-y-1 ${
                    activeSession?.id === s.id
                      ? "bg-sky-500/15 border-sky-500/50 text-white"
                      : "bg-studio-card border-studio-border text-slate-300 hover:border-slate-600"
                  }`}
                >
                  <div className="flex items-center justify-between gap-1">
                    <span className="flex items-center gap-1 min-w-0">
                      <span
                        className={`w-1.5 h-1.5 rounded-full shrink-0 ${
                          s.status === "running"
                            ? "bg-sky-400"
                            : s.status === "pending_confirm"
                            ? "bg-amber-400"
                            : "bg-emerald-400"
                        }`}
                      />
                      <span className="truncate font-medium">{s.title}</span>
                    </span>
                    <div className="flex items-center gap-0.5 shrink-0">
                      <button
                        onClick={(e) => {
                          e.stopPropagation();
                          void call("chat_pin_session", { sessionId: s.id, pinned: !s.pinned }).then(() =>
                            loadSessions()
                          );
                        }}
                        className={s.pinned ? "text-amber-300" : "text-slate-500 hover:text-white"}
                      >
                        <Pin className="w-2.5 h-2.5" />
                      </button>
                      {sessions.length > 1 && (
                        <button
                          onClick={(e) => {
                            e.stopPropagation();
                            void call("chat_delete_session", { sessionId: s.id }).then(() => loadSessions());
                          }}
                          className="text-slate-500 hover:text-red-400"
                        >
                          <Trash2 className="w-2.5 h-2.5" />
                        </button>
                      )}
                    </div>
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}

        <div className={`flex-1 min-w-0 grid ${splitMode && secondarySession ? "grid-cols-2 divide-x divide-studio-border" : "grid-cols-1"}`}>
          {activeSession && (
            <ChatPane
              sessionId={activeSession.id}
              sessionTitle={activeSession.title}
              refreshTick={refreshTick}
              droppedFiles={droppedFiles}
              onConsumedDrop={() => setDroppedFiles([])}
              onMediaSearch={onMediaSearch}
              onAddToTimeline={onAddToTimeline}
              onZoomMedia={onZoomMedia}
              onSessionUpdated={() => void loadSessions()}
            />
          )}
          {splitMode && secondarySession && (
            <ChatPane
              sessionId={secondarySession.id}
              sessionTitle={secondarySession.title}
              refreshTick={refreshTick}
              droppedFiles={[]}
              onConsumedDrop={() => {}}
              onMediaSearch={onMediaSearch}
              onAddToTimeline={onAddToTimeline}
              onZoomMedia={onZoomMedia}
              onSessionUpdated={() => void loadSessions()}
            />
          )}
        </div>
      </div>
    </aside>
  );
};
