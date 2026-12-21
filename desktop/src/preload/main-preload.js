const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("pineplay", {
  // Window & Layout
  windowAction: (action) => ipcRenderer.invoke("window:action", action),
  setUiOverlay: (state) => ipcRenderer.invoke("ui:set-overlay", state),

  // Platforms & Media
  switchPlatform: (platformId, url) => ipcRenderer.invoke("platform:switch", { platformId, url }),
  openExternal: (url) => ipcRenderer.invoke("app:open-external", url),
  mediaControl: (action, payload) => ipcRenderer.invoke("media:control", { action, payload }),
  togglePiP: (offlineMedia) => ipcRenderer.invoke("pip:toggle", offlineMedia),

  // Accounts & Cloud Sync
  getBootstrapState: () => ipcRenderer.invoke("app:bootstrap"),
  addGoogleAccount: () => ipcRenderer.invoke("auth:add-google"),
  switchGoogleAccount: (target) => ipcRenderer.invoke("auth:switch", target),
  syncNow: () => ipcRenderer.invoke("auth:sync-now"),
  logoutAccount: () => ipcRenderer.invoke("auth:logout"),
  deleteAccount: () => ipcRenderer.invoke("auth:delete-account"),

  // Settings & System
  updateSettings: (patch) => ipcRenderer.invoke("settings:update", patch),
  setGpuCompat: (enabled) => ipcRenderer.invoke("settings:set-gpu-compat", enabled),
  relaunchApp: () => ipcRenderer.invoke("app:relaunch"),
  getUpdateState: () => ipcRenderer.invoke("app:get-update-state"),
  checkForUpdates: () => ipcRenderer.invoke("app:check-updates"),
  downloadUpdate: () => ipcRenderer.invoke("app:download-update"),
  installUpdate: () => ipcRenderer.invoke("app:install-update"),
  openManualDownload: (preferPortable) => ipcRenderer.invoke("app:open-manual-download", preferPortable),
  dismissUpdateBanner: () => ipcRenderer.invoke("app:dismiss-update-banner"),
  setPersonalGeminiKey: (key) => ipcRenderer.invoke("settings:set-gemini-key", key),
  setGoogleClientSecret: (secret) => ipcRenderer.invoke("settings:set-google-secret", secret),
  pickDirectory: () => ipcRenderer.invoke("dialog:pick-dir"),
  pickFile: (filters) => ipcRenderer.invoke("dialog:pick-file", filters),
  openFolder: (folderKey) => ipcRenderer.invoke("app:open-folder", folderKey),
  getStorageStats: () => ipcRenderer.invoke("app:storage-stats"),
  clearCache: () => ipcRenderer.invoke("app:clear-cache"),

  // Creator Collections (synced per Google account)
  saveSyncItem: (collection, itemId, payload, deleted) =>
    ipcRenderer.invoke("sync:put-item", { collection, itemId, payload, deleted }),
  getSyncItems: (collection) => ipcRenderer.invoke("sync:get-items", collection),

  // Downloader & Studio
  downloadVideo: (url, quality) => ipcRenderer.invoke("download:start", { url, quality }),
  cancelDownload: (jobId) => ipcRenderer.invoke("download:cancel", jobId),
  listDownloads: () => ipcRenderer.invoke("download:list"),
  deleteDownload: (filePath) => ipcRenderer.invoke("download:delete", filePath),
  listStudioClips: () => ipcRenderer.invoke("studio:list-clips"),
  probeVideo: (filePath) => ipcRenderer.invoke("studio:probe", filePath),
  exportStudioClip: (options) => ipcRenderer.invoke("studio:export", options),
  cancelStudioExport: () => ipcRenderer.invoke("studio:cancel"),
  extractAudio: (options) => ipcRenderer.invoke("studio:extract-audio", options),
  captureThumbnail: (options) => ipcRenderer.invoke("studio:thumbnail", options),
  runOfflineSubtitles: (options) => ipcRenderer.invoke("studio:subtitles", options),

  // Invisible AI, Voice, Local Router & Snip
  submitCommand: (payload) => ipcRenderer.invoke("ai:command", payload),
  submitRouterFeedback: (payload) => ipcRenderer.invoke("ai:router-feedback", payload),
  confirmRouterAction: (pendingAction) => ipcRenderer.invoke("ai:confirm-action", pendingAction),
  getBrainStatus: () => ipcRenderer.invoke("ai:brain-status"),
  cancelAiRequest: () => ipcRenderer.invoke("ai:cancel-request"),
  freeAiMemory: () => ipcRenderer.invoke("ai:free-memory"),
  getRemoteScreenStatus: () => ipcRenderer.invoke("remote-screen:status"),
  setRemoteScreenEnabled: (enabled) => ipcRenderer.invoke("remote-screen:set-enabled", Boolean(enabled)),
  reconnectRemoteScreen: () => ipcRenderer.invoke("remote-screen:reconnect"),
  getHardwareProfile: () => ipcRenderer.invoke("ai:get-hw-profile"),
  getModelStatus: () => ipcRenderer.invoke("ai:model-status"),
  downloadSharedModel: () => ipcRenderer.invoke("ai:download-shared-model"),
  cancelModelDownload: () => ipcRenderer.invoke("ai:cancel-model-download"),
  addAllowedWorkspace: () => ipcRenderer.invoke("settings:add-workspace"),
  removeAllowedWorkspace: (dirPath) => ipcRenderer.invoke("settings:remove-workspace", dirPath),
  summarizeActive: (mode) => ipcRenderer.invoke("ai:summarize-active", mode),
  askFollowUp: (prompt, contextText, mode, chatBrainMode, history) =>
    ipcRenderer.invoke("ai:followup", { prompt, contextText, mode, chatBrainMode, history }),
  triggerSnipScan: () => ipcRenderer.invoke("ai:snip-scan"),
  handoffToGeminiWeb: (promptText) => ipcRenderer.invoke("ai:handoff-gemini-web", promptText),

  // Event listeners
  onEvent: (channel, handler) => {
    const allowed = new Set([
      "app:state-updated",
      "platform:unread-updated",
      "media:now-playing",
      "download:progress",
      "download:done",
      "download:error",
      "studio:progress",
      "studio:recordings-updated",
      "ai:progress",
      "ai:stream-delta",
      "ai:result",
      "model:progress",
      "remote-screen:status-changed",
      "shortcut:voice",
      "shortcut:quick-capture",
      "shortcut:focus-mode",
      "pip:closed",
      "update:state",
      "update:available",
      "update:progress",
      "update:error",
      "update:up-to-date",
    ]);
    if (!allowed.has(channel)) return () => {};
    const listener = (_event, data) => handler(data);
    ipcRenderer.on(channel, listener);
    return () => ipcRenderer.removeListener(channel, listener);
  },
});
