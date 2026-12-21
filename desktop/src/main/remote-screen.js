const crypto = require("node:crypto");
const path = require("node:path");
const {
  YELLOW_ACTIONS,
  hasRedPattern,
  formatYellowConfirmDetails,
} = require("./pc-executor");
const { enforceContractSecurity, normalizeEnvelope } = require("../ai/core-bridge");
const { looksLikePcActionRequest, preRoute } = require("../ai/local-router");

const DEFAULT_CAPTURE_PROFILE = Object.freeze({
  maxWidth: 1280,
  maxHeight: 720,
  maxFrameRate: 18,
  maxBitrateBps: 1800000,
});

const DEFAULT_ICE_SERVERS = Object.freeze([
  { urls: "stun:stun.cloudflare.com:3478" },
  { urls: "stun:stun.l.google.com:19302" },
]);

function clampCaptureProfile(raw = {}) {
  const maxWidth = Math.min(1920, Math.max(640, Number(raw.maxWidth || DEFAULT_CAPTURE_PROFILE.maxWidth)));
  const maxHeight = Math.min(1080, Math.max(360, Number(raw.maxHeight || DEFAULT_CAPTURE_PROFILE.maxHeight)));
  const maxFrameRate = Math.min(20, Math.max(5, Number(raw.maxFrameRate || DEFAULT_CAPTURE_PROFILE.maxFrameRate)));
  const maxBitrateBps = Math.min(2500000, Math.max(500000, Number(raw.maxBitrateBps || DEFAULT_CAPTURE_PROFILE.maxBitrateBps)));
  return { maxWidth, maxHeight, maxFrameRate, maxBitrateBps };
}

function selectPrimaryScreenSource(sources, primaryDisplayId) {
  const list = Array.isArray(sources) ? sources : [];
  if (list.length === 0) return null;
  const targetId = String(primaryDisplayId ?? "");
  return list.find((s) => String(s.display_id || "") === targetId) || list[0];
}

class RemoteScreenHost {
  constructor(options = {}) {
    this.authSync = options.authSync;
    this.preloadPath = options.preloadPath || path.join(__dirname, "..", "preload", "remote-screen-preload.js");
    this.htmlPath = options.htmlPath || path.join(__dirname, "remote-screen-host.html");
    this.getDesktopSources = options.getDesktopSources || null;
    this.getPrimaryDisplayId = options.getPrimaryDisplayId || (() => "");
    this.createPeerWindow = options.createPeerWindow || null;
    this.onStatusChange = options.onStatusChange || (() => {});
    this.pollIntervalMs = Number(options.pollIntervalMs || 1200);
    this._customIceServers = Array.isArray(options.iceServers) && options.iceServers.length > 0
      ? options.iceServers
      : null;
    this.iceServers = this._customIceServers || DEFAULT_ICE_SERVERS;
    this.turnConfigured = false;
    this.connectionPath = "unknown";

    this.enabled = false;
    this.status = "off";
    this.statusText = "Đang tắt";
    this.activeSessionId = "";
    this.selectedSourceName = "";
    this.peerWindow = null;
    this._peerReady = false;
    this._pendingPeerCommands = [];
    this.pollTimer = null;
    this.pollingInFlight = false;
    this.captureProfile = clampCaptureProfile(options.captureProfile);
  }

  getStatus() {
    return {
      enabled: this.enabled,
      status: this.status,
      statusText: this.statusText,
      activeSessionId: this.activeSessionId,
      selectedSourceName: this.selectedSourceName,
      profile: this.captureProfile,
      turnConfigured: this.turnConfigured,
      connectionPath: this.connectionPath,
    };
  }

