import React, { useEffect, useState } from "react";
import { RefreshCw, ShieldAlert, Wrench, DownloadCloud, CheckCircle2, AlertTriangle } from "lucide-react";
import type { AppSettings, SystemHealthReport, WindowsMcpToolSpec } from "../types";
import { call, onEvent } from "../lib/tauri";

interface Props {
  onHealthUpdate?: (ollamaOk: boolean) => void;
}

export const SystemMcpView: React.FC<Props> = ({ onHealthUpdate }) => {
  const [health, setHealth] = useState<SystemHealthReport | null>(null);
  const [settings, setSettings] = useState<AppSettings | null>(null);
  const [winTools, setWinTools] = useState<WindowsMcpToolSpec[]>([]);
  const [setupLogs, setSetupLogs] = useState<string[]>([]);
  const [settingUp, setSettingUp] = useState(false);
  const [saveNote, setSaveNote] = useState("");
  const [updateMsg, setUpdateMsg] = useState("");
  const [rdMsg, setRdMsg] = useState("");

  const loadAll = async () => {
    try {
      const [h, s, wt] = await Promise.all([
        call<SystemHealthReport>("check_system_health"),
        call<AppSettings>("get_settings"),
        call<WindowsMcpToolSpec[]>("list_windows_mcp_tools"),
      ]);
      setHealth(h);
      setSettings(s);
      setWinTools(wt);
      if (onHealthUpdate) onHealthUpdate(h.ollama.model_loaded);
    } catch {}
  };

  useEffect(() => {
    void loadAll();
    let unlisten: (() => void) | undefined;
    void onEvent<string>("setup-log", (line) => {
      setSetupLogs((prev) => [...prev.slice(-120), line]);
    }).then((fn) => {
      unlisten = fn;
    });
    return () => {
      if (unlisten) unlisten();
    };
  }, []);

  const saveSettings = async () => {
    if (!settings) return;
    await call("save_settings", { newSettings: settings });
    setSaveNote("Đã lưu cấu hình.");
    await loadAll();
    setTimeout(() => setSaveNote(""), 2500);
  };

  const runOneClickSetup = async () => {
    setSettingUp(true);
    setSetupLogs(["Đang chạy scripts/setup-v1-all.ps1..."]);
    try {
      await call("run_setup_v1_all");
      await loadAll();
    } catch (e) {
      setSetupLogs((prev) => [...prev, `LỖI: ${String(e)}`]);
    } finally {
      setSettingUp(false);
    }
  };

  const checkUpdate = async () => {
    try {
      const res = await call<{ message?: string; version?: string; update_available?: boolean }>("check_app_update");
      setUpdateMsg(
        res.update_available
          ? `Có bản mới: v${res.version}`
          : res.message || "Đang ở phiên bản v1.0.0."
      );
    } catch (e) {
      setUpdateMsg(String(e));
    }
  };

  if (!settings) {
    return <div className="p-6 text-xs text-slate-400">Đang tải cấu hình hệ thống...</div>;
  }

  return (
    <div className="h-full overflow-y-auto p-5 space-y-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-lg font-bold text-white">Hệ thống, Health Check &amp; MCP Hub</h2>
          <p className="text-xs text-slate-400">
            Runtime thống nhất: <code>{health?.runtime_paths.root || "%LOCALAPPDATA%\\PinePlay"}</code>
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          <button
            onClick={() => void loadAll()}
            className="px-3 py-2 rounded-lg bg-studio-card border border-studio-border text-xs font-semibold flex items-center gap-1.5 hover:border-studio-accent"
          >
            <RefreshCw className="w-3.5 h-3.5" /> Quét lại
          </button>
          <button
            disabled={settingUp}
            onClick={() => void runOneClickSetup()}
            className="px-3 py-2 rounded-lg bg-studio-accent text-slate-950 text-xs font-bold flex items-center gap-1.5 hover:bg-sky-300 disabled:opacity-50"
          >
            <Wrench className="w-3.5 h-3.5" /> {settingUp ? "Đang cài đặt..." : "Cài đặt / Đồng bộ Toàn hệ thống (1 bấm)"}
          </button>
        </div>
      </div>

      {/* 11 Health Cards */}
      <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2.5">
        {(health?.cards || []).map((c) => (
          <div
            key={c.id}
            className={`p-3 rounded-xl border text-xs flex flex-col gap-1 ${
              c.ok
                ? "border-emerald-500/35 bg-emerald-500/10"
                : "border-amber-500/35 bg-amber-500/10"
            }`}
          >
            <div className="flex items-center justify-between gap-2">
              <span className="font-semibold text-white truncate">{c.name}</span>
              <span className={`flex items-center gap-1 text-[10px] font-bold shrink-0 ${c.ok ? "text-emerald-300" : "text-amber-300"}`}>
                {c.ok ? <CheckCircle2 className="w-3.5 h-3.5" /> : <AlertTriangle className="w-3.5 h-3.5" />}
                {c.status}
              </span>
            </div>
            <div className="text-[11px] text-slate-300 break-words">{c.detail}</div>
          </div>
        ))}
      </div>

      {setupLogs.length > 0 && (
        <pre className="p-3 rounded-xl bg-black/70 border border-studio-border text-[11px] text-emerald-200 max-h-48 overflow-y-auto whitespace-pre-wrap">
          {setupLogs.join("\n")}
        </pre>
      )}

      {/* Settings Grid */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        {/* Ollama */}
        <div className="rounded-xl border border-studio-border bg-studio-panel p-4 space-y-2.5 text-xs">
          <div className="font-bold text-sky-400">Ollama Local (Chống OOM RTX 3050 4GB)</div>
          <label className="block space-y-1">
            <span className="text-slate-400">Endpoint</span>
            <input
              value={settings.ollama.base_url}
              onChange={(e) => setSettings({ ...settings, ollama: { ...settings.ollama, base_url: e.target.value } })}
              className="w-full px-2.5 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
            />
          </label>
          <div className="grid grid-cols-3 gap-2">
            <label className="space-y-1">
              <span className="text-slate-400">Model</span>
              <input
                value={settings.ollama.model}
                onChange={(e) => setSettings({ ...settings, ollama: { ...settings.ollama, model: e.target.value } })}
                className="w-full px-2 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
              />
            </label>
            <label className="space-y-1">
              <span className="text-slate-400">num_ctx</span>
              <input
                type="number"
                value={settings.ollama.num_ctx}
                onChange={(e) => setSettings({ ...settings, ollama: { ...settings.ollama, num_ctx: Number(e.target.value) } })}
                className="w-full px-2 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
              />
            </label>
            <label className="space-y-1">
              <span className="text-slate-400">num_batch</span>
              <input
                type="number"
                value={settings.ollama.num_batch}
                onChange={(e) => setSettings({ ...settings, ollama: { ...settings.ollama, num_batch: Number(e.target.value) } })}
                className="w-full px-2 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
              />
            </label>
          </div>
          <label className="flex items-center gap-2 text-slate-300">
            <input
              type="checkbox"
              checked={settings.ollama.cloud_advisor_enabled}
              onChange={(e) => setSettings({ ...settings, ollama: { ...settings.ollama, cloud_advisor_enabled: e.target.checked } })}
            />
            Bật công tắc dự phòng <code>cloud_advisor</code> (TẮT mặc định)
          </label>
        </div>

        {/* Remote + Updater */}
        <div className="rounded-xl border border-studio-border bg-studio-panel p-4 space-y-2.5 text-xs">
          <div className="font-bold text-sky-400">RustDesk 60 FPS &amp; Cập nhật PinePlay v1.0.0</div>
          <div className="grid grid-cols-2 gap-2">
            <label className="space-y-1">
              <span className="text-slate-400">RustDesk ID Server</span>
              <input
                value={settings.rustdesk.id_server}
                onChange={(e) => setSettings({ ...settings, rustdesk: { ...settings.rustdesk, id_server: e.target.value } })}
                placeholder="host:21116"
                className="w-full px-2 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
              />
            </label>
            <label className="space-y-1">
              <span className="text-slate-400">Public Key (ed25519)</span>
              <input
                value={settings.rustdesk.public_key_ed25519}
                onChange={(e) => setSettings({ ...settings, rustdesk: { ...settings.rustdesk, public_key_ed25519: e.target.value } })}
                placeholder="id_ed25519.pub"
                className="w-full px-2 py-1.5 rounded bg-studio-card border border-studio-border outline-none"
              />
            </label>
          </div>
          <div className="flex flex-wrap gap-2">
            <button
              onClick={() => void call<{ message: string }>("test_rustdesk_connection").then((r) => setRdMsg(r.message))}
              className="px-2.5 py-1.5 rounded bg-studio-card border border-studio-border hover:border-studio-accent"
            >
              Test 21116
            </button>
            <button
              onClick={() => void call<string>("launch_rustdesk").then(setRdMsg).catch((e) => setRdMsg(String(e)))}
              className="px-2.5 py-1.5 rounded bg-studio-card border border-studio-border hover:border-studio-accent"
            >
              Mở RustDesk
            </button>
            <button
              onClick={() => void checkUpdate()}
              className="px-2.5 py-1.5 rounded bg-sky-500/20 border border-sky-500/40 text-sky-200 flex items-center gap-1"
            >
              <DownloadCloud className="w-3.5 h-3.5" /> Kiểm tra cập nhật
            </button>
          </div>
          {(rdMsg || updateMsg) && <div className="text-[11px] text-slate-300">{rdMsg || updateMsg}</div>}
        </div>
      </div>

      {/* Windows-MCP 21 tools */}
      <div className="rounded-xl border border-studio-border bg-studio-panel p-4 space-y-3 text-xs">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="font-bold text-sky-400">Windows-MCP (21 công cụ — CursorTouch/Windows-MCP)</div>
          <label className="flex items-center gap-2 px-2.5 py-1 rounded-lg border border-red-500/40 bg-red-500/10 text-red-200 font-semibold">
            <ShieldAlert className="w-3.5 h-3.5" />
            <input
              type="checkbox"
              checked={settings.mcp_hub.allow_windows_shell_registry}
              onChange={(e) =>
                setSettings({
                  ...settings,
                  mcp_hub: { ...settings.mcp_hub, allow_windows_shell_registry: e.target.checked },
                })
              }
            />
            Mở khóa nhóm Shell/PowerShell/CMD &amp; Registry (vẫn hỏi duyệt Vàng)
          </label>
        </div>
        <div className="grid grid-cols-2 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-7 gap-2">
          {winTools.map((t) => {
            const enabled = Boolean(settings.mcp_hub.windows_mcp_tools_enabled[t.name]);
            const lockedByPolicy = t.is_shell_or_registry && !settings.mcp_hub.allow_windows_shell_registry;
            return (
              <label
                key={t.name}
                title={t.description}
                className={`flex items-center gap-1.5 px-2 py-1.5 rounded-lg border text-[11px] ${
                  t.is_shell_or_registry
                    ? "border-red-500/35 bg-red-500/10 text-red-200"
                    : "border-studio-border bg-studio-card text-slate-200"
                }`}
              >
                <input
                  type="checkbox"
                  disabled={lockedByPolicy}
                  checked={enabled && !lockedByPolicy}
                  onChange={(e) =>
                    setSettings({
                      ...settings,
                      mcp_hub: {
                        ...settings.mcp_hub,
                        windows_mcp_tools_enabled: {
                          ...settings.mcp_hub.windows_mcp_tools_enabled,
                          [t.name]: e.target.checked,
                        },
                      },
                    })
                  }
                />
                <span className="truncate">{t.name}</span>
              </label>
            );
          })}
        </div>
      </div>

      <div className="flex items-center gap-3 pb-4">
        <button
          onClick={() => void saveSettings()}
          className="px-4 py-2 rounded-lg bg-studio-accent text-slate-950 text-xs font-bold hover:bg-sky-300"
        >
          Lưu cấu hình
        </button>
        {saveNote && <span className="text-xs text-emerald-300">{saveNote}</span>}
      </div>
    </div>
  );
};
