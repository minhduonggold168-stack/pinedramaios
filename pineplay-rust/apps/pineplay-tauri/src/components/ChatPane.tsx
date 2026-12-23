import React, { useEffect, useRef, useState } from "react";
import { Plus, Send, Paperclip, X, File as FileIcon, Square, Eraser } from "lucide-react";
import type { AgentOutcome, ChatMessageRecord, InlineMediaItem, PendingConfirmation } from "../types";
import { call, onEvent, pickLocalFiles } from "../lib/tauri";
import { InlineMediaCard } from "./InlineMediaCard";

interface Props {
  sessionId: string;
  sessionTitle: string;
  refreshTick: number;
  droppedFiles: string[];
  onConsumedDrop: () => void;
  onMediaSearch: (platform: string, query: string, url?: string) => void;
  onAddToTimeline: (item: InlineMediaItem) => void;
  onZoomMedia: (item: InlineMediaItem) => void;
  onSessionUpdated: () => void;
}

export const ChatPane: React.FC<Props> = ({
  sessionId,
  sessionTitle,
  refreshTick,
  droppedFiles,
  onConsumedDrop,
  onMediaSearch,
  onAddToTimeline,
  onZoomMedia,
  onSessionUpdated,
}) => {
  const [messages, setMessages] = useState<ChatMessageRecord[]>([]);
  const [input, setInput] = useState("");
  const [attachments, setAttachments] = useState<string[]>([]);
  const [sending, setSending] = useState(false);
  const [streamStatus, setStreamStatus] = useState<string>("");
  const [ramSaverBadge, setRamSaverBadge] = useState<string | null>(null);
  const [streamBuffer, setStreamBuffer] = useState<string>("");
  const [pendingCard, setPendingCard] = useState<PendingConfirmation | null>(null);
  const feedRef = useRef<HTMLDivElement>(null);

  const loadMessages = async () => {
    try {
      const list = await call<ChatMessageRecord[]>("chat_list_messages", { sessionId });
      setMessages(list);
    } catch {}
  };

  useEffect(() => {
    void loadMessages();
    setStreamBuffer("");
    setStreamStatus("");
    setRamSaverBadge(null);
  }, [sessionId, refreshTick]);

  useEffect(() => {
    let unStatus: (() => void) | undefined;
    let unToken: (() => void) | undefined;
    let unTool: (() => void) | undefined;
    let unDone: (() => void) | undefined;

    void onEvent<{ session_id: string; message?: string; ram_saver_badge?: string }>(
      "chat:status",
      (ev) => {
        if (ev.session_id !== sessionId) return;
        if (ev.message) setStreamStatus(ev.message);
        if (ev.ram_saver_badge) setRamSaverBadge(ev.ram_saver_badge);
      }
    ).then((fn) => {
      unStatus = fn;
    });

    void onEvent<{ session_id: string; delta?: string }>("chat:token", (ev) => {
      if (ev.session_id !== sessionId || !ev.delta) return;
      setStreamBuffer((prev) => prev + ev.delta);
    }).then((fn) => {
      unToken = fn;
    });

    void onEvent<{ session_id: string; tool_name?: string; detail?: string }>(
      "chat:tool_step",
      (ev) => {
        if (ev.session_id !== sessionId) return;
        setStreamStatus(ev.detail || `Đang gọi ${ev.tool_name}...`);
      }
    ).then((fn) => {
      unTool = fn;
    });

    void onEvent<{ session_id: string }>("chat:done", (ev) => {
      if (ev.session_id !== sessionId) return;
      setStreamStatus("");
    }).then((fn) => {
      unDone = fn;
    });

    return () => {
      if (unStatus) unStatus();
      if (unToken) unToken();
      if (unTool) unTool();
      if (unDone) unDone();
    };
  }, [sessionId]);

  useEffect(() => {
    if (droppedFiles.length) {
      setAttachments((prev) => Array.from(new Set([...prev, ...droppedFiles])));
      onConsumedDrop();
    }
  }, [droppedFiles]);

  useEffect(() => {
    if (feedRef.current) feedRef.current.scrollTop = feedRef.current.scrollHeight;
  }, [messages, streamBuffer, pendingCard, sending]);

  const handleAttach = async () => {
    const files = await pickLocalFiles(true, [
      {
        name: "Media / Docs",
        extensions: ["mp4", "mov", "mkv", "mp3", "wav", "srt", "png", "jpg", "glb", "svg", "txt"],
      },
    ]);
    if (files.length) setAttachments((prev) => Array.from(new Set([...prev, ...files])));
  };

  const handleStop = async () => {
    setStreamStatus("Đang dừng...");
    await call("assistant_stop", { sessionId }).catch(() => {});
  };

  const handleQuickCleanup = async () => {
    try {
      const res = await call<{ message: string }>("cleanup_ram_and_webviews");
      setRamSaverBadge(null);
      setMessages((prev) => [
        ...prev,
        {
          id: `sys_${Date.now()}`,
          session_id: sessionId,
          role: "assistant",
          content: `🧹 ${res.message}`,
          attachments: [],
          inline_media: [],
          created_at: new Date().toISOString(),
        },
      ]);
    } catch {}
  };

  const handleSend = async (e?: React.FormEvent) => {
    if (e) e.preventDefault();
    if (sending) return;
    const text = input.trim();
    if (!text && attachments.length === 0) return;
    const userPayload = text || "Phân tích các tệp đính kèm này.";
    const sendAtt = attachments;

    setInput("");
    setAttachments([]);
    setSending(true);
    setStreamBuffer("");
    setStreamStatus("Đang nạp model & chuẩn bị...");
    setRamSaverBadge(null);

    // Optimistic bubble so the user always sees their message immediately in order
    setMessages((prev) => [
      ...prev,
      {
        id: `tmp_u_${Date.now()}`,
        session_id: sessionId,
        role: "user",
        content: userPayload,
        attachments: sendAtt,
        inline_media: [],
        created_at: new Date().toISOString(),
      },
    ]);

    try {
      const outcome = await call<AgentOutcome>("assistant_chat", {
        sessionId,
        userText: userPayload,
        attachments: sendAtt,
      });
      await loadMessages();
      onSessionUpdated();
      if (outcome.status === "pending_confirm" && outcome.pending) {
        setPendingCard(outcome.pending);
      } else if (outcome.status === "completed" && outcome.media_search?.query) {
        onMediaSearch(
          outcome.media_search.platform || "youtube",
          outcome.media_search.query,
          outcome.media_search.url
        );
      }
    } catch {
      // Backend already persisted the error message in SQLite; reload to keep strict ordering
      await loadMessages();
      onSessionUpdated();
    } finally {
      setSending(false);
      setStreamBuffer("");
      setStreamStatus("");
    }
  };

  const resolvePending = async (approved: boolean) => {
    if (!pendingCard) return;
    const card = pendingCard;
    setPendingCard(null);
    await call("resolve_pending_command", { id: card.id, sessionId, approved });
    await loadMessages();
    onSessionUpdated();
  };

  return (
    <div className="flex flex-col h-full min-w-0 bg-studio-panel">
      <div className="h-9 shrink-0 px-3 border-b border-studio-border flex items-center justify-between gap-2 text-xs">
        <span className="font-semibold text-slate-200 truncate">{sessionTitle}</span>
        {sending && (
          <span className="text-[10px] text-sky-400 truncate max-w-[160px]">
            {streamStatus || "Đang xử lý..."}
          </span>
        )}
      </div>

      {ramSaverBadge && (
        <div className="px-3 py-1 bg-amber-500/15 border-b border-amber-500/35 text-[10px] text-amber-200 font-medium">
          ⚡ {ramSaverBadge}
        </div>
      )}

      <div ref={feedRef} className="flex-1 overflow-y-auto p-3 space-y-2.5 select-text">
        {messages.length === 0 && !sending && (
          <div className="text-[11px] text-slate-500 p-2 rounded-lg border border-dashed border-studio-border">
            Phiên mới sẵn sàng. Kéo thả tệp (<code>.mp4</code>, <code>.mp3</code>, <code>.png</code>, <code>.glb</code>, <code>.txt</code>) hoặc nhập yêu cầu trực tiếp cho <strong>PineCore-9B v2</strong>.
          </div>
        )}
        {messages.map((m) => {
          const isLowCommit = m.role === "assistant" && m.content.includes("Dọn RAM & Ngủ WebView");
          return (
            <div
              key={m.id}
              className={`rounded-xl px-3 py-2 text-xs leading-relaxed ${
                m.role === "user"
                  ? "bg-blue-600/85 text-white ml-6"
                  : "bg-studio-card border border-studio-border text-slate-100 mr-2"
              }`}
            >
              {m.attachments.length > 0 && (
                <div className="flex flex-wrap gap-1 mb-1.5">
                  {m.attachments.map((p) => (
                    <span key={p} className="px-1.5 py-0.5 rounded bg-black/30 text-[10px] flex items-center gap-1">
                      <Paperclip className="w-2.5 h-2.5" /> {p.split(/[/\\]/).pop()}
                    </span>
                  ))}
                </div>
              )}
              <div className="whitespace-pre-wrap break-words">{m.content}</div>
              {isLowCommit && (
                <button
                  onClick={() => void handleQuickCleanup()}
                  className="mt-2 px-2.5 py-1 rounded bg-amber-500 text-slate-950 text-[10px] font-bold flex items-center gap-1 hover:bg-amber-400"
                >
                  <Eraser className="w-3 h-3" /> Dọn RAM &amp; Ngủ WebView
                </button>
              )}
              {m.inline_media?.map((item, idx) => (
                <InlineMediaCard
                  key={`${item.path}_${idx}`}
                  item={item}
                  onAddToTimeline={onAddToTimeline}
                  onZoom={onZoomMedia}
                />
              ))}
            </div>
          );
        })}

        {sending && (
          <div className="rounded-xl px-3 py-2 text-xs leading-relaxed bg-studio-card border border-sky-500/40 text-slate-100 mr-2">
            {streamBuffer ? (
              <div className="whitespace-pre-wrap break-words">{streamBuffer}</div>
            ) : (
              <div className="text-sky-300 text-[11px]">{streamStatus || "Đang nạp model..."}</div>
            )}
          </div>
        )}

        {pendingCard && (
          <div className="rounded-xl p-3 border border-amber-500/50 bg-amber-500/10 text-xs space-y-2">
            <div className="font-bold text-amber-300">
              ⚠ Duyệt tầng Vàng: <code>{pendingCard.tool_name}</code>
            </div>
            <div className="text-slate-200">{pendingCard.summary}</div>
            <pre className="p-2 rounded bg-black/50 text-[10px] overflow-x-auto">
              {JSON.stringify(pendingCard.arguments, null, 2)}
            </pre>
            <div className="flex gap-2">
              <button
                onClick={() => void resolvePending(true)}
                className="px-3 py-1 rounded bg-emerald-500 text-slate-950 font-bold hover:bg-emerald-400"
              >
                Thực hiện
              </button>
              <button
                onClick={() => void resolvePending(false)}
                className="px-3 py-1 rounded bg-studio-card border border-studio-border text-slate-200 hover:border-red-400"
              >
                Hủy
              </button>
            </div>
          </div>
        )}
      </div>

      <form onSubmit={(e) => void handleSend(e)} className="p-2.5 border-t border-studio-border space-y-1.5">
        {attachments.length > 0 && (
          <div className="flex flex-wrap gap-1">
            {attachments.map((p) => (
              <span
                key={p}
                className="px-2 py-0.5 rounded-full bg-sky-500/15 border border-sky-500/40 text-sky-200 text-[10px] flex items-center gap-1"
              >
                <FileIcon className="w-2.5 h-2.5" />
                <span className="max-w-[120px] truncate">{p.split(/[/\\]/).pop()}</span>
                <button
                  type="button"
                  onClick={() => setAttachments((prev) => prev.filter((x) => x !== p))}
                >
                  <X className="w-2.5 h-2.5" />
                </button>
              </span>
            ))}
          </div>
        )}
        <div className="flex items-end gap-1.5">
          <button
            type="button"
            onClick={() => void handleAttach()}
            className="h-9 w-9 shrink-0 rounded-lg bg-studio-card border border-studio-border flex items-center justify-center text-slate-300 hover:border-studio-accent"
            title="Đính kèm tệp"
          >
            <Plus className="w-4 h-4" />
          </button>
          <textarea
            rows={2}
            value={input}
            onChange={(e) => setInput(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey) {
                e.preventDefault();
                if (!sending) void handleSend();
              }
            }}
            placeholder={sending ? "Đang chờ phản hồi..." : "Nhập lệnh cho PineCore-9B..."}
            className="flex-1 px-2.5 py-1.5 rounded-lg bg-studio-card border border-studio-border text-xs text-slate-100 outline-none focus:border-studio-accent resize-none"
          />
          {sending ? (
            <button
              type="button"
              onClick={() => void handleStop()}
              className="h-9 px-3 shrink-0 rounded-lg bg-red-500 text-white font-bold text-xs flex items-center gap-1 hover:bg-red-400"
              title="Dừng phản hồi đang chạy"
            >
              <Square className="w-3.5 h-3.5 fill-current" />
            </button>
          ) : (
            <button
              type="submit"
              className="h-9 px-3 shrink-0 rounded-lg bg-studio-accent text-slate-950 font-bold text-xs flex items-center gap-1 hover:bg-sky-300"
            >
              <Send className="w-3.5 h-3.5" />
            </button>
          )}
        </div>
      </form>
    </div>
  );
};