  async resolveIceServers({ forceRefresh = false } = {}) {
    if (this.authSync && typeof this.authSync.fetchRemoteIceServers === "function") {
      try {
        const res = await this.authSync.fetchRemoteIceServers({ forceRefresh });
        if (res && Array.isArray(res.iceServers) && res.iceServers.length > 0) {
          this.iceServers = res.iceServers;
          this.turnConfigured = Boolean(res.turnConfigured);
          return {
            iceServers: this.iceServers,
            turnConfigured: this.turnConfigured,
            provider: res.provider || "remote",
          };
        }
      } catch {
        // fallback cleanly below
      }
    }
    this.iceServers = this._customIceServers || DEFAULT_ICE_SERVERS;
    this.turnConfigured = false;
    return {
      iceServers: this.iceServers,
      turnConfigured: false,
      provider: "stun_fallback",
    };
  }

  _emitStatus(status, statusText) {
    this.status = status;
    this.statusText = statusText;
    try {
      this.onStatusChange(this.getStatus());
    } catch {
      // ignore listener errors
    }
  }

  _sendToPeer(cmd) {
    if (!this.peerWindow || (typeof this.peerWindow.isDestroyed === "function" && this.peerWindow.isDestroyed())) {
      return;
    }
    if (!this._peerReady && cmd && cmd.type !== "start" && cmd.type !== "stop") {
      this._pendingPeerCommands.push(cmd);
      return;
    }
    if (this.peerWindow.webContents && typeof this.peerWindow.webContents.send === "function") {
      this.peerWindow.webContents.send("remote-host:command", cmd);
    }
  }

  _flushPendingPeerCommands() {
    const queued = this._pendingPeerCommands.splice(0, this._pendingPeerCommands.length);
    for (const cmd of queued) {
      this._sendToPeer(cmd);
    }
  }

  _defaultGetDesktopSources() {
    const { desktopCapturer } = require("electron");
    return desktopCapturer.getSources({
      types: ["screen"],
      thumbnailSize: { width: 160, height: 90 },
    });
  }

  _defaultGetPrimaryDisplayId() {
    const { screen } = require("electron");
    const primary = screen.getPrimaryDisplay();
    return primary ? primary.id : "";
  }

  _defaultCreatePeerWindow() {
    const { BrowserWindow } = require("electron");
    const win = new BrowserWindow({
      show: false,
      width: 320,
      height: 180,
      skipTaskbar: true,
      backgroundColor: "#000000",
      webPreferences: {
        preload: this.preloadPath,
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: false,
        backgroundThrottling: false,
      },
    });
    if (win.webContents && win.webContents.session) {
      const ses = win.webContents.session;
      const allowSet = new Set(["media", "display-capture"]);
      if (typeof ses.setPermissionRequestHandler === "function") {
        ses.setPermissionRequestHandler((_wc, permission, callback) => callback(allowSet.has(permission)));
      }
      if (typeof ses.setPermissionCheckHandler === "function") {
        ses.setPermissionCheckHandler((_wc, permission) => allowSet.has(permission));
      }
    }
    win.loadFile(this.htmlPath);
    return win;
  }

