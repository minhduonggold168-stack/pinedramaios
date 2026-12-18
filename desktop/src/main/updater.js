const { app, shell } = require("electron");

const RELEASES_LATEST_URL = "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest";

class AppUpdaterController {
  constructor({ emitEvent, onBeforeInstall, log }) {
    this.emitEvent = emitEvent || (() => {});
    this.onBeforeInstall = onBeforeInstall || (() => {});
    this.log = log || (() => {});
    this.autoUpdater = null;
    this.isPortable = Boolean(process.env.PORTABLE_EXECUTABLE_DIR);
    this.latestVersion = "";
    this.checking = false;
    this.downloading = false;
    this.initialized = false;
  }

  init() {
    if (this.initialized || !app.isPackaged) {
      return;
    }
    this.initialized = true;
    try {
      const { autoUpdater } = require("electron-updater");
      this.autoUpdater = autoUpdater;
      this.autoUpdater.autoDownload = false;
      this.autoUpdater.autoInstallOnAppQuit = false;

      this.autoUpdater.on("update-available", (info) => {
        this.checking = false;
        this.latestVersion = (info && info.version) || "";
        this.log("INFO", "Update available", { version: this.latestVersion });
        this.emitEvent("update:available", {
          version: this.latestVersion,
          isPortable: this.isPortable,
        });
      });

      this.autoUpdater.on("update-not-available", () => {
        this.checking = false;
        this.emitEvent("update:up-to-date", { version: app.getVersion() });
      });

      this.autoUpdater.on("download-progress", (progressObj) => {
        const percent = Math.round(Number((progressObj && progressObj.percent) || 0));
        this.emitEvent("update:progress", { percent });
      });

      this.autoUpdater.on("update-downloaded", () => {
        this.downloading = false;
        this.log("INFO", "Update downloaded, preparing clean restart");
        try {
          this.onBeforeInstall();
        } catch {
          // ignore cleanup hook failure
        }
        setImmediate(() => {
          this.autoUpdater.quitAndInstall(true, true);
        });
      });

      this.autoUpdater.on("error", (err) => {
        this.checking = false;
        this.downloading = false;
        this.log("WARN", "Auto updater warning", err && err.message ? err.message : String(err));
        this.emitEvent("update:error", {
          message: "Không thể kiểm tra hoặc tải bản cập nhật lúc này.",
        });
      });
    } catch (err) {
      this.log("WARN", "electron-updater unavailable", err && err.message ? err.message : String(err));
    }
  }

  async checkForUpdates(manual = false) {
    if (!app.isPackaged) {
      if (manual) {
        this.emitEvent("update:up-to-date", { version: app.getVersion() });
      }
      return { ok: true, devMode: true };
    }
    this.init();
    if (!this.autoUpdater || this.checking || this.downloading) {
      return { ok: false };
    }
    this.checking = true;
    try {
      await this.autoUpdater.checkForUpdates();
      return { ok: true };
    } catch {
      this.checking = false;
      return { ok: false };
    }
  }

  async downloadAndInstall() {
    if (this.isPortable || !app.isPackaged || !this.autoUpdater) {
      await shell.openExternal(RELEASES_LATEST_URL);
      return { ok: true, openedBrowser: true };
    }
    if (this.downloading) {
      return { ok: true, alreadyDownloading: true };
    }
    this.downloading = true;
    try {
      await this.autoUpdater.downloadUpdate();
      return { ok: true };
    } catch (err) {
      this.downloading = false;
      throw err;
    }
  }
}

module.exports = {
  AppUpdaterController,
};
