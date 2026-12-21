const fs = require("node:fs");
const path = require("node:path");
const {
  app,
  BrowserWindow,
  Menu,
  Notification,
  Tray,
  WebContentsView,
  desktopCapturer,
  dialog,
  globalShortcut,
  ipcMain,
  nativeImage,
  safeStorage,
  session,
  shell,
  clipboard,
  screen,
} = require("electron");

const { PLATFORMS, ensureMediaFolders } = require("../config/app-config");
const { AccountStore, SOCIAL_PARTITION, getPartitionForPlatform } = require("./account-manager");
const { AuthSyncService } = require("./auth-sync");
const { buildPlatformCosmeticCss, shouldBlockRequest } = require("../adblock/rules");
const { buildPlatformRuntimeScript } = require("../adblock/inject");
const { MediaDownloader } = require("./downloader");
const { StudioEngine } = require("./studio-engine");
const { PipWindowController } = require("./pip-window");
const { SnipOverlayController } = require("./snip-overlay");
const { RemoteScreenHost, processRemoteCommand } = require("./remote-screen");
const { GeminiClient, buildExtractionPrompt } = require("../ai/gemini-client");
const { ContentScanner } = require("../ai/content-scanner");
const { LocalRouter } = require("../ai/local-router");
const { ToolsRouter } = require("../ai/tools-router");
const { probeHardware, selectAiProfile } = require("./hardware-profile");
const { ModelManager } = require("./model-manager");
const { PcExecutor, YELLOW_ACTIONS } = require("./pc-executor");
const { AppUpdaterController } = require("./updater");
const {
  appendStartupLog,
  readGpuCompatState,
  writeGpuCompatState,
  shouldDisableHardwareAcceleration,
  recordGpuCrashAndShouldRelaunch,
} = require("./startup-guard");

function readCliArgValue(prefix) {
  for (const arg of process.argv) {
    if (arg.startsWith(prefix)) {
      return arg.slice(prefix.length);
    }
  }
  return "";
}

const isSmokeTest = process.argv.includes("--smoke-test");
const smokeReportPath = readCliArgValue("--smoke-report=");
const customUserDataDir = readCliArgValue("--user-data-dir=");
if (customUserDataDir) {
  app.setPath("userData", path.resolve(customUserDataDir));
}

const USER_DATA_DIR = app.getPath("userData");
const STARTUP_LOG_FILE = path.join(USER_DATA_DIR, "startup.log");
const GPU_COMPAT_FILE = path.join(USER_DATA_DIR, "gpu-compat.json");

const initialGpuCompat = readGpuCompatState(GPU_COMPAT_FILE);
if (shouldDisableHardwareAcceleration(initialGpuCompat, process.argv, process.env)) {
  app.disableHardwareAcceleration();
  appendStartupLog(STARTUP_LOG_FILE, "INFO", "Hardware acceleration disabled on startup", {
    fromSavedState: Boolean(initialGpuCompat.disableHardwareAcceleration),
    reason: initialGpuCompat.reason || "cli-or-env",
  });
} else {
  appendStartupLog(STARTUP_LOG_FILE, "INFO", "Starting PinePlay PC with hardware acceleration");
}

const APP_ROOT = app.isPackaged ? app.getAppPath() : path.resolve(__dirname, "../..");
const ASSETS_DIR = path.join(APP_ROOT, "assets");
const RENDERER_DIR = path.join(APP_ROOT, "src", "renderer");
const PRELOAD_DIR = path.join(APP_ROOT, "src", "preload");

let mainWindow = null;
let tray = null;
let isQuitting = false;
let hasShownMain = false;
let pollTimer = null;
let sweepTimer = null;
let remoteCmdTimer = null;
const inFlightRemoteCommandIds = new Set();

let accountStore = null;
let authSync = null;
let modelManager = null;
let pcExecutor = null;
let localRouter = null;
let remoteScreenHost = null;
let activeAiAbort = null;
let downloader = null;
let studioEngine = null;
let pipController = null;
let snipController = null;
let geminiClient = null;
let contentScanner = null;
let toolsRouter = null;
let appUpdater = null;

const platformViews = new Map();
const sleepingViewUrls = new Map();
const viewLastUsedAt = new Map();
const configuredSessions = new WeakSet();
const unreadCounts = { facebook: 0, messenger: 0, discord: 0 };

const shellDiagnostics = {
  didFailLoadErrors: [],
  renderProcessGone: [],
  consoleErrors: [],
};

let currentRoute = "youtube";
let uiOverlayState = {
  sidebarExpanded: false,
  drawerOpen: false,
  spotlightOpen: false,
  accountMenuOpen: false,
  modalOpen: false,
  focusMode: false,
  hasActiveMedia: false,
  updateBannerOpen: false,
};

let lastMediaMeta = {
  platform: "",
  title: "",
  author: "",
  isPlaying: false,
  currentTime: 0,
  duration: 0,
  mediaUrl: "",
};

function emitToShell(channel, data) {
  if (mainWindow && !mainWindow.isDestroyed() && !mainWindow.webContents.isDestroyed()) {
    mainWindow.webContents.send(channel, data);
  }
}

function getPlatformIcon() {
  const pngPath = path.join(ASSETS_DIR, "icon.png");
  if (fs.existsSync(pngPath)) {
    return nativeImage.createFromPath(pngPath);
  }
  return nativeImage.createEmpty();
}

function showStartupErrorBox(title, body) {
  appendStartupLog(STARTUP_LOG_FILE, "ERROR", `${title}: ${body}`);
  if (!isSmokeTest) {
    try {
      dialog.showErrorBox(title, `${body}\n\nNhật ký khởi động: ${STARTUP_LOG_FILE}`);
    } catch {
      // ignore if dialog unavailable before ready
    }
  }
}

function isAuthPopupUrl(rawUrl) {
  const lower = String(rawUrl || "").toLowerCase();
  return (
    lower.includes("accounts.google.com") ||
    lower.includes("facebook.com/login") ||
    lower.includes("facebook.com/v") ||
    lower.includes("discord.com/oauth2") ||
    lower.includes("tiktok.com/login") ||
    lower.includes("oauth")
  );
}

function ensureSessionConfigured(partitionName) {
  const ses = session.fromPartition(partitionName);
  if (configuredSessions.has(ses)) {
    return ses;
  }
  configuredSessions.add(ses);

  ses.webRequest.onBeforeRequest({ urls: ["*://*/*"] }, (details, callback) => {
    const settings = accountStore ? accountStore.getPublicSettings() : {};
    const decision = shouldBlockRequest(details.url, settings);
    callback({ cancel: Boolean(decision.block) });
  });

  if (partitionName === SOCIAL_PARTITION) {
    ses.setPermissionRequestHandler((_webContents, permission, callback) => {
      const allowed = new Set([
        "media",
        "mediaKeySystem",
        "notifications",
        "fullscreen",
        "display-capture",
        "clipboard-read",
        "clipboard-sanitized-write",
      ]);
      callback(allowed.has(permission));
    });
    ses.setPermissionCheckHandler((_webContents, permission) => {
      const allowed = new Set(["media", "mediaKeySystem", "notifications", "fullscreen", "display-capture"]);
      return allowed.has(permission);
    });
    ses.setDisplayMediaRequestHandler(async (_request, callback) => {
      try {
        const sources = await desktopCapturer.getSources({ types: ["screen", "window"] });
        callback({ video: sources[0], audio: "loopback" });
      } catch {
        callback({});
      }
    });
  }

  return ses;
}

function parseUnreadFromTitle(title) {
  const m = String(title || "").match(/^\((\d+)\)\s*/);
  return m ? Number(m[1]) : 0;
}

function applyCosmeticAndAdblockToView(view, platformId) {
  if (!view || !view.webContents || view.webContents.isDestroyed()) return;
  const settings = accountStore.getPublicSettings();
  const css = buildPlatformCosmeticCss(platformId, settings);
  if (css) {
    view.webContents.insertCSS(css).catch(() => null);
  }
  const script = buildPlatformRuntimeScript(platformId, settings);
  view.webContents.executeJavaScript(script, true).catch(() => null);
}