  async start(opts = {}) {
    if (this.enabled) return this.getStatus();
    if (!this.authSync || typeof this.authSync.hasActiveSession !== "function" || !this.authSync.hasActiveSession()) {
      this._emitStatus("error", "Hãy đăng nhập tài khoản Google trước khi bật xem từ xa.");
      return { ...this.getStatus(), ok: false, error: this.statusText };
    }

    this.captureProfile = clampCaptureProfile(opts.profile || this.captureProfile);
    const fetchSources = this.getDesktopSources || (() => this._defaultGetDesktopSources());
    const getDisplayId = this.getPrimaryDisplayId || (() => this._defaultGetPrimaryDisplayId());
    const sources = await fetchSources();
    const primary = selectPrimaryScreenSource(sources, getDisplayId());
    if (!primary || !primary.id) {
      this._emitStatus("error", "Không tìm thấy màn hình chính để chia sẻ.");
      return { ...this.getStatus(), ok: false, error: this.statusText };
    }

    this.enabled = true;
    this.selectedSourceName = String(primary.name || "Màn hình chính");
    this.activeSessionId = "";
    this.connectionPath = "unknown";

    await this.resolveIceServers({ forceRefresh: Boolean(opts.forceRefreshIce) });

    const buildWindow = this.createPeerWindow || (() => this._defaultCreatePeerWindow());
    this.peerWindow = buildWindow();
    this._peerReady = false;
    this._pendingPeerCommands = [];

    const startPayload = {
      type: "start",
      sourceId: primary.id,
      ...this.captureProfile,
      iceServers: this.iceServers,
      iceTransportPolicy: "all",
    };
    if (this.peerWindow && this.peerWindow.webContents && typeof this.peerWindow.webContents.once === "function") {
      this.peerWindow.webContents.once("did-finish-load", () => {
        if (!this.enabled) return;
        this._peerReady = true;
        this._sendToPeer(startPayload);
        this._flushPendingPeerCommands();
      });
    } else {
      this._peerReady = true;
      this._sendToPeer(startPayload);
    }

    this._emitStatus("waiting", "Đang chờ điện thoại kết nối...");
    if (this.authSync && typeof this.authSync.postRemoteSignal === "function") {
      await this.authSync
        .postRemoteSignal({
          session_id: `ready_${crypto.randomUUID().slice(0, 8)}`,
          sender: "pc",
          target: "mobile",
          kind: "pc_ready",
          payload: {
            screen_name: this.selectedSourceName,
            max_width: this.captureProfile.maxWidth,
            max_height: this.captureProfile.maxHeight,
            max_fps: this.captureProfile.maxFrameRate,
          },
        })
        .catch(() => null);
    }

    if (this.pollTimer) clearInterval(this.pollTimer);
    this.pollTimer = setInterval(() => {
      this.pollSignalsOnce().catch(() => null);
    }, this.pollIntervalMs);

    return { ...this.getStatus(), ok: true };
  }

  async reconnect() {
    if (!this.enabled) {
      return this.start({ forceRefreshIce: true });
    }
    this.connectionPath = "unknown";
    await this.resolveIceServers({ forceRefresh: true });
    if (this.activeSessionId) {
      this._sendToPeer({
        type: "update_ice_servers",
        iceServers: this.iceServers,
        iceTransportPolicy: "all",
        restart: true,
      });
      this._emitStatus("connecting", "Đang làm mới kết nối tới điện thoại...");
    } else {
      this._sendToPeer({
        type: "update_ice_servers",
        iceServers: this.iceServers,
        iceTransportPolicy: "all",
        restart: false,
      });
      if (this.authSync && typeof this.authSync.postRemoteSignal === "function") {
        await this.authSync
          .postRemoteSignal({
            session_id: `ready_${crypto.randomUUID().slice(0, 8)}`,
            sender: "pc",
            target: "mobile",
            kind: "pc_ready",
            payload: {
              screen_name: this.selectedSourceName,
              max_width: this.captureProfile.maxWidth,
              max_height: this.captureProfile.maxHeight,
              max_fps: this.captureProfile.maxFrameRate,
            },
          })
          .catch(() => null);
      }
      this._emitStatus("waiting", "Đã làm mới kết nối — đang chờ điện thoại...");
    }
    return { ...this.getStatus(), ok: true };
  }

  async stop() {
    const prevSession = this.activeSessionId;
    this.enabled = false;
    if (this.pollTimer) {
      clearInterval(this.pollTimer);
      this.pollTimer = null;
    }
    this._sendToPeer({ type: "stop" });
    if (prevSession && this.authSync && typeof this.authSync.postRemoteSignal === "function") {
      await this.authSync
        .postRemoteSignal({
          session_id: prevSession,
          sender: "pc",
          target: "mobile",
          kind: "hangup",
          payload: { reason: "pc_stopped" },
        })
        .catch(() => null);
    }
    if (this.peerWindow) {
      try {
        if (typeof this.peerWindow.isDestroyed !== "function" || !this.peerWindow.isDestroyed()) {
          if (typeof this.peerWindow.destroy === "function") this.peerWindow.destroy();
          else if (typeof this.peerWindow.close === "function") this.peerWindow.close();
        }
      } catch {
        // ignore
      }
      this.peerWindow = null;
    }
    this._peerReady = false;
    this._pendingPeerCommands = [];
    this.activeSessionId = "";
    this.selectedSourceName = "";
    this.connectionPath = "unknown";
    this._emitStatus("off", "Đang tắt");
    return { ...this.getStatus(), ok: true };
  }

