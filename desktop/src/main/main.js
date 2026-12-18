const fs = require("node:fs");
const path = require("node:path");
const {
  app,
  BaseWindow,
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
const { GeminiClient, buildExtractionPrompt } = require("../ai/gemini-client");
const { ContentScanner } = require("../ai/content-scanner");
const { ToolsRouter } = require("../ai/tools-router");

const ASSETS_DIR = path.resolve(__dirname, "../../assets");
const RENDERER_DIR = path.resolve(__dirname, "../renderer");
const PRELOAD_DIR = path.resolve(__dirname, "../preload");

let mainWindow = null;
let shellView = null;
let tray = null;
let isQuitting = false;

let accountStore = null;
let authSync = null;
let downloader = null;
let studioEngine = null;
let pipController = null;
let snipController = null;
let geminiClient = null;
let contentScanner = null;
let toolsRouter = null;

const platformViews = new Map();
const sleepingViewUrls = new Map();
const viewLastUsedAt = new Map();
const configuredSessions = new WeakSet();
const unreadCounts = { facebook: 0, messenger: 0, discord: 0 };

let currentRoute = "youtube";
let uiOverlayState = {
  sidebarExpanded: false,
  drawerOpen: false,
  spotlightOpen: false,
  accountMenuOpen: false,
  modalOpen: false,
  focusMode: false,
  hasActiveMedia: false,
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
  if (shellView && shellView.webContents && !shellView.webContents.isDestroyed()) {
    shellView.webContents.send(channel, data);
  }
}

function getPlatformIcon() {
  const pngPath = path.join(ASSETS_DIR, "icon.png");
  if (fs.existsSync(pngPath)) {
    return nativeImage.createFromPath(pngPath);
  }
  return nativeImage.createEmpty();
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
  view.webContents.loadURL(def.url).catch(() => null);

  platformViews.set(platformId, { view, partition: expectedPartition });
  viewLastUsedAt.set(platformId, Date.now());
  return view;
}

function layoutViews() {
  if (!mainWindow || mainWindow.isDestroyed() || !shellView) return;
  const [width, height] = mainWindow.getContentSize();
  shellView.setBounds({ x: 0, y: 0, width, height });

  const leftWidth = uiOverlayState.sidebarExpanded ? 196 : 52;
  const topHeight = 48;
  const rightWidth = uiOverlayState.drawerOpen ? 320 : 0;
  const bottomHeight = uiOverlayState.hasActiveMedia
    ? uiOverlayState.focusMode
      ? 36
      : 58
    : 0;

  const isPlatformRoute = Boolean(PLATFORMS[currentRoute]);
  const hasTransientPopup = Boolean(
    uiOverlayState.spotlightOpen || uiOverlayState.accountMenuOpen || uiOverlayState.modalOpen
  );

  for (const [platformId, entry] of platformViews.entries()) {
    const view = entry.view;
    if (pipController && pipController.attachedView === view) {
      continue;
    }
    if (isPlatformRoute && platformId === currentRoute && !hasTransientPopup) {
      view.setVisible(true);
      view.setBounds({
        x: leftWidth,
        y: topHeight,
        width: Math.max(200, width - leftWidth - rightWidth),
        height: Math.max(160, height - topHeight - bottomHeight),
      });
    } else {
      view.setVisible(false);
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
  emitToShell("app:state-updated", {
    route: currentRoute,
    accounts: accountStore.listAccounts(),
    activeAccount: accountStore.getActiveAccount(),
    settings: accountStore.getPublicSettings(),
    unreadCounts: { ...unreadCounts },
    pipOpen: pipController ? pipController.isOpen() : false,
    hasAiCredential: geminiClient ? geminiClient.hasAnyAiCredential() : false,
  });
}

function updateTrayTooltip() {
  if (!tray) return;
  const totalUnread = (unreadCounts.messenger || 0) + (unreadCounts.discord || 0);
  const label = totalUnread > 0 ? `PinePlay PC (${totalUnread} tin mới)` : "PinePlay PC";
  tray.setToolTip(label);
}

function createSystemTray() {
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
        click: () => {
          isQuitting = true;
          app.quit();
        },
      },
    ]);
    tray.setContextMenu(menu);
  };

  rebuildMenu();
  tray.on("click", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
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
      return true;
    })();`;
    await ytEntry.view.webContents.executeJavaScript(script, true).catch(() => false);
  } else {
    emitToShell("media:now-playing", { command: action, value });
  }
}

async function pollYouTubePlaybackState() {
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
    // NEVER sleep Discord (voice/call safety) or active playing media tabs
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
  accountStore.updateSettings({
    lightMode: next,
    wakeWordEnabled: next ? false : settings.wakeWordEnabled,
  });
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
      mainWindow.hide();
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
    accounts: accountStore.listAccounts(),
    activeAccount: accountStore.getActiveAccount(),
    settings: accountStore.getPublicSettings(),
    unreadCounts: { ...unreadCounts },
    pipOpen: pipController ? pipController.isOpen() : false,
    hasAiCredential: geminiClient.hasAnyAiCredential(),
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
    emitStateUpdate();
    return updated;
  });

  ipcMain.handle("settings:set-gemini-key", (_ev, rawKey) => {
    accountStore.setPersonalGeminiKey(rawKey);
    emitStateUpdate();
    return { ok: true, hasKey: accountStore.hasPersonalGeminiKey() };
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
    emitToShell("ai:progress", { busy: true });
    try {
      return await toolsRouter.handleInput({
        text: payload.text || "",
        audio: payload.audio || null,
        activePlatform: currentRoute,
        triggerSource: payload.triggerSource || "keyboard",
        mode: payload.mode || accountStore.getPublicSettings().aiMode || "fast",
        onDelta: (_d, full) => emitToShell("ai:stream-delta", { text: full }),
      });
    } finally {
      emitToShell("ai:progress", { busy: false });
    }
  });

  ipcMain.handle("ai:summarize-active", (_ev, mode) => triggerSummarizeActive({ mode }));

  ipcMain.handle("ai:followup", async (_ev, { prompt, contextText, mode }) => {
    emitToShell("ai:progress", { busy: true });
    try {
      return await geminiClient.generate({
        mode: mode || accountStore.getPublicSettings().aiMode || "fast",
        prompt: `Ngữ cảnh trước đó:\n${String(contextText || "").slice(0, 4000)}\n\nCâu hỏi tiếp theo:\n${prompt}`,
        onDelta: (_d, full) => emitToShell("ai:stream-delta", { text: full }),
      });
    } finally {
      emitToShell("ai:progress", { busy: false });
    }
  });

  ipcMain.handle("ai:snip-scan", () => handleSnipScan());

  ipcMain.handle("ai:handoff-gemini-web", async (_ev, promptText) => {
    await switchRoute("gemini");
    const entry = platformViews.get("gemini");
    if (entry && promptText) {
      setTimeout(() => {
        entry.view.webContents
          .executeJavaScript(
            `(() => {
              const box = document.querySelector('rich-textarea [contenteditable="true"], textarea');
              if (box) {
                box.focus();
                if ("value" in box) box.value = ${JSON.stringify(String(promptText))};
                else box.textContent = ${JSON.stringify(String(promptText))};
                box.dispatchEvent(new Event("input", { bubbles: true }));
              }
            })();`,
            true
          )
          .catch(() => null);
      }, 900);
    }
    return true;
  });
}

function initServices() {
  const storageFile = path.join(app.getPath("userData"), "pineplay-state.json");
  accountStore = new AccountStore({ storageFile, secretProvider: safeStorage });
  ensureMediaFolders(accountStore.getPublicSettings().mediaBaseDir);

  authSync = new AuthSyncService(accountStore);
  downloader = new MediaDownloader(accountStore, emitToShell);
  studioEngine = new StudioEngine(accountStore, emitToShell);
  studioEngine.startWatchingRecordings();

  geminiClient = new GeminiClient(accountStore);
  contentScanner = new ContentScanner(accountStore, geminiClient);

  pipController = new PipWindowController({
    preloadPath: path.join(PRELOAD_DIR, "pip-preload.js"),
    htmlPath: path.join(RENDERER_DIR, "pip.html"),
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

  toolsRouter = new ToolsRouter({
    accountStore,
    geminiClient,
    scanner: contentScanner,
    actions: {
      switchToPlatform: (p) => switchRoute(p),
      openToolView: (tool) => switchRoute(tool),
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
      controlMedia: (act) => controlActiveMedia(act),
    },
  });
}

function createMainWindow() {
  mainWindow = new BaseWindow({
    width: 1360,
    height: 860,
    minWidth: 980,
    minHeight: 640,
    frame: false,
    backgroundColor: "#000000",
    icon: getPlatformIcon(),
    show: false,
  });

  shellView = new WebContentsView({
    webPreferences: {
      preload: path.join(PRELOAD_DIR, "main-preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
    },
  });
  shellView.setBackgroundColor("#000000");
  mainWindow.contentView.addChildView(shellView);
  shellView.webContents.loadFile(path.join(RENDERER_DIR, "index.html"));

  mainWindow.on("resize", () => layoutViews());
  mainWindow.on("close", (event) => {
    if (!isQuitting) {
      event.preventDefault();
      mainWindow.hide();
    }
  });

  mainWindow.once("ready-to-show", () => {
    mainWindow.show();
    switchRoute("youtube");
  });
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", () => {
    if (mainWindow && !mainWindow.isDestroyed()) {
      mainWindow.show();
      mainWindow.focus();
    }
  });

  app.whenReady().then(() => {
    initServices();
    registerIpcHandlers();
    createMainWindow();
    createSystemTray();
    registerShortcuts();

    setInterval(() => pollYouTubePlaybackState(), 1400);
    setInterval(() => runMemoryOptimizationSweep(false), 90 * 1000);
  });

  app.on("before-quit", () => {
    isQuitting = true;
    globalShortcut.unregisterAll();
    if (studioEngine) studioEngine.stopWatchingRecordings();
  });
}