function getOrCreatePlatformView(platformId) {
  const def = PLATFORMS[platformId];
  if (!def) return null;

  const activeAccount = accountStore.getActiveAccount();
  const expectedPartition = getPartitionForPlatform(platformId, activeAccount ? activeAccount.id : null);

  let entry = platformViews.get(platformId);
  if (entry && entry.partition !== expectedPartition) {
    try {
      if (mainWindow && !mainWindow.isDestroyed()) {
        mainWindow.contentView.removeChildView(entry.view);
      }
      entry.view.webContents.close();
    } catch {
      // ignore
    }
    platformViews.delete(platformId);
    entry = null;
  }

  if (entry) {
    if (sleepingViewUrls.has(platformId)) {
      const wakeUrl = sleepingViewUrls.get(platformId);
      sleepingViewUrls.delete(platformId);
      entry.view.webContents.loadURL(wakeUrl).catch(() => null);
    }
    viewLastUsedAt.set(platformId, Date.now());
    return entry.view;
  }

  ensureSessionConfigured(expectedPartition);
  const view = new WebContentsView({
    webPreferences: {
      partition: expectedPartition,
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      backgroundThrottling: platformId !== "discord",
    },
  });

  view.setBackgroundColor("#000000");

  view.webContents.setWindowOpenHandler(({ url }) => {
    if (isAuthPopupUrl(url)) {
      const popupWin = new BrowserWindow({
        width: 480,
        height: 660,
        parent: mainWindow || undefined,
        backgroundColor: "#000000",
        autoHideMenuBar: true,
        webPreferences: {
          partition: expectedPartition,
          contextIsolation: true,
          nodeIntegration: false,
        },
      });
      popupWin.webContents.on("did-navigate", (_ev, navUrl) => {
        if (/^about:blank$/i.test(navUrl)) {
          popupWin.close();
        }
      });
      popupWin.loadURL(url);
      return { action: "deny" };
    }
    if (/^https?:\/\//i.test(url)) {
      shell.openExternal(url).catch(() => null);
    }
    return { action: "deny" };
  });

  view.webContents.on("dom-ready", () => {
    applyCosmeticAndAdblockToView(view, platformId);
  });
  view.webContents.on("did-navigate-in-page", () => {
    applyCosmeticAndAdblockToView(view, platformId);
  });
  view.webContents.on("render-process-gone", (_ev, details) => {
    appendStartupLog(STARTUP_LOG_FILE, "WARN", `Platform view ${platformId} renderer gone`, details);
  });

  if (platformId === "messenger" && def.fallbackUrl) {
    view.webContents.on("did-fail-load", (_ev, errorCode) => {
      if (errorCode !== -3) {
        view.webContents.loadURL(def.fallbackUrl).catch(() => null);
      }
    });
  }

  if (def.supportsUnreadBadge) {
    view.webContents.on("page-title-updated", (_ev, title) => {
      const nextCount = parseUnreadFromTitle(title);
      const prevCount = unreadCounts[platformId] || 0;
      unreadCounts[platformId] = nextCount;
      emitToShell("platform:unread-updated", { ...unreadCounts });
      updateTrayTooltip();

      const settings = accountStore.getPublicSettings();
      if (
        !isSmokeTest &&
        !settings.lightMode &&
        nextCount > prevCount &&
        (platformId === "messenger" || platformId === "discord") &&
        Notification.isSupported()
      ) {
        const label = platformId === "messenger" ? "Messenger" : "Discord";
        new Notification({
          title: `PinePlay · ${label}`,
          body: `Bạn có ${nextCount} tin nhắn mới`,
        }).show();
      }
    });
  }

  view.webContents.on("context-menu", () => {
    const menu = Menu.buildFromTemplate([
      {
        label: "Tóm tắt / Bóc tách với Trợ lý",
        click: () => {
          triggerSummarizeActive({ mode: accountStore.getPublicSettings().aiMode || "fast" }).catch(() => null);
        },
      },
      { type: "separator" },
      { label: "Sao chép", role: "copy" },
      { label: "Dán", role: "paste" },
      { label: "Tải lại trang", click: () => view.webContents.reload() },
    ]);
    menu.popup({ window: mainWindow });
  });

  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.contentView.addChildView(view);
  }
  view.setVisible(false);
  if (!isSmokeTest) {
    view.webContents.loadURL(def.url).catch(() => null);
  } else {
    view.webContents.loadURL("about:blank").catch(() => null);
  }

  platformViews.set(platformId, { view, partition: expectedPartition, visible: false });
  viewLastUsedAt.set(platformId, Date.now());
  return view;
}

function layoutViews() {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  const [width, height] = mainWindow.getContentSize();
  const leftWidth = uiOverlayState.sidebarExpanded ? 196 : 52;
  const topHeight = uiOverlayState.updateBannerOpen ? 82 : 48;
  const rightWidth = uiOverlayState.drawerOpen ? 340 : 0;
  const bottomHeight = uiOverlayState.hasActiveMedia
    ? uiOverlayState.focusMode
      ? 36
      : 58
    : 0;

  const isPlatformRoute = Boolean(PLATFORMS[currentRoute]);
  const hasTransientPopup = Boolean(
    uiOverlayState.spotlightOpen || uiOverlayState.accountMenuOpen || uiOverlayState.modalOpen
  );
  const availWidth = width - leftWidth - rightWidth;
  const availHeight = height - topHeight - bottomHeight;
  const canShowPlatform = isPlatformRoute && !hasTransientPopup && availWidth >= 100 && availHeight >= 100;

  for (const [platformId, entry] of platformViews.entries()) {
    const view = entry.view;
    if (pipController && pipController.attachedView === view) {
      continue;
    }
    if (canShowPlatform && platformId === currentRoute) {
      view.setBounds({
        x: leftWidth,
        y: topHeight,
        width: availWidth,
        height: availHeight,
      });
      view.setVisible(true);
      entry.visible = true;
    } else {
      view.setVisible(false);
      entry.visible = false;
    }
  }
}

async function switchRoute(routeId, targetUrl = "") {
  currentRoute = routeId;
  if (PLATFORMS[routeId]) {
    const view = getOrCreatePlatformView(routeId);
    if (view && targetUrl && /^https?:\/\//i.test(targetUrl)) {
      view.webContents.loadURL(targetUrl).catch(() => null);
    }
  }
  layoutViews();
  emitStateUpdate();
}

function emitStateUpdate() {
  if (!accountStore) return;
  emitToShell("app:state-updated", {
    route: currentRoute,
    accounts: accountStore.listAccounts(),
    activeAccount: accountStore.getActiveAccount(),
    settings: accountStore.getPublicSettings(),
    unreadCounts: { ...unreadCounts },
    pipOpen: pipController ? pipController.isOpen() : false,
    hasAiCredential: geminiClient ? geminiClient.hasAnyAiCredential() : false,
    gpuCompat: readGpuCompatState(GPU_COMPAT_FILE),
  });
}

function updateTrayTooltip() {
  if (!tray || tray.isDestroyed()) return;
  const totalUnread = (unreadCounts.messenger || 0) + (unreadCounts.discord || 0);
  const label = totalUnread > 0 ? `PinePlay PC (${totalUnread} tin mới)` : "PinePlay PC";
  tray.setToolTip(label);
}

function quitCleanly(exitCode = null) {
  if (isQuitting) return;
  isQuitting = true;
  appendStartupLog(STARTUP_LOG_FILE, "INFO", "Shutting down cleanly", { exitCode });

  if (localRouter && typeof localRouter.unloadLocalBrains === "function") {
    localRouter.unloadLocalBrains(1200).catch(() => null);
  }
  if (activeAiAbort) {
    try { activeAiAbort.abort(); } catch { /* ignore */ }
    activeAiAbort = null;
  }

  if (pollTimer) {
    clearInterval(pollTimer);
    pollTimer = null;
  }
  if (sweepTimer) {
    clearInterval(sweepTimer);
    sweepTimer = null;
  }
  if (remoteCmdTimer) {
    clearInterval(remoteCmdTimer);
    remoteCmdTimer = null;
  }
  if (remoteScreenHost) {
    remoteScreenHost.stop().catch(() => null);
  }
  if (appUpdater) {
    appUpdater.stopPeriodicChecks();
  }
  try {
    globalShortcut.unregisterAll();
  } catch {
    // ignore
  }
  if (studioEngine) {
    studioEngine.stopWatchingRecordings();
  }
  if (pipController && pipController.isOpen()) {
    try {
      pipController.close();
    } catch {
      // ignore
    }
  }
  if (snipController && snipController.isOpen()) {
    try {
      snipController.cancel();
    } catch {
      // ignore
    }
  }
  for (const [, entry] of platformViews.entries()) {
    try {
      if (mainWindow && !mainWindow.isDestroyed()) {
        mainWindow.contentView.removeChildView(entry.view);
      }
      if (!entry.view.webContents.isDestroyed()) {
        entry.view.webContents.close();
      }
    } catch {
      // ignore
    }
  }
  platformViews.clear();

  if (tray && !tray.isDestroyed()) {
    try {
      tray.destroy();
    } catch {
      // ignore
    }
    tray = null;
  }
  if (mainWindow && !mainWindow.isDestroyed()) {
    try {
      mainWindow.destroy();
    } catch {
      // ignore
    }
    mainWindow = null;
  }

  if (typeof exitCode === "number") {
    app.exit(exitCode);
  } else {
    app.quit();
  }
}