  async pollSignalsOnce() {
    if (!this.enabled || this.pollingInFlight) return [];
    if (!this.authSync || typeof this.authSync.pollRemoteSignals !== "function") return [];
    this.pollingInFlight = true;
    try {
      const signals = await this.authSync.pollRemoteSignals({ target: "pc", consume: true });
      for (const sig of signals) {
        if (!sig || !sig.kind) continue;
        let forwardPayload = sig.payload || {};
        if (sig.kind === "request_offer") {
          const isReconnect = Boolean(this.activeSessionId) || Boolean(forwardPayload.refresh_ice);
          const resolved = await this.resolveIceServers({ forceRefresh: isReconnect });
          this.activeSessionId = String(sig.session_id || "");
          this.connectionPath = "unknown";
          forwardPayload = {
            ...forwardPayload,
            iceServers: resolved.iceServers,
            iceTransportPolicy: "all",
          };
          this._emitStatus("connecting", "Đang thiết lập kết nối với điện thoại...");
        } else if (sig.kind === "hangup" && sig.session_id === this.activeSessionId) {
          this.activeSessionId = "";
          this.connectionPath = "unknown";
          this._emitStatus("waiting", "Đang chờ điện thoại kết nối...");
        }
        this._sendToPeer({
          type: sig.kind,
          session_id: sig.session_id,
          payload: forwardPayload,
        });
      }
      return signals;
    } finally {
      this.pollingInFlight = false;
    }
  }

  async handleHostSignal(signalPayload) {
    if (!this.enabled || !signalPayload || !signalPayload.kind) return false;
    if (!this.authSync || typeof this.authSync.postRemoteSignal !== "function") return false;
    const res = await this.authSync.postRemoteSignal({
      session_id: String(signalPayload.session_id || this.activeSessionId || ""),
      sender: "pc",
      target: "mobile",
      kind: signalPayload.kind,
      payload: signalPayload.payload || {},
    });
    return Boolean(res && res.ok);
  }

  handleHostState(statePayload = {}) {
    if (!this.enabled) return;
    const st = String(statePayload.status || "");
    if (st === "connected") {
      this.connectionPath = String(statePayload.connectionPath || "unknown");
      const label = statePayload.detail || (
        this.connectionPath === "relay"
          ? "Đã kết nối qua chuyển tiếp với điện thoại"
          : this.connectionPath === "direct"
            ? "Đã kết nối trực tiếp với điện thoại"
            : "Đã kết nối điện thoại"
      );
      this._emitStatus("connected", label);
    } else if (st === "reconnecting") {
      this._emitStatus("connecting", statePayload.detail || "Mạng vừa gián đoạn, đang tự thử kết nối lại...");
    } else if (st === "connecting") {
      this._emitStatus("connecting", statePayload.detail || "Đang thiết lập kết nối với điện thoại...");
    } else if (st === "failed") {
      this.connectionPath = "unknown";
      this._emitStatus("error", statePayload.detail || "Kết nối bị gián đoạn — hãy bấm Kết nối lại.");
    } else if (st === "waiting") {
      this.connectionPath = "unknown";
      this._emitStatus("waiting", statePayload.detail || "Đang chờ điện thoại kết nối...");
    } else if (st === "error") {
      this.connectionPath = "unknown";
      this._emitStatus("error", statePayload.detail || "Không thể chia sẻ màn hình.");
    }
  }
}

