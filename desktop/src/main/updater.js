const RELEASES_LATEST_URL =
  "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest";
const PORTABLE_DOWNLOAD_URL =
  "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest/download/PinePlay-PC-Portable.exe";

const INITIAL_CHECK_DELAY_MS = 10_000;
const PERIODIC_CHECK_INTERVAL_MS = 4 * 60 * 60 * 1000;

function resolveElectronApis() {
  try {
    return require("electron");
  } catch {
    return {};
  }
}

function resolveAutoUpdater() {
  const { autoUpdater } = require("electron-updater");
  return autoUpdater;
}

function formatFriendlyUpdateError(err) {
  const raw = String((err && (err.code || err.message || err)) || "").toLowerCase();
  if (
    raw.includes("err_internet_disconnected") ||
    raw.includes("enotfound") ||
    raw.includes("eai_again") ||
    raw.includes("etimedout") ||
    raw.includes("econnreset") ||
    raw.includes("econnrefused") ||
    raw.includes("err_network") ||
    raw.includes("err_connection") ||
    raw.includes("net::")
  ) {
    return "Không có kết nối mạng. Hãy kiểm tra đường truyền rồi thử lại.";
  }
  if (
    raw.includes("403") ||
    raw.includes("429") ||
    raw.includes("rate limit") ||
    raw.includes("too many requests")
  ) {
    return "Máy chủ tải về đang bận tạm thời. Hãy thử lại sau ít phút hoặc tải thủ công.";
  }
  if (
    raw.includes("sha512") ||
    raw.includes("checksum") ||
    raw.includes("mismatch") ||
    raw.includes("corrupt") ||
    raw.includes("size mismatch") ||
    raw.includes("ebad")
  ) {
    return "Tệp cập nhật tải về không nguyên vẹn. Hãy thử tải lại hoặc tải thủ công.";
  }
  return "Không thể kiểm tra hoặc tải bản cập nhật lúc này. Bạn có thể thử lại hoặc tải thủ công.";
}

class AppUpdaterController {
  constructor(options = {}) {
    const electronApis =
      typeof options.isPackaged === "boolean" && options.shell && options.appVersion
        ? {}
        : resolveElectronApis();

    const electronApp = electronApis.app || null;
    this.shell = options.shell || electronApis.shell || null;
    this.emitEvent = options.emitEvent || (() => {});
    this.onBeforeInstall = options.onBeforeInstall || (() => {});
    this.log = options.log || (() => {});
    this.getSettings = options.getSettings || (() => ({}));
    this.env = options.env || process.env;
    this.isSmokeTest = Boolean(options.isSmokeTest);

    this.isPackaged =
      typeof options.isPackaged === "boolean"
        ? options.isPackaged
        : Boolean(electronApp && electronApp.isPackaged);
    this.appVersion =
      options.appVersion ||
      (electronApp && typeof electronApp.getVersion === "function" ? electronApp.getVersion() : "1.0.4");

    this.setTimeoutFn = options.setTimeoutFn || setTimeout;
    this.clearTimeoutFn = options.clearTimeoutFn || clearTimeout;
    this.setIntervalFn = options.setIntervalFn || setInterval;
    this.clearIntervalFn = options.clearIntervalFn || clearInterval;

    this.isPortable = Boolean(this.env.PORTABLE_EXECUTABLE_FILE || this.env.PORTABLE_EXECUTABLE_DIR);
    this.injectedAutoUpdater = options.autoUpdater || null;
    this.autoUpdater = null;
    this.initialized = false;
    this.checking = false;
    this.downloading = false;
    this.initialTimer = null;
    this.periodicTimer = null;

    const initialSettings = this.getSettings() || {};
    this.state = {
      status: "idle",
      currentVersion: this.appVersion,
      availableVersion: "",
      percent: 0,
      message: "",
      isPortable: this.isPortable,
      autoUpdateEnabled: Boolean(initialSettings.autoUpdateEnabled),
      lightMode: Boolean(initialSettings.lightMode),
      showBanner: false,
      manualCheck: false,
      dismissedVersion: "",
      manualDownloadUrl: this.isPortable ? PORTABLE_DOWNLOAD_URL : RELEASES_LATEST_URL,
    };

    if (this.injectedAutoUpdater) {
      this._bindAutoUpdater(this.injectedAutoUpdater);
    }
  }

  isAutoCheckDisabled() {
    if (!this.isPackaged || this.isSmokeTest) {
      return true;
    }
    if (String(this.env.PINEPLAY_DISABLE_AUTO_UPDATE || "") === "1") {
      return true;
    }
    if (String(this.env.CI || "").toLowerCase() === "true") {
      return true;
    }
    return false;
  }

  _computeShowBanner() {
    if (this.state.lightMode) {
      return false;
    }
    const { status, availableVersion, dismissedVersion, autoUpdateEnabled, manualCheck } = this.state;
    if (
      dismissedVersion &&
      dismissedVersion === (availableVersion || "__dismissed__") &&
      status !== "downloading"
    ) {
      return false;
    }
    if (status === "available") {
      return !autoUpdateEnabled || this.isPortable;
    }
    if (status === "downloading") {
      return manualCheck || !autoUpdateEnabled;
    }
    if (status === "downloaded") {
      return true;
    }
    if (status === "error") {
      return manualCheck;
    }
    return false;
  }