function createSystemTray() {
  if (isSmokeTest) return;
  const trayIconPath = path.join(ASSETS_DIR, "tray-icon.png");
  const icon = fs.existsSync(trayIconPath) ? nativeImage.createFromPath(trayIconPath) : getPlatformIcon();
  tray = new Tray(icon);
  updateTrayTooltip();

  const rebuildMenu = () => {
    const settings = accountStore.getPublicSettings();
    const menu = Menu.buildFromTemplate([
      {
        label: "Mở lại PinePlay PC",
        click: () => {
          if (mainWindow && !mainWindow.isDestroyed()) {
            mainWindow.show();
            mainWindow.focus();
            layoutViews();
          }
        },
      },
      {
        label: "Phát / Tạm dừng",
        click: () => controlActiveMedia("toggle"),
      },
      {
        label: "Bài tiếp theo",
        click: () => controlActiveMedia("next"),
      },
      {
        label: settings.lightMode ? "✓ Chế độ nhẹ (đang bật)" : "Chế độ nhẹ",
        click: () => toggleLightMode(),
      },
      { type: "separator" },
      {
        label: "Thoát hẳn",
        click: () => quitCleanly(),
      },
    ]);
    tray.setContextMenu(menu);
  };

  rebuildMenu();
  tray.on("click", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
      layoutViews();
    }
  });
  tray.on("right-click", rebuildMenu);
}

async function controlActiveMedia(action, value = 0) {
  const ytEntry = platformViews.get("youtube");
  if (ytEntry && !ytEntry.view.webContents.isDestroyed()) {
    const script = `(() => {
      const v = document.querySelector("video.html5-main-video, video");
      if (!v) return false;
      const act = ${JSON.stringify(action)};
      const val = ${JSON.stringify(Number(value || 0))};
      if (act === "play") v.play().catch(() => {});
      else if (act === "pause") v.pause();
      else if (act === "toggle") { if (v.paused) v.play().catch(() => {}); else v.pause(); }
      else if (act === "seekRel") v.currentTime = Math.max(0, (v.currentTime || 0) + val);
      else if (act === "next") {
        const nextBtn = document.querySelector(".ytp-next-button");
        if (nextBtn) nextBtn.click();
      } else if (act === "prev") history.back();
      else if (act === "mute") v.muted = !v.muted;
      else if (act === "setVolume") { v.muted = false; v.volume = Math.max(0, Math.min(1, val / 100)); }
      return true;
    })();`;
    await ytEntry.view.webContents.executeJavaScript(script, true).catch(() => false);
  } else {
    emitToShell("media:now-playing", { command: action, value });
  }
}

async function pollYouTubePlaybackState() {
  if (isSmokeTest) return;
  const ytEntry = platformViews.get("youtube");
  if (!ytEntry || !ytEntry.view || ytEntry.view.webContents.isDestroyed()) return;
  if (sleepingViewUrls.has("youtube")) return;
  try {
    const info = await ytEntry.view.webContents.executeJavaScript(
      `(() => {
        const v = document.querySelector("video.html5-main-video, video");
        if (!v || (!v.src && !v.currentSrc)) return null;
        const h1 = document.querySelector("h1.ytd-watch-metadata, yt-formatted-string.ytd-watch-metadata");
        const ch = document.querySelector("#channel-name a, ytd-channel-name a");
        return {
          platform: "youtube",
          title: (h1 ? h1.textContent : document.title || "").replace(" - YouTube", "").trim(),
          author: ch ? ch.textContent.trim() : "",
          isPlaying: !v.paused && !v.ended,
          currentTime: Number.isFinite(v.currentTime) ? v.currentTime : 0,
          duration: Number.isFinite(v.duration) ? v.duration : 0,
          mediaUrl: location.href
        };
      })();`,
      true
    );
    if (info && info.title) {
      lastMediaMeta = info;
      const hadActive = uiOverlayState.hasActiveMedia;
      uiOverlayState.hasActiveMedia = true;
      if (!hadActive) layoutViews();
      emitToShell("media:now-playing", info);
      if (pipController && pipController.isOpen()) {
        pipController.updateNowPlaying(info);
      }
    }
  } catch {
    // ignore transient evaluation errors while navigating
  }
}

function runMemoryOptimizationSweep(forceLight = false) {
  const settings = accountStore.getPublicSettings();
  if (!forceLight && !settings.autoSleepTabs && !settings.lightMode) return;
  const idleLimitMs = forceLight || settings.lightMode ? 120 * 1000 : 10 * 60 * 1000;
  const now = Date.now();

  for (const [platformId, entry] of platformViews.entries()) {
    if (platformId === currentRoute) continue;
    if (platformId === "discord") continue;
    if (entry.view.webContents.isDestroyed()) continue;
    if (entry.view.webContents.isCurrentlyAudible()) continue;
    if (platformId === "youtube" && lastMediaMeta.isPlaying) continue;
    if (pipController && pipController.attachedView === entry.view) continue;

    const lastUsed = viewLastUsedAt.get(platformId) || now;
    if (forceLight || now - lastUsed >= idleLimitMs) {
      const url = entry.view.webContents.getURL();
      if (url && url !== "about:blank") {
        sleepingViewUrls.set(platformId, url);
        entry.view.webContents.loadURL("about:blank").catch(() => null);
      }
    }
  }
}

function toggleLightMode() {
  const settings = accountStore.getPublicSettings();
  const next = !settings.lightMode;
  const updated = accountStore.updateSettings({
    lightMode: next,
    wakeWordEnabled: next ? false : settings.wakeWordEnabled,
  });
  if (appUpdater) {
    appUpdater.applySettings(updated);
  }
  if (next) {
    runMemoryOptimizationSweep(true);
  }
  emitStateUpdate();
  return next;
}

async function triggerSummarizeActive({ targetPlatform = currentRoute, mode = "fast", onDelta = null } = {}) {
  const target = PLATFORMS[targetPlatform] ? targetPlatform : currentRoute;
  const entry = platformViews.get(target);
  if (!entry) {
    return {
      ok: false,
      text: "Hãy mở một trang YouTube, TikTok, Facebook hoặc Discord trước khi bóc tách nội dung.",
    };
  }
  emitToShell("ai:progress", { busy: true });
  try {
    const extracted = await contentScanner.extractFromView(entry.view, target);
    const cached = contentScanner.getCachedResult(extracted.cacheKey);
    if (cached && cached.text) {
      return {
        ok: true,
        cached: true,
        kind: extracted.kind,
        meta: { platform: target, title: extracted.title, url: extracted.url },
        text: cached.text,
      };
    }

    if (!geminiClient.hasAnyAiCredential()) {
      return {
        ok: false,
        needsSetup: true,
        kind: extracted.kind,
        meta: { platform: target, title: extracted.title, url: extracted.url },
        rawExcerpt: extracted.text,
        text: "Chưa gắn khóa AI hoặc đăng nhập Google đồng bộ. Bấm 'Mở Gemini Web' bên dưới để chuyển nội dung sang phân tích ngay.",
      };
    }

    const prompt = `${buildExtractionPrompt(extracted.kind, extracted)}\n\nNội dung trích xuất:\n${extracted.text}\n\nBình luận nổi bật:\n${(extracted.comments || []).join("\n- ")}`;
    const aiRes = await geminiClient.generate({
      mode,
      prompt,
      images: extracted.images,
      onDelta: (delta, full) => {
        if (onDelta) onDelta(delta, full);
        emitToShell("ai:stream-delta", { text: full });
      },
    });
    if (aiRes.ok && aiRes.text) {
      contentScanner.saveCachedResult(extracted.cacheKey, aiRes.text);
    }
    return {
      ...aiRes,
      kind: extracted.kind,
      meta: { platform: target, title: extracted.title, url: extracted.url },
    };
  } finally {
    emitToShell("ai:progress", { busy: false });
  }
}

async function readUnreadMessagesSummary(platformId) {
  const entry = platformViews.get(platformId);
  const badgeCount = unreadCounts[platformId] || 0;
  if (!entry || entry.view.webContents.isDestroyed()) {
    return badgeCount > 0
      ? `Đã mở ${platformId}. Hiện có ${badgeCount} thông báo chưa đọc.`
      : `Đã mở ${platformId}.`;
  }
  try {
    const extracted = await contentScanner.extractFromView(entry.view, platformId);
    const chats = extracted.unreadChats || [];
    if (chats.length > 0) {
      return `Đã mở ${platformId === "messenger" ? "Messenger" : "Discord"} (${badgeCount} tin chưa đọc). Hội thoại gần nhất:\n- ${chats
        .slice(0, 4)
        .join("\n- ")}`;
    }
  } catch {
    // Fallback cleanly to badge count from page title
  }
  return badgeCount > 0
    ? `Đã mở hộp thư ${platformId}. Hiện có khoảng ${badgeCount} tin nhắn mới.`
    : `Đã mở hộp thư ${platformId}. Bạn có thể xem trực tiếp danh sách tin nhắn ở khung bên trái.`;
}