async function processRemoteCommand({
  command,
  localRouter,
  pcExecutor,
  toolsRouter = null,
  authSync,
  onUiNotify = null,
}) {
  if (!command || !command.command_id || !authSync || typeof authSync.ackRemoteCommand !== "function") {
    return { ok: false, skipped: true };
  }
  const commandId = String(command.command_id);
  const rawAction = String(command.action || "").trim();
  const rawArgs = command.args && typeof command.args === "object" ? command.args : {};
  const userText = String(command.user_text || "").trim();
  const chatBrainMode = ["auto", "local_fast", "local_pro", "cloud"].includes(command.chat_brain_mode)
    ? command.chat_brain_mode
    : "auto";

  const emitUi = (payload) => {
    if (typeof onUiNotify === "function") {
      try {
        onUiNotify(payload);
      } catch {
        // never break command processing for UI notification issues
      }
    }
  };

  // Hard red-tier defense in depth even for pre-confirmed payloads
  if (
    rawAction === "unsupported" ||
    hasRedPattern(userText) ||
    hasRedPattern(JSON.stringify(rawArgs))
  ) {
    const blockedMsg = "Lệnh chạm tới đường dẫn bí mật hoặc thao tác hệ thống nguy hiểm bị chặn cứng.";
    const ack = await authSync.ackRemoteCommand({
      command_id: commandId,
      status: "blocked",
      risk_tier: "red",
      requires_confirm: false,
      resolved_action: "unsupported",
      result_text: blockedMsg,
      source_device: "pc",
    });
    emitUi({
      ok: false,
      blocked: true,
      responseKind: "red_blocked",
      sourceLabel: "Từ điện thoại",
      openDrawer: true,
      text: `[Từ điện thoại] ${blockedMsg}`,
    });
    return { ok: false, blocked: true, status: "blocked", ack };
  }

  // Confirmed yellow-tier command approved explicitly by the user
  if (command.status === "confirmed") {
    const envCheck = enforceContractSecurity(
      normalizeEnvelope({
        action: rawAction,
        args: rawArgs,
        source_device: "mobile",
        requires_confirm: true,
      }),
      { userText }
    );
    if (envCheck.risk_tier === "red" || envCheck.action === "unsupported") {
      const blockedMsg = envCheck.args?.reason || "Đã chặn cứng lệnh nguy hiểm từ điện thoại.";
      await authSync.ackRemoteCommand({
        command_id: commandId,
        status: "blocked",
        risk_tier: "red",
        requires_confirm: false,
        resolved_action: "unsupported",
        result_text: blockedMsg,
        source_device: "pc",
      });
      return { ok: false, blocked: true, status: "blocked" };
    }
    const execRes = pcExecutor
      ? await pcExecutor.execute(envCheck.action, envCheck.args, { confirmed: true, sourceDevice: "mobile" })
      : { ok: false, text: "Bộ thực thi trên máy tính chưa sẵn sàng." };
    const finalStatus = execRes && execRes.blocked ? "blocked" : execRes && execRes.ok ? "done" : "error";
    const resultText = (execRes && execRes.text) || (execRes && execRes.ok ? "Đã thực hiện thao tác." : "Thao tác chưa hoàn tất.");
    await authSync.ackRemoteCommand({
      command_id: commandId,
      status: finalStatus,
      risk_tier: finalStatus === "blocked" ? "red" : "yellow",
      requires_confirm: false,
      resolved_action: envCheck.action,
      result_text: resultText,
      source_label: "Trên máy",
      source_device: "pc",
    });
    emitUi({
      ok: Boolean(execRes && execRes.ok),
      blocked: finalStatus === "blocked",
      responseKind: finalStatus === "blocked" ? "red_blocked" : "green_action",
      actionName: envCheck.action,
      sourceLabel: "Từ điện thoại",
      openDrawer: true,
      text: resultText,
    });
    return { ok: Boolean(execRes && execRes.ok), status: finalStatus, resultText };
  }

  // Queued command: ALWAYS pass through LocalRouter (chat) + enforceContractSecurity
  const replyMobileChat = async () => {
    if (toolsRouter && typeof toolsRouter._replyConversational === "function") {
      const convRes = await toolsRouter._replyConversational({
        text: userText,
        mode: "fast",
        chatBrainMode,
        triggerSource: "remote",
      });
      const replyText = (convRes && convRes.text) || "Trợ lý trên máy hiện chưa sẵn sàng.";
      const srcLabel = (convRes && convRes.sourceLabel) || "Trên máy";
      await authSync.ackRemoteCommand({
        command_id: commandId,
        status: convRes && convRes.ok !== false ? "done" : "error",
        risk_tier: "green",
        requires_confirm: false,
        resolved_action: "chat_reply",
        result_text: replyText,
        source_label: srcLabel,
        source_device: "pc",
      });
      emitUi({
        ok: Boolean(convRes && convRes.ok !== false),
        responseKind: "chat",
        sourceLabel: "Từ điện thoại",
        openDrawer: false,
        text: replyText,
      });
      return { ok: Boolean(convRes && convRes.ok !== false), status: convRes && convRes.ok !== false ? "done" : "error", resultText: replyText };
    }
    if (localRouter && typeof localRouter.chatLocalCodeMath === "function") {
      const chatRes = await localRouter.chatLocalCodeMath(userText);
      const replyText = (chatRes && chatRes.ok ? chatRes.text : chatRes && chatRes.error) || "Trợ lý trên máy hiện chưa sẵn sàng.";
      await authSync.ackRemoteCommand({
        command_id: commandId,
        status: chatRes && chatRes.ok ? "done" : "error",
        risk_tier: "green",
        requires_confirm: false,
        resolved_action: "chat_reply",
        result_text: replyText,
        source_label: "Trên máy",
        source_device: "pc",
      });
      emitUi({
        ok: Boolean(chatRes && chatRes.ok),
        responseKind: "chat",
        sourceLabel: "Từ điện thoại",
        openDrawer: false,
        text: replyText,
      });
      return { ok: Boolean(chatRes && chatRes.ok), status: chatRes && chatRes.ok ? "done" : "error", resultText: replyText };
    }
    return null;
  };

  let decision;
  let routeMeta = {};
  if (rawAction === "chat_command") {
    const preCheck = preRoute(userText, true);
    if (!preCheck.decision && !looksLikePcActionRequest(userText)) {
      const convHandled = await replyMobileChat();
      if (convHandled) return convHandled;
    }
    if (!localRouter || typeof localRouter.route !== "function") {
      await authSync.ackRemoteCommand({
        command_id: commandId,
        status: "error",
        result_text: "Bộ định tuyến trên máy tính chưa sẵn sàng.",
        source_device: "pc",
      });
      return { ok: false, status: "error" };
    }
    const routed = await localRouter.route(userText, {
      sessionId: "remote_mobile",
      sourceApp: "pineplay-ios",
      sourceDevice: "mobile",
      chatBrainMode,
      skipLog: false,
    });
    decision = routed.decision;
    routeMeta = routed.meta || {};
    if (decision && decision.action === "clarify" && routeMeta.route !== "guard_negation") {
      const convHandled = await replyMobileChat();
      if (convHandled) return convHandled;
    }
  } else {
    const secured = enforceContractSecurity(
      normalizeEnvelope({
        action: rawAction,
        args: rawArgs,
        source_device: "mobile",
      }),
      { userText }
    );
    decision = {
      action: secured.action,
      args: secured.args,
      requires_confirm: secured.requires_confirm,
    };
    routeMeta = {
      model: "contract",
      downgraded_reason: null,
    };
  }

  const action = String(decision?.action || "clarify");
  const args = decision?.args && typeof decision.args === "object" ? decision.args : {};
  const sourceLabel = routeMeta.model === "none" ? "Trực tuyến" : "Trên máy";

  if (action === "unsupported") {
    const reason = args.reason || "Lệnh bị chặn cứng vì lý do an toàn.";
    await authSync.ackRemoteCommand({
      command_id: commandId,
      status: "blocked",
      risk_tier: "red",
      requires_confirm: false,
      resolved_action: "unsupported",
      result_text: reason,
      source_label: sourceLabel,
      source_device: "pc",
    });
    emitUi({
      ok: false,
      blocked: true,
      responseKind: "red_blocked",
      sourceLabel: "Từ điện thoại",
      openDrawer: true,
      text: reason,
    });
    return { ok: false, blocked: true, status: "blocked" };
  }

  if (action === "clarify") {
    const question = args.question || "Mình chưa rõ yêu cầu, bạn diễn đạt lại ngắn gọn nhé.";
    await authSync.ackRemoteCommand({
      command_id: commandId,
      status: "done",
      risk_tier: "green",
      requires_confirm: false,
      resolved_action: "clarify",
      result_text: question,
      source_label: sourceLabel,
      source_device: "pc",
    });
    return { ok: true, status: "done", resultText: question };
  }

  // Yellow-tier: NEVER auto-run; wait for explicit confirmation from iPhone or PC
  if (decision.requires_confirm || YELLOW_ACTIONS.has(action)) {
    const confirmDetails = formatYellowConfirmDetails(action, args, "mobile");
    const pendingAction = {
      command_id: commandId,
      action,
      args,
      requires_confirm: true,
      source_device: "mobile",
    };
    await authSync.ackRemoteCommand({
      command_id: commandId,
      status: "pending_confirm",
      risk_tier: "yellow",
      requires_confirm: true,
      resolved_action: action,
      pending_action: pendingAction,
      confirm_details: confirmDetails,
      result_text: confirmDetails,
      source_label: sourceLabel,
      downgraded_reason: routeMeta.downgraded_reason || null,
      source_device: "pc",
    });
    emitUi({
      ok: true,
      openDrawer: true,
      responseKind: "yellow_confirm",
      actionName: action,
      sourceLabel: "Từ điện thoại",
      requiresConfirm: true,
      pendingAction,
      confirmDetails,
      text: confirmDetails,
    });
    return { ok: true, status: "pending_confirm", pendingAction, confirmDetails };
  }

  // Green-tier: auto-execute cleanly through pc-executor.js or toolsRouter
  let execRes;
  if (pcExecutor && typeof pcExecutor.execute === "function" && (action.startsWith("fs_") || action.startsWith("sys_") || action.startsWith("term_"))) {
    execRes = await pcExecutor.execute(action, args, { confirmed: false, sourceDevice: "mobile" });
    if (action === "fs_read_file" && execRes && execRes.ok && localRouter && typeof localRouter.markFileRead === "function") {
      localRouter.markFileRead(args.path);
    }
  } else if (toolsRouter && typeof toolsRouter.executeLocalRouterDecision === "function") {
    execRes = await toolsRouter.executeLocalRouterDecision(decision, routeMeta, {
      triggerSource: "remote",
      sourceDevice: "mobile",
      originalText: userText,
    });
  } else {
    execRes = { ok: false, text: `Chưa nối bộ thực thi cho lệnh ${action}.` };
  }

  const finalStatus = execRes && execRes.blocked ? "blocked" : execRes && execRes.ok !== false ? "done" : "error";
  const prefix = routeMeta.downgraded_reason === "read_before_edit"
    ? "Đã tự động đọc tệp trước khi đề xuất chỉnh sửa.\n\n"
    : "";
  const resultText = `${prefix}${(execRes && execRes.text) || "Đã hoàn tất thao tác."}`;

  await authSync.ackRemoteCommand({
    command_id: commandId,
    status: finalStatus,
    risk_tier: finalStatus === "blocked" ? "red" : "green",
    requires_confirm: false,
    resolved_action: action,
    result_text: resultText,
    source_label: sourceLabel,
    downgraded_reason: routeMeta.downgraded_reason || null,
    source_device: "pc",
  });
  emitUi({
    ok: Boolean(execRes && execRes.ok !== false),
    blocked: finalStatus === "blocked",
    responseKind: finalStatus === "blocked" ? "red_blocked" : "green_action",
    actionName: action,
    sourceLabel: "Từ điện thoại",
    downgradedReason: routeMeta.downgraded_reason || null,
    openDrawer: false,
    text: resultText,
  });
  return { ok: finalStatus === "done", status: finalStatus, resultText };
}

module.exports = {
  RemoteScreenHost,
  processRemoteCommand,
  DEFAULT_CAPTURE_PROFILE,
  DEFAULT_ICE_SERVERS,
  clampCaptureProfile,
  selectPrimaryScreenSource,
};