  _emitState() {
    this.state.showBanner = this._computeShowBanner();
    this.emitEvent("update:state", this.getState());
  }

  getState() {
    return { ...this.state };
  }

  _applyAutoUpdaterFlags() {
    if (!this.autoUpdater) return;
    const shouldAutoDownload = Boolean(this.state.autoUpdateEnabled && !this.isPortable);
    this.autoUpdater.autoDownload = shouldAutoDownload;
    this.autoUpdater.autoInstallOnAppQuit = shouldAutoDownload;
    this.autoUpdater.allowPrerelease = false;
    this.autoUpdater.allowDowngrade = false;
  }

  applySettings(settings = {}) {
    const prevAuto = this.state.autoUpdateEnabled;
    if (typeof settings.autoUpdateEnabled === "boolean") {
      this.state.autoUpdateEnabled = settings.autoUpdateEnabled;
    }
    if (typeof settings.lightMode === "boolean") {
      this.state.lightMode = settings.lightMode;
    }
    this._applyAutoUpdaterFlags();
    this._emitState();

    // If user switches auto-update ON while a Setup update is already known and waiting, start background download quietly.
    if (
      !prevAuto &&
      this.state.autoUpdateEnabled &&
      !this.isPortable &&
      this.state.status === "available" &&
      this.autoUpdater &&
      !this.downloading
    ) {
      this.downloadUpdate({ manual: false }).catch(() => null);
    }
    return this.getState();
  }

  _bindAutoUpdater(updaterInstance) {
    if (this.initialized || !updaterInstance) return;
    this.initialized = true;
    this.autoUpdater = updaterInstance;
    this._applyAutoUpdaterFlags();

    this.autoUpdater.on("checking-for-update", () => {
      this.checking = true;
      this.state.status = "checking";
      this.state.message = "Đang kiểm tra...";
      this._emitState();
    });

    this.autoUpdater.on("update-available", (info) => {
      this.checking = false;
      const version = String((info && info.version) || "").trim();
      this.state.availableVersion = version;
      this.state.status = "available";
      this.state.percent = 0;
      this.state.message = version ? `Đã có bản ${version}` : "Đã có bản cập nhật mới";
      this.log("INFO", "Update available", {
        version,
        isPortable: this.isPortable,
        autoUpdateEnabled: this.state.autoUpdateEnabled,
      });
      this._emitState();
      if (this.state.showBanner) {
        this.emitEvent("update:available", {
          version,
          isPortable: this.isPortable,
        });
      }
    });

    this.autoUpdater.on("update-not-available", () => {
      this.checking = false;
      this.state.status = "up-to-date";
      this.state.availableVersion = "";
      this.state.percent = 0;
      this.state.message = "Bạn đang dùng bản mới nhất";
      this._emitState();
      if (this.state.manualCheck) {
        this.emitEvent("update:up-to-date", { version: this.appVersion });
      }
    });

    this.autoUpdater.on("download-progress", (progressObj) => {
      this.downloading = true;
      const pct = Math.max(0, Math.min(100, Math.round(Number((progressObj && progressObj.percent) || 0))));
      this.state.status = "downloading";
      this.state.percent = pct;
      this.state.message = `Đang tải ${pct}%`;
      this._emitState();
      this.emitEvent("update:progress", { percent: pct });
    });

    this.autoUpdater.on("update-downloaded", (info) => {
      this.checking = false;
      this.downloading = false;
      const version = String((info && info.version) || this.state.availableVersion || "").trim();
      if (version) {
        this.state.availableVersion = version;
      }
      this.state.status = "downloaded";
      this.state.percent = 100;
      this.state.message = "Sẵn sàng cài khi khởi động lại";
      this.log("INFO", "Update downloaded and ready to install", {
        version: this.state.availableVersion,
        autoInstallOnAppQuit: Boolean(this.autoUpdater && this.autoUpdater.autoInstallOnAppQuit),
      });
      this._emitState();
    });

    this.autoUpdater.on("error", (err) => {
      this.checking = false;
      this.downloading = false;
      const rawMessage = err && err.message ? err.message : String(err || "unknown");
      this.log("WARN", "Auto updater error", rawMessage);
      const friendly = formatFriendlyUpdateError(err);
      this.state.status = "error";
      this.state.message = friendly;
      this._emitState();
      this.emitEvent("update:error", { message: friendly });
    });
  }

  init() {
    if (this.initialized) return;
    if (this.injectedAutoUpdater) {
      this._bindAutoUpdater(this.injectedAutoUpdater);
      return;
    }
    if (!this.isPackaged || this.isSmokeTest) {
      return;
    }
    try {
      const updater = resolveAutoUpdater();
      this._bindAutoUpdater(updater);
    } catch (err) {
      this.log("WARN", "Updater module unavailable", err && err.message ? err.message : String(err));
    }
  }