async function handleSnipScan() {
  try {
    const capture = await snipController.captureRegion();
    if (!capture) return;
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
    }
    emitToShell("ai:progress", { busy: true });
    if (!geminiClient.hasAnyAiCredential()) {
      emitToShell("ai:result", {
        ok: false,
        needsSetup: true,
        openDrawer: true,
        text: "Đã chụp vùng màn hình. Hãy gắn khóa Google AI Studio cá nhân hoặc đăng nhập Google để AI đọc nội dung ảnh, hoặc dùng Gemini Web.",
      });
      return;
    }
    const aiRes = await geminiClient.generate({
      mode: accountStore.getPublicSettings().aiMode || "fast",
      images: [{ mimeType: capture.mimeType, data: capture.data }],
      prompt:
        "Hãy đọc toàn bộ chữ và phân tích hình ảnh được chụp lại này bằng tiếng Việt ngắn gọn, rõ ràng. Nếu là truyện/nhân vật hoặc video hay tin tức, hãy bóc tách các ý chính và gợi ý sáng tạo.",
      onDelta: (_d, full) => emitToShell("ai:stream-delta", { text: full }),
    });
    emitToShell("ai:result", { ...aiRes, openDrawer: true });
  } catch (err) {
    emitToShell("ai:result", { ok: false, openDrawer: true, text: err.message });
  } finally {
    emitToShell("ai:progress", { busy: false });
  }
}

function togglePipWindow(offlineMedia = null) {
  if (!pipController) return false;
  if (pipController.isOpen()) {
    pipController.close();
    return false;
  }
  const ytEntry = platformViews.get("youtube");
  if (!offlineMedia && ytEntry && !ytEntry.view.webContents.isDestroyed()) {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.contentView.removeChildView(ytEntry.view);
    }
    pipController.open({
      attachView: ytEntry.view,
      title: lastMediaMeta.title || "YouTube",
    });
  } else {
    pipController.open({
      attachView: null,
      title: (offlineMedia && offlineMedia.title) || "PinePlay",
      mediaSrc: offlineMedia && offlineMedia.filePath ? offlineMedia.filePath : "",
    });
  }
  layoutViews();
  emitStateUpdate();
  return true;
}

function registerShortcuts() {
  if (isSmokeTest) return;
  globalShortcut.unregisterAll();
  const safeReg = (accel, fn) => {
    try {
      globalShortcut.register(accel, fn);
    } catch {
      // ignore if another app holds the key
    }
  };
  safeReg("MediaPlayPause", () => controlActiveMedia("toggle"));
  safeReg("MediaNextTrack", () => controlActiveMedia("next"));
  safeReg("MediaPreviousTrack", () => controlActiveMedia("prev"));
  safeReg("CommandOrControl+Space", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
    }
    emitToShell("shortcut:voice", {});
  });
  safeReg("CommandOrControl+Shift+Q", () => {
    handleSnipScan().catch(() => null);
  });
  safeReg("CommandOrControl+Shift+N", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
    }
    emitToShell("shortcut:quick-capture", {});
  });
  safeReg("CommandOrControl+Shift+Z", () => {
    emitToShell("shortcut:focus-mode", {});
  });
}