  startPeriodicChecks() {
    if (this.isAutoCheckDisabled()) {
      return false;
    }
    this.stopPeriodicChecks();
    this.init();
    this.initialTimer = this.setTimeoutFn(() => {
      this.checkForUpdates(false).catch(() => null);
    }, INITIAL_CHECK_DELAY_MS);
    this.periodicTimer = this.setIntervalFn(() => {
      this.checkForUpdates(false).catch(() => null);
    }, PERIODIC_CHECK_INTERVAL_MS);
    return true;
  }

  stopPeriodicChecks() {
    if (this.initialTimer) {
      this.clearTimeoutFn(this.initialTimer);
      this.initialTimer = null;
    }
    if (this.periodicTimer) {
      this.clearIntervalFn(this.periodicTimer);
      this.periodicTimer = null;
    }
  }

  async checkForUpdates(manual = false) {
    if (!manual && this.isAutoCheckDisabled()) {
      return { ok: false, skipped: true };
    }
    const latestSettings = this.getSettings() || {};
    if (typeof latestSettings.autoUpdateEnabled === "boolean") {
      this.state.autoUpdateEnabled = latestSettings.autoUpdateEnabled;
    }
    if (typeof latestSettings.lightMode === "boolean") {
      this.state.lightMode = latestSettings.lightMode;
    }

    this.state.manualCheck = Boolean(manual);
    if (manual) {
      this.state.dismissedVersion = "";
    }

    this.init();
    this._applyAutoUpdaterFlags();

    if (!this.autoUpdater) {
      if (!this.isPackaged) {
        this.state.status = "up-to-date";
        this.state.message = "Bạn đang dùng bản mới nhất";
        this._emitState();
        if (manual) {
          this.emitEvent("update:up-to-date", { version: this.appVersion });
        }
        return { ok: true, devMode: true };
      }
      const friendly = formatFriendlyUpdateError(new Error("updater unavailable"));
      this.state.status = "error";
      this.state.message = friendly;
      this._emitState();
      return { ok: false, message: friendly };
    }

    if (this.checking || this.downloading) {
      return { ok: true, busy: true };
    }

    this.checking = true;
    this.state.status = "checking";
    this.state.message = "Đang kiểm tra...";
    this._emitState();

    try {
      await this.autoUpdater.checkForUpdates();
      return { ok: true };
    } catch (err) {
      this.checking = false;
      const friendly = formatFriendlyUpdateError(err);
      this.log("WARN", "checkForUpdates failed", err && err.message ? err.message : String(err));
      this.state.status = "error";
      this.state.message = friendly;
      this._emitState();
      return { ok: false, message: friendly };
    }
  }

  async downloadUpdate({ manual = true } = {}) {
    if (this.isPortable) {
      return this.openManualDownload(true);
    }
    if (this.state.status === "downloaded") {
      return { ok: true, alreadyDownloaded: true };
    }
    if (this.downloading) {
      return { ok: true, alreadyDownloading: true };
    }
    this.init();
    if (!this.autoUpdater) {
      return this.openManualDownload(false);
    }
    this.state.manualCheck = Boolean(manual);
    if (manual) {
      this.state.dismissedVersion = "";
    }
    this.downloading = true;
    this.state.status = "downloading";
    this.state.percent = 0;
    this.state.message = "Đang tải 0%";
    this._emitState();

    try {
      await this.autoUpdater.downloadUpdate();
      return { ok: true };
    } catch (err) {
      this.downloading = false;
      const friendly = formatFriendlyUpdateError(err);
      this.log("WARN", "downloadUpdate failed", err && err.message ? err.message : String(err));
      this.state.status = "error";
      this.state.message = friendly;
      this._emitState();
      return { ok: false, message: friendly };
    }
  }

  installDownloadedUpdate() {
    if (this.isPortable) {
      return this.openManualDownload(true);
    }
    if (!this.autoUpdater || this.state.status !== "downloaded") {
      return { ok: false };
    }
    this.stopPeriodicChecks();
    this.log("INFO", "Triggering quitAndInstall", { version: this.state.availableVersion });
    try {
      this.onBeforeInstall();
    } catch {
      // ignore cleanup hook failure
    }
    this.autoUpdater.quitAndInstall(true, true);
    return { ok: true };
  }

  openManualDownload(preferPortable = this.isPortable) {
    const url = preferPortable ? PORTABLE_DOWNLOAD_URL : RELEASES_LATEST_URL;
    if (this.shell && typeof this.shell.openExternal === "function") {
      this.shell.openExternal(url);
    }
    return { ok: true, portable: Boolean(preferPortable), url };
  }

  dismissBanner() {
    this.state.dismissedVersion = this.state.availableVersion || "__dismissed__";
    this._emitState();
    return this.getState();
  }
}

module.exports = {
  AppUpdaterController,
  formatFriendlyUpdateError,
  RELEASES_LATEST_URL,
  PORTABLE_DOWNLOAD_URL,
  INITIAL_CHECK_DELAY_MS,
  PERIODIC_CHECK_INTERVAL_MS,
};