function registerIpcHandlers() {
  ipcMain.handle("window:action", (_ev, action) => {
    if (!mainWindow || mainWindow.isDestroyed()) return;
    if (action === "minimize") mainWindow.minimize();
    else if (action === "maximize") {
      if (mainWindow.isMaximized()) mainWindow.unmaximize();
      else mainWindow.maximize();
    } else if (action === "close") {
      if (tray && !tray.isDestroyed()) {
        mainWindow.hide();
      } else {
        quitCleanly();
      }
    }
  });

  ipcMain.handle("ui:set-overlay", (_ev, patch) => {
    uiOverlayState = { ...uiOverlayState, ...(patch || {}) };
    layoutViews();
    return true;
  });

  ipcMain.handle("platform:switch", async (_ev, { platformId, url }) => {
    await switchRoute(platformId, url);
    return true;
  });

  ipcMain.handle("app:open-external", (_ev, url) => {
    if (/^https?:\/\//i.test(String(url || ""))) {
      return shell.openExternal(url);
    }
    return false;
  });

  ipcMain.handle("app:relaunch", () => {
    app.relaunch();
    quitCleanly();
  });

  ipcMain.handle("app:get-log-path", () => STARTUP_LOG_FILE);
  ipcMain.handle("app:get-version", () => app.getVersion());
  ipcMain.handle("app:get-update-state", () => (appUpdater ? appUpdater.getState() : null));
  ipcMain.handle("app:check-updates", () => (appUpdater ? appUpdater.checkForUpdates(true) : { ok: false }));
  ipcMain.handle("app:download-update", () => (appUpdater ? appUpdater.downloadUpdate({ manual: true }) : { ok: false }));
  ipcMain.handle("app:install-update", () => (appUpdater ? appUpdater.installDownloadedUpdate() : { ok: false }));
  ipcMain.handle("app:open-manual-download", (_ev, preferPortable) =>
    appUpdater ? appUpdater.openManualDownload(Boolean(preferPortable)) : { ok: false }
  );
  ipcMain.handle("app:dismiss-update-banner", () => (appUpdater ? appUpdater.dismissBanner() : null));

  ipcMain.handle("media:control", async (_ev, { action, payload }) => {
    await controlActiveMedia(action, payload);
    return true;
  });

  ipcMain.handle("pip:toggle", (_ev, offlineMedia) => togglePipWindow(offlineMedia));
  ipcMain.handle("pip:control", async (_ev, { action, value }) => {
    if (action === "restore") {
      if (pipController && pipController.isOpen()) pipController.close();
      if (mainWindow && !mainWindow.isDestroyed()) {
        mainWindow.show();
        mainWindow.focus();
      }
      return true;
    }
    if (action === "opacity") {
      return pipController ? pipController.setOpacity(value) : 1;
    }
    await controlActiveMedia(action, value);
    return true;
  });

  ipcMain.handle("snip:complete", (_ev, rect) => snipController.completeSelection(rect));
  ipcMain.handle("snip:cancel", () => snipController.cancel());

  ipcMain.handle("app:bootstrap", () => ({
    route: currentRoute,
    appVersion: app.getVersion(),
    accounts: accountStore.listAccounts(),
    activeAccount: accountStore.getActiveAccount(),
    settings: accountStore.getPublicSettings(),
    unreadCounts: { ...unreadCounts },
    pipOpen: pipController ? pipController.isOpen() : false,
    hasAiCredential: geminiClient.hasAnyAiCredential(),
    gpuCompat: readGpuCompatState(GPU_COMPAT_FILE),
    updateState: appUpdater ? appUpdater.getState() : null,
    downloads: downloader.listDownloadedMedia(),
    studioClips: studioEngine.listClips(),
  }));

  ipcMain.handle("auth:add-google", async () => {
    const acc = await authSync.startGoogleSignIn(mainWindow);
    await switchRoute(currentRoute);
    return acc;
  });

  ipcMain.handle("auth:switch", async (_ev, target) => {
    const acc = accountStore.switchAccount(target);
    if (acc && (currentRoute === "youtube" || currentRoute === "gemini")) {
      await switchRoute(currentRoute);
    } else {
      emitStateUpdate();
    }
    return acc;
  });

  ipcMain.handle("auth:sync-now", async () => {
    const res = await authSync.syncNow();
    emitStateUpdate();
    return res;
  });

  ipcMain.handle("auth:logout", async () => {
    const next = await authSync.logoutActiveAccount();
    emitStateUpdate();
    return next;
  });

  ipcMain.handle("auth:delete-account", async () => {
    const next = await authSync.deleteActiveAccount();
    emitStateUpdate();
    return next;
  });

  ipcMain.handle("settings:get-gpu-compat", () => readGpuCompatState(GPU_COMPAT_FILE));

  ipcMain.handle("settings:set-gpu-compat", (_ev, enabled) => {
    const saved = writeGpuCompatState(GPU_COMPAT_FILE, {
      disableHardwareAcceleration: Boolean(enabled),
      reason: enabled ? "user-enabled" : "",
    });
    emitStateUpdate();
    return saved;
  });

  ipcMain.handle("settings:update", (_ev, patch) => {
    const updated = accountStore.updateSettings(patch);
    if (patch && typeof patch.autoStartWindows === "boolean" && process.platform === "win32") {
      try {
        app.setLoginItemSettings({ openAtLogin: patch.autoStartWindows });
      } catch {
        // ignore in unpackaged dev
      }
    }
    for (const [platformId, entry] of platformViews.entries()) {
      applyCosmeticAndAdblockToView(entry.view, platformId);
    }
    if (patch && patch.mediaBaseDir) {
      studioEngine.startWatchingRecordings();
    }
    if (patch && patch.ollamaUrl && modelManager) {
      modelManager.ollamaUrl = patch.ollamaUrl;
    }
    if (patch && patch.ollamaUrl && localRouter) {
      localRouter.ollamaUrl = patch.ollamaUrl;
      localRouter.tagsCache = { fetchedAt: 0, reachable: false, models: [] };
    }
    if (appUpdater && patch && (typeof patch.autoUpdateEnabled === "boolean" || typeof patch.lightMode === "boolean")) {
      appUpdater.applySettings(updated);
    }
    emitStateUpdate();
    return updated;
  });

  ipcMain.handle("settings:add-workspace", async () => {
    const res = await dialog.showOpenDialog(mainWindow, { properties: ["openDirectory"] });
    if (res.canceled || !res.filePaths[0]) {
      return accountStore.getPublicSettings();
    }
    const dir = path.resolve(res.filePaths[0]);
    const current = Array.isArray(accountStore.getPublicSettings().allowedWorkspaces)
      ? accountStore.getPublicSettings().allowedWorkspaces
      : [];
    if (!current.includes(dir)) {
      const updated = accountStore.updateSettings({ allowedWorkspaces: [...current, dir] });
      emitStateUpdate();
      return updated;
    }
    return accountStore.getPublicSettings();
  });

  ipcMain.handle("settings:remove-workspace", (_ev, dirPath) => {
    const target = String(dirPath || "");
    const current = Array.isArray(accountStore.getPublicSettings().allowedWorkspaces)
      ? accountStore.getPublicSettings().allowedWorkspaces
      : [];
    const updated = accountStore.updateSettings({
      allowedWorkspaces: current.filter((p) => p !== target),
    });
    emitStateUpdate();
    return updated;
  });

  ipcMain.handle("settings:set-gemini-key", (_ev, rawKey) => {
    accountStore.setPersonalGeminiKey(rawKey);
    emitStateUpdate();
    return { ok: true, hasKey: accountStore.hasPersonalGeminiKey() };
  });

  ipcMain.handle("settings:set-google-secret", (_ev, rawSecret) => {
    accountStore.setGoogleClientSecret(rawSecret);
    emitStateUpdate();
    return { ok: true, hasSecret: Boolean(accountStore.getEffectiveGoogleClientSecret()) };
  });

  ipcMain.handle("dialog:pick-dir", async () => {
    const res = await dialog.showOpenDialog(mainWindow, { properties: ["openDirectory"] });
    return res.canceled ? "" : res.filePaths[0] || "";
  });

  ipcMain.handle("dialog:pick-file", async (_ev, filters) => {
    const res = await dialog.showOpenDialog(mainWindow, {
      properties: ["openFile"],
      filters: Array.isArray(filters) ? filters : undefined,
    });
    return res.canceled ? "" : res.filePaths[0] || "";
  });

  ipcMain.handle("app:open-folder", (_ev, folderKey) => {
    const dirs = ensureMediaFolders(accountStore.getPublicSettings().mediaBaseDir);
    const target = dirs[folderKey] || dirs.base;
    return shell.openPath(target);
  });

  ipcMain.handle("app:storage-stats", () => studioEngine.getStorageStats());

  ipcMain.handle("app:clear-cache", async () => {
    const targets = new Set([SOCIAL_PARTITION, "persist:google_default"]);
    for (const acc of accountStore.listAccounts()) {
      targets.add(acc.partition);
    }
    await Promise.all(
      Array.from(targets).map((part) => session.fromPartition(part).clearCache().catch(() => null))
    );
    return { ok: true };
  });

  ipcMain.handle("sync:put-item", (_ev, { collection, itemId, payload, deleted }) => {
    const saved = accountStore.putLocalSyncItem(collection, itemId, payload, { deleted });
    authSync.syncNow().catch(() => null);
    return saved;
  });

  ipcMain.handle("sync:get-items", (_ev, collection) => accountStore.getCollectionItems(collection));

  ipcMain.handle("download:start", (_ev, { url, quality }) => downloader.downloadFromUrl({ url, quality }));
  ipcMain.handle("download:cancel", (_ev, jobId) => downloader.cancelJob(jobId));
  ipcMain.handle("download:list", () => downloader.listDownloadedMedia());
  ipcMain.handle("download:delete", (_ev, filePath) => {
    if (filePath && fs.existsSync(filePath)) fs.unlinkSync(filePath);
    return true;
  });

  ipcMain.handle("studio:list-clips", () => studioEngine.listClips());
  ipcMain.handle("studio:probe", (_ev, filePath) => studioEngine.probeVideo(filePath));
  ipcMain.handle("studio:export", (_ev, options) => studioEngine.exportClip(options));
  ipcMain.handle("studio:cancel", () => studioEngine.cancelExport());
  ipcMain.handle("studio:extract-audio", (_ev, options) => studioEngine.extractAudio(options));
  ipcMain.handle("studio:thumbnail", (_ev, options) => studioEngine.captureThumbnail(options));
  ipcMain.handle("studio:subtitles", (_ev, options) => {
    const s = accountStore.getPublicSettings();
    return studioEngine.runWhisperSubtitles({
      ...options,
      whisperBinaryPath: s.whisperBinaryPath,
      whisperModelPath: s.whisperModelPath,
    });
  });

  ipcMain.handle("ai:command", async (_ev, payload) => {
    if (activeAiAbort) {
      try { activeAiAbort.abort(); } catch { /* ignore */ }
    }
    const abortCtrl = new AbortController();
    activeAiAbort = abortCtrl;
    const chatBrainMode =
      payload?.chatBrainMode || accountStore.getPublicSettings().chatBrainMode || "auto";
    emitToShell("ai:progress", { busy: true, chatBrainMode });
    try {
      return await toolsRouter.handleInput({
        text: payload?.text || "",
        audio: payload?.audio || null,
        activePlatform: currentRoute,
        triggerSource: payload?.triggerSource || "keyboard",
        mode: payload?.mode || accountStore.getPublicSettings().aiMode || "fast",
        chatBrainMode,
        signal: abortCtrl.signal,
        onDelta: (_d, full) => emitToShell("ai:stream-delta", { text: full }),
      });
    } catch {
      return {
        ok: false,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: chatBrainMode === "cloud" ? "Trực tuyến" : "Trên máy",
        needsSetup: true,
        text: "Không thể xử lý yêu cầu lúc này. Bạn hãy thử lại, bấm Chuyển Gemini Web hoặc kiểm tra mô hình trên máy.",
      };
    } finally {
      if (activeAiAbort === abortCtrl) activeAiAbort = null;
      emitToShell("ai:progress", { busy: false });
    }
  });

  ipcMain.handle("ai:brain-status", async () => {
    const settings = accountStore.getPublicSettings();
    const brain = localRouter ? await localRouter.getBrainStatus({ force: true }) : {
      ollamaAvailable: false,
      hasProBrain: false,
      proBrainModel: "",
      hasFastRouter: false,
      fastRouterModel: "",
      proDisplayName: "Nâng cao trên máy",
      fastDisplayName: "Nhanh trên máy",
      activeLabel: "Trực tuyến",
    };
    return { ...brain, chatBrainMode: settings.chatBrainMode || "auto" };
  });

  ipcMain.handle("ai:cancel-request", () => {
    if (activeAiAbort) {
      try { activeAiAbort.abort(); } catch { /* ignore */ }
      activeAiAbort = null;
      emitToShell("ai:progress", { busy: false });
      return { ok: true, cancelled: true };
    }
    return { ok: true, cancelled: false };
  });

  ipcMain.handle("ai:free-memory", async () => {
    if (localRouter && typeof localRouter.unloadLocalBrains === "function") {
      await localRouter.unloadLocalBrains(2000).catch(() => null);
    }
    runMemoryOptimizationSweep(true);
    return { ok: true, message: "Đã giải phóng bộ nhớ mô hình trên máy." };
  });

  ipcMain.handle("ai:router-feedback", (_ev, payload) => {
    if (!toolsRouter || !toolsRouter.localRouter) return { ok: false, error: "localRouter unavailable" };
    try {
      const row = toolsRouter.localRouter.logFeedback(payload?.logId, payload?.feedback, {
        correctedDecision: payload?.correctedDecision || null,
        correctedThink: payload?.correctedThink || null,
        note: payload?.note || null,
        sourceDevice: payload?.sourceDevice || "pc",
      });
      if (authSync && authSync.isCloudSyncOptIn()) {
        authSync.submitRemoteFeedback({
          logId: payload?.logId,
          feedback: payload?.feedback,
          note: payload?.note || null,
          sourceDevice: payload?.sourceDevice || "pc",
        }).catch(() => null);
      }
      return { ok: true, feedbackId: row.feedback_id };
    } catch (err) {
      return { ok: false, error: err?.message || String(err) };
    }
  });

  ipcMain.handle("ai:confirm-action", async (_ev, pendingAction) => {
    const action = String(pendingAction?.action || "").trim();
    const args = pendingAction?.args && typeof pendingAction.args === "object" ? pendingAction.args : {};
    const sourceDevice = pendingAction?.source_device === "mobile" ? "mobile" : "pc";
    if (!action) {
      return { ok: false, text: "Không có thao tác chờ xác nhận." };
    }

    // Legacy confirm actions
    if (action === "clear_cache") {
      const targets = new Set([SOCIAL_PARTITION, "persist:google_default"]);
      for (const acc of accountStore.listAccounts()) targets.add(acc.partition);
      await Promise.all(Array.from(targets).map((part) => session.fromPartition(part).clearCache().catch(() => null)));
      return { ok: true, text: "Đã dọn bộ nhớ đệm, vẫn giữ nguyên đăng nhập." };
    }
    if (action === "download_current") {
      const entry = platformViews.get(currentRoute);
      const url = entry && !entry.view.webContents.isDestroyed() ? entry.view.webContents.getURL() : "";
      if (!url) return { ok: false, text: "Chưa mở video nào để tải." };
      const dl = await downloader.downloadFromUrl({ url, quality: "1080p" });
      return { ok: true, text: `Đang tải video: ${dl.title || url}` };
    }
    if (action === "close_current_tab") {
      if (PLATFORMS[currentRoute]) {
        const entry = platformViews.get(currentRoute);
        if (entry && !entry.view.webContents.isDestroyed()) {
          entry.view.webContents.loadURL("about:blank").catch(() => null);
        }
        await switchRoute("youtube");
      }
      return { ok: true, text: "Đã đóng tab hiện tại." };
    }

    // New 9 yellow-tier PC actions
    if (YELLOW_ACTIONS.has(action) && pcExecutor) {
      const execRes = await pcExecutor.execute(action, args, { confirmed: true, sourceDevice });
      if (pendingAction?.command_id && authSync && typeof authSync.ackRemoteCommand === "function") {
        const finalStatus = execRes && execRes.blocked ? "blocked" : execRes && execRes.ok ? "done" : "error";
        await authSync
          .ackRemoteCommand({
            command_id: String(pendingAction.command_id),
            status: finalStatus,
            risk_tier: finalStatus === "blocked" ? "red" : "yellow",
            requires_confirm: false,
            resolved_action: action,
            result_text: (execRes && execRes.text) || "",
            source_device: "pc",
          })
          .catch(() => null);
      }
      return execRes;
    }
    return { ok: false, text: `Không thể xác nhận hành động không hợp lệ: ${action}` };
  });

  ipcMain.handle("remote-screen:status", () =>
    remoteScreenHost
      ? remoteScreenHost.getStatus()
      : { enabled: false, status: "off", statusText: "Đang tắt" }
  );

  ipcMain.handle("remote-screen:set-enabled", async (_ev, enabled) => {
    if (!remoteScreenHost) return { ok: false, enabled: false, status: "off", statusText: "Đang tắt" };
    if (enabled) {
      return await remoteScreenHost.start();
    }
    return await remoteScreenHost.stop();
  });

  ipcMain.handle("remote-screen:reconnect", async () => {
    if (!remoteScreenHost) return { ok: false, enabled: false, status: "off", statusText: "Đang tắt" };
    return await remoteScreenHost.reconnect();
  });

  ipcMain.handle("remote-host:signal", async (ev, payload) => {
    if (!remoteScreenHost || !remoteScreenHost.peerWindow || remoteScreenHost.peerWindow.isDestroyed()) {
      return false;
    }
    if (ev.sender !== remoteScreenHost.peerWindow.webContents) {
      return false;
    }
    return remoteScreenHost.handleHostSignal(payload);
  });

  ipcMain.handle("remote-host:state", (ev, payload) => {
    if (!remoteScreenHost || !remoteScreenHost.peerWindow || remoteScreenHost.peerWindow.isDestroyed()) {
      return false;
    }
    if (ev.sender !== remoteScreenHost.peerWindow.webContents) {
      return false;
    }
    remoteScreenHost.handleHostState(payload);
    return true;
  });

  ipcMain.handle("ai:get-hw-profile", async () => {
    const settings = accountStore.getPublicSettings();
    const hw = await probeHardware();
    const tags = modelManager ? await modelManager.probeOllamaTags(settings.ollamaUrl) : { reachable: false, models: [] };
    return selectAiProfile(hw, tags.reachable ? tags.models : null, {
      ...settings,
      ollamaReachable: tags.reachable,
    });
  });

  ipcMain.handle("ai:model-status", async () => {
    if (!modelManager) return null;
    const settings = accountStore.getPublicSettings();
    return modelManager.getStatus(settings.ollamaUrl);
  });

  ipcMain.handle("ai:download-shared-model", async () => {
    if (!modelManager) {
      return { ok: false, fallbackToWeb: true, message: "Chưa sẵn sàng bộ quản lý mô hình nhẹ." };
    }
    const settings = accountStore.getPublicSettings();
    const res = await modelManager.downloadAndInstall({
      ollamaUrl: settings.ollamaUrl,
      onProgress: (p) => emitToShell("model:progress", p),
    });
    if (localRouter) {
      localRouter.tagsCache = { fetchedAt: 0, reachable: false, models: [] };
    }
    return res;
  });

  ipcMain.handle("ai:cancel-model-download", () => {
    return modelManager ? modelManager.cancelDownload() : false;
  });

  ipcMain.handle("ai:summarize-active", (_ev, mode) => triggerSummarizeActive({ mode }));

  ipcMain.handle("ai:followup", async (_ev, { prompt, contextText, mode, chatBrainMode, history }) => {
    if (activeAiAbort) {
      try { activeAiAbort.abort(); } catch { /* ignore */ }
    }
    const abortCtrl = new AbortController();
    activeAiAbort = abortCtrl;
    const chosenBrain = chatBrainMode || accountStore.getPublicSettings().chatBrainMode || "auto";
    emitToShell("ai:progress", { busy: true, chatBrainMode: chosenBrain });
    try {
      return await toolsRouter.handleInput({
        text: String(prompt || ""),
        activePlatform: currentRoute,
        triggerSource: "keyboard",
        fromChatDrawer: true,
        contextText: String(contextText || ""),
        history: Array.isArray(history) ? history : [],
        mode: mode || accountStore.getPublicSettings().aiMode || "fast",
        chatBrainMode: chosenBrain,
        signal: abortCtrl.signal,
        onDelta: (_d, full) => emitToShell("ai:stream-delta", { text: full }),
      });
    } catch {
      return {
        ok: false,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: chosenBrain === "cloud" ? "Trực tuyến" : "Trên máy",
        needsSetup: true,
        text: "Không thể xử lý yêu cầu lúc này. Bạn hãy thử lại, bấm Chuyển Gemini Web hoặc kiểm tra mô hình trên máy.",
      };
    } finally {
      if (activeAiAbort === abortCtrl) activeAiAbort = null;
      emitToShell("ai:progress", { busy: false });
    }
  });

  ipcMain.handle("ai:snip-scan", () => handleSnipScan());

  ipcMain.handle("ai:handoff-gemini-web", (_ev, promptText) => handoffToGeminiWeb(promptText));
}

async function handoffToGeminiWeb(promptText, { autoSubmit = false } = {}) {
  await switchRoute("gemini");
  const entry = platformViews.get("gemini");
  if (entry && promptText && !entry.view.webContents.isDestroyed()) {
    setTimeout(() => {
      if (!entry.view || entry.view.webContents.isDestroyed()) return;
      entry.view.webContents
        .executeJavaScript(
          `(() => {
            const box = document.querySelector('rich-textarea [contenteditable="true"], textarea');
            if (!box) return false;
            box.focus();
            if ("value" in box) box.value = ${JSON.stringify(String(promptText))};
            else box.textContent = ${JSON.stringify(String(promptText))};
            box.dispatchEvent(new Event("input", { bubbles: true }));
            const shouldSubmit = ${autoSubmit ? "true" : "false"};
            const signInBtn = Array.from(document.querySelectorAll('a, button')).find((el) => /^\\s*(sign in|đăng nhập)\\s*$/i.test(el.textContent || ''));
            if (shouldSubmit && !signInBtn) {
              setTimeout(() => {
                const sendBtn = document.querySelector('button[aria-label*="Send"], button[aria-label*="Gửi"], button.send-button');
                if (sendBtn && !sendBtn.disabled) sendBtn.click();
              }, 220);
            }
            return true;
          })();`,
          true
        )
        .catch(() => null);
    }, 900);
  }
  return true;
}

function initServices() {
  const storageFile = path.join(USER_DATA_DIR, "pineplay-state.json");
  accountStore = new AccountStore({ storageFile, secretProvider: safeStorage });
  ensureMediaFolders(accountStore.getPublicSettings().mediaBaseDir);

  authSync = new AuthSyncService(accountStore);
  downloader = new MediaDownloader(accountStore, emitToShell);
  studioEngine = new StudioEngine(accountStore, emitToShell);
  if (!isSmokeTest) {
    studioEngine.startWatchingRecordings();
  }

  geminiClient = new GeminiClient(accountStore);
  contentScanner = new ContentScanner(accountStore, geminiClient);
  appUpdater = new AppUpdaterController({
    emitEvent: emitToShell,
    getSettings: () => accountStore.getPublicSettings(),
    isSmokeTest,
    appVersion: app.getVersion(),
    onBeforeInstall: () => {
      if (pollTimer) clearInterval(pollTimer);
      if (sweepTimer) clearInterval(sweepTimer);
      if (appUpdater) appUpdater.stopPeriodicChecks();
      try {
        globalShortcut.unregisterAll();
      } catch {
        // ignore
      }
      if (studioEngine) studioEngine.stopWatchingRecordings();
      if (tray && !tray.isDestroyed()) tray.destroy();
    },
    log: (lvl, msg, extra) => appendStartupLog(STARTUP_LOG_FILE, lvl, msg, extra),
  });
  appUpdater.applySettings(accountStore.getPublicSettings());

  pipController = new PipWindowController({
    preloadPath: path.join(PRELOAD_DIR, "pip-preload.js"),
    htmlPath: path.join(RENDERER_DIR, "pip.html"),
    onLog: (lvl, msg, extra) => appendStartupLog(STARTUP_LOG_FILE, lvl, msg, extra),
    onClosed: (returnedView) => {
      if (returnedView && mainWindow && !mainWindow.isDestroyed()) {
        mainWindow.contentView.addChildView(returnedView);
      }
      layoutViews();
      emitToShell("pip:closed", {});
      emitStateUpdate();
    },
  });

  snipController = new SnipOverlayController({
    preloadPath: path.join(PRELOAD_DIR, "snip-preload.js"),
    htmlPath: path.join(RENDERER_DIR, "snip.html"),
  });

  modelManager = new ModelManager({
    userDataDir: USER_DATA_DIR,
    offlineModelsDir: path.join(path.dirname(process.execPath), "models"),
    ollamaUrl: accountStore.getPublicSettings().ollamaUrl,
  });
  pcExecutor = new PcExecutor({
    getSettings: () => accountStore.getPublicSettings(),
    clipboard,
  });
  localRouter = new LocalRouter({
    userDataDir: USER_DATA_DIR,
    ollamaUrl: accountStore.getPublicSettings().ollamaUrl,
    getSettings: () => accountStore.getPublicSettings(),
    probeHardwareFn: () => probeHardware(),
  });
  remoteScreenHost = new RemoteScreenHost({
    authSync,
    preloadPath: path.join(PRELOAD_DIR, "remote-screen-preload.js"),
    htmlPath: path.join(__dirname, "remote-screen-host.html"),
    getDesktopSources: () =>
      desktopCapturer.getSources({
        types: ["screen"],
        thumbnailSize: { width: 160, height: 90 },
      }),
    getPrimaryDisplayId: () => {
      const primary = screen.getPrimaryDisplay();
      return primary ? primary.id : "";
    },
    onStatusChange: (status) => {
      emitToShell("remote-screen:status-changed", status);
    },
  });

  toolsRouter = new ToolsRouter({
    accountStore,
    geminiClient,
    scanner: contentScanner,
    localRouter,
    actions: {
      switchToPlatform: (p, url) => switchRoute(p, url),
      openToolView: (tool) => switchRoute(tool),
      executePcAction: (action, args, opts) => pcExecutor.execute(action, args, opts),
      readUnreadMessagesSummary: (p) => readUnreadMessagesSummary(p),
      summarizeCurrentView: (opts) => triggerSummarizeActive(opts),
      getCurrentPlatformUrl: async () => {
        const entry = platformViews.get(currentRoute);
        return entry && !entry.view.webContents.isDestroyed() ? entry.view.webContents.getURL() : "";
      },
      startDownloadUrl: (url) => downloader.downloadFromUrl({ url, quality: "1080p" }),
      saveQuickIdea: async (note) => {
        const item = accountStore.putLocalSyncItem("ideas", `idea_${Date.now()}`, {
          note,
          url: lastMediaMeta.mediaUrl || "",
          timestamp: Math.round(lastMediaMeta.currentTime || 0),
          tag: currentRoute,
        });
        authSync.syncNow().catch(() => null);
        return item.payload;
      },
      switchAccount: async (target) => {
        const acc = accountStore.switchAccount(target);
        if (acc) await switchRoute(currentRoute);
        return acc;
      },
      togglePiP: async () => togglePipWindow(),
      toggleLightMode: async () => toggleLightMode(),
      freeAiMemory: async () => {
        if (localRouter && typeof localRouter.unloadLocalBrains === "function") {
          await localRouter.unloadLocalBrains(2000).catch(() => null);
        }
        runMemoryOptimizationSweep(true);
      },
      controlMedia: (act, val) => controlActiveMedia(act, val),
      handoffToGeminiWeb: (promptText, opts) => handoffToGeminiWeb(promptText, opts),
      cancelStudioJob: () => (studioEngine ? studioEngine.cancelExport() : null),
      listWorkspaceFiles: () => ({
        downloads: downloader ? downloader.listDownloadedMedia() : [],
        clips: studioEngine ? studioEngine.listClips() : [],
      }),
    },
  });
}

async function runSmokeVerification() {
  try {
    await new Promise((r) => setTimeout(r, 450));
    if (!mainWindow || mainWindow.isDestroyed()) {
      throw new Error("mainWindow destroyed before smoke checks");
    }
    const contentSize = mainWindow.getContentSize();
    const visible = mainWindow.isVisible();
    const domCheck = await mainWindow.webContents.executeJavaScript(
      `(() => {
        const ids = ["sidebar", "commandInput", "micBtn", "accountSwitchBtn", "winMinBtn", "winMaxBtn", "winCloseBtn"];
        const rects = {};
        for (const id of ids) {
          const el = document.getElementById(id);
          if (!el) {
            rects[id] = { exists: false, width: 0, height: 0 };
          } else {
            const r = el.getBoundingClientRect();
            rects[id] = { exists: true, width: Math.round(r.width), height: Math.round(r.height), top: Math.round(r.top), left: Math.round(r.left) };
          }
        }
        return {
          readyState: document.readyState,
          hasPreloadApi: typeof window.pineplay === "object" && window.pineplay !== null,
          drawerOpenOnBoot: Boolean(document.getElementById("aiDrawer")?.classList.contains("open")),
          rects
        };
      })();`,
      true
    );

    const ytEntry = platformViews.get("youtube");
    const ytBounds = ytEntry ? ytEntry.view.getBounds() : null;
    const ytVisible = Boolean(ytEntry && ytEntry.visible);

    const allDomValid = Object.values(domCheck.rects).every((r) => r.exists && r.width > 0 && r.height > 0);
    const report = {
      ok:
        visible &&
        contentSize[0] >= 780 &&
        contentSize[1] >= 540 &&
        domCheck.readyState === "complete" &&
        domCheck.hasPreloadApi &&
        domCheck.drawerOpenOnBoot === false &&
        allDomValid &&
        Boolean(ytBounds && ytBounds.x >= 52 && ytBounds.y >= 48 && ytBounds.width >= 200 && ytBounds.height >= 200) &&
        ytVisible &&
        shellDiagnostics.didFailLoadErrors.length === 0 &&
        shellDiagnostics.renderProcessGone.length === 0 &&
        shellDiagnostics.consoleErrors.length === 0 &&
        fs.existsSync(STARTUP_LOG_FILE),
      visible,
      contentSize,
      domCheck,
      ytBounds,
      ytVisible,
      shellDiagnostics,
      startupLogExists: fs.existsSync(STARTUP_LOG_FILE),
    };

    if (smokeReportPath) {
      fs.mkdirSync(path.dirname(smokeReportPath), { recursive: true });
      fs.writeFileSync(smokeReportPath, JSON.stringify(report, null, 2), "utf8");
    }
    appendStartupLog(STARTUP_LOG_FILE, report.ok ? "INFO" : "ERROR", "Smoke test finished", report);
    quitCleanly(report.ok ? 0 : 1);
  } catch (err) {
    const failReport = { ok: false, error: err.message, shellDiagnostics };
    if (smokeReportPath) {
      fs.mkdirSync(path.dirname(smokeReportPath), { recursive: true });
      fs.writeFileSync(smokeReportPath, JSON.stringify(failReport, null, 2), "utf8");
    }
    appendStartupLog(STARTUP_LOG_FILE, "ERROR", "Smoke test exception", err.message);
    quitCleanly(1);
  }
}

function createMainWindow() {
  const indexHtmlPath = path.join(RENDERER_DIR, "index.html");
  const preloadPath = path.join(PRELOAD_DIR, "main-preload.js");

  appendStartupLog(STARTUP_LOG_FILE, "INFO", "Creating main BrowserWindow", {
    appRoot: APP_ROOT,
    isPackaged: app.isPackaged,
    indexExists: fs.existsSync(indexHtmlPath),
    preloadExists: fs.existsSync(preloadPath),
  });

  if (!fs.existsSync(indexHtmlPath) || !fs.existsSync(preloadPath)) {
    showStartupErrorBox(
      "PinePlay PC — Thiếu tệp giao diện",
      `Không tìm thấy tệp khởi động ứng dụng:\n${indexHtmlPath}\n${preloadPath}`
    );
    if (isSmokeTest) {
      quitCleanly(1);
      return;
    }
  }

  mainWindow = new BrowserWindow({
    width: 1360,
    height: 860,
    minWidth: 800,
    minHeight: 560,
    frame: false,
    backgroundColor: "#000000",
    icon: getPlatformIcon(),
    show: false,
    webPreferences: {
      preload: preloadPath,
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
    },
  });

  const showMainAndBoot = () => {
    if (!mainWindow || mainWindow.isDestroyed()) return;
    if (!hasShownMain) {
      hasShownMain = true;
      mainWindow.show();
      if (!isSmokeTest) mainWindow.focus();
      switchRoute("youtube");
      layoutViews();
      appendStartupLog(STARTUP_LOG_FILE, "INFO", "Main window shown and initial route mounted", {
        contentSize: mainWindow.getContentSize(),
      });
    }
  };

  mainWindow.once("ready-to-show", () => {
    appendStartupLog(STARTUP_LOG_FILE, "INFO", "ready-to-show fired");
    showMainAndBoot();
  });

  // Fallback ensures window never stays hidden forever even if Chromium skips ready-to-show
  const showFallbackTimer = setTimeout(() => {
    if (!hasShownMain) {
      appendStartupLog(STARTUP_LOG_FILE, "WARN", "ready-to-show fallback triggered at 1500ms");
      showMainAndBoot();
    }
  }, 1500);

  mainWindow.webContents.on("did-finish-load", () => {
    clearTimeout(showFallbackTimer);
    appendStartupLog(STARTUP_LOG_FILE, "INFO", "Shell index.html did-finish-load");
    showMainAndBoot();
    if (isSmokeTest) {
      runSmokeVerification();
    }
  });

  mainWindow.webContents.on("did-fail-load", (_ev, errorCode, errorDescription, validatedURL, isMainFrame) => {
    if (errorCode === -3) return;
    const detail = { errorCode, errorDescription, validatedURL, isMainFrame };
    shellDiagnostics.didFailLoadErrors.push(detail);
    appendStartupLog(STARTUP_LOG_FILE, "ERROR", "Shell did-fail-load", detail);
    if (isMainFrame) {
      clearTimeout(showFallbackTimer);
      showMainAndBoot();
      showStartupErrorBox(
        "PinePlay PC — Lỗi tải giao diện",
        `Mã lỗi ${errorCode}: ${errorDescription || "Không thể nạp màn hình chính."}`
      );
    }
  });

  mainWindow.webContents.on("render-process-gone", (_ev, details) => {
    shellDiagnostics.renderProcessGone.push(details);
    showStartupErrorBox(
      "PinePlay PC — Tiến trình giao diện bị dừng",
      `Lý do: ${(details && details.reason) || "unknown"}. Hãy thử bật Chế độ đồ họa tương thích trong Cài đặt.`
    );
  });

  mainWindow.webContents.on("console-message", (_ev, level, message, line, sourceId) => {
    if (level >= 2) {
      const entry = { level, message, line, sourceId };
      appendStartupLog(STARTUP_LOG_FILE, level >= 3 ? "RENDERER_ERR" : "RENDERER_WARN", message, entry);
      if (level >= 3) {
        shellDiagnostics.consoleErrors.push(entry);
      }
    }
  });

  mainWindow.webContents.on("before-input-event", (event, input) => {
    if (input.type !== "keyDown") return;
    const key = String(input.key || "").toLowerCase();
    if ((input.control && input.shift && key === "i") || input.key === "F12") {
      event.preventDefault();
      if (mainWindow && !mainWindow.isDestroyed()) {
        if (mainWindow.webContents.isDevToolsOpened()) {
          mainWindow.webContents.closeDevTools();
        } else {
          mainWindow.webContents.openDevTools({ mode: "detach" });
        }
      }
    }
  });

  mainWindow.on("resize", () => layoutViews());
  mainWindow.on("show", () => layoutViews());
  mainWindow.on("maximize", () => layoutViews());
  mainWindow.on("unmaximize", () => layoutViews());
  mainWindow.on("restore", () => layoutViews());

  // OS WM_CLOSE / Alt+F4 / NSIS upgrade closes the app cleanly instead of hanging.
  // Clicking the custom titlebar '×' hides to System Tray via window:action('close').
  mainWindow.on("close", () => {
    clearTimeout(showFallbackTimer);
    quitCleanly();
  });

  mainWindow.loadFile(indexHtmlPath).catch((err) => {
    clearTimeout(showFallbackTimer);
    showStartupErrorBox("PinePlay PC — Không thể mở giao diện", err.message || String(err));
    if (isSmokeTest) quitCleanly(1);
  });
}

process.on("uncaughtException", (err) => {
  appendStartupLog(STARTUP_LOG_FILE, "FATAL", "uncaughtException", err && (err.stack || err.message));
});
process.on("unhandledRejection", (reason) => {
  appendStartupLog(STARTUP_LOG_FILE, "ERROR", "unhandledRejection", String(reason));
});
process.on("SIGTERM", () => quitCleanly());
process.on("SIGINT", () => quitCleanly());

app.on("child-process-gone", (_event, details) => {
  appendStartupLog(STARTUP_LOG_FILE, "ERROR", "child-process-gone", details);
  if (details && details.type === "GPU" && details.reason !== "clean-exit") {
    const res = recordGpuCrashAndShouldRelaunch(GPU_COMPAT_FILE, Date.now(), details.reason || "gpu-gone");
    if (res.shouldRelaunch && !isSmokeTest) {
      app.relaunch({ args: [...process.argv.slice(1).filter((a) => a !== "--disable-gpu"), "--disable-gpu"] });
      quitCleanly();
    }
  }
});

app.on("session-end", () => quitCleanly());

if (!isSmokeTest && !app.requestSingleInstanceLock()) {
  appendStartupLog(STARTUP_LOG_FILE, "INFO", "Second instance detected; focusing existing window");
  app.quit();
} else {
  app.on("second-instance", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
      layoutViews();
    }
  });

  app.whenReady().then(() => {
    initServices();
    registerIpcHandlers();
    createMainWindow();
    createSystemTray();
    registerShortcuts();

    if (!isSmokeTest) {
      pollTimer = setInterval(() => pollYouTubePlaybackState(), 1400);
      sweepTimer = setInterval(() => runMemoryOptimizationSweep(false), 90 * 1000);
      remoteCmdTimer = setInterval(() => {
        if (!authSync || !authSync.hasActiveSession()) return;
        const settings = accountStore ? accountStore.getPublicSettings() : {};
        const shouldPoll = Boolean((remoteScreenHost && remoteScreenHost.enabled) || settings.mobilePairingEnabled);
        if (!shouldPoll) return;
        authSync
          .fetchPendingRemoteCommandsV2()
          .then(async (cmds) => {
            for (const cmd of cmds) {
              const key = `${cmd.command_id}:${cmd.status}`;
              if (!cmd.command_id || inFlightRemoteCommandIds.has(key)) continue;
              inFlightRemoteCommandIds.add(key);
              try {
                await processRemoteCommand({
                  command: cmd,
                  localRouter,
                  pcExecutor,
                  toolsRouter,
                  authSync,
                  onUiNotify: (payload) => emitToShell("ai:result", payload),
                });
              } finally {
                inFlightRemoteCommandIds.delete(key);
              }
            }
          })
          .catch(() => null);
      }, 2500);
      if (appUpdater) {
        appUpdater.startPeriodicChecks();
      }
    }
  });

  app.on("before-quit", () => {
    if (!isQuitting) {
      isQuitting = true;
      if (remoteCmdTimer) {
        clearInterval(remoteCmdTimer);
        remoteCmdTimer = null;
      }
      if (remoteScreenHost) {
        remoteScreenHost.stop().catch(() => null);
      }
      if (localRouter && typeof localRouter.unloadLocalBrains === "function") {
        localRouter.unloadLocalBrains(1200).catch(() => null);
      }
      if (activeAiAbort) {
        try { activeAiAbort.abort(); } catch { /* ignore */ }
        activeAiAbort = null;
      }
      if (pollTimer) clearInterval(pollTimer);
      if (sweepTimer) clearInterval(sweepTimer);
      if (appUpdater) appUpdater.stopPeriodicChecks();
      globalShortcut.unregisterAll();
      if (studioEngine) studioEngine.stopWatchingRecordings();
      if (tray && !tray.isDestroyed()) tray.destroy();
    }
  });
}
