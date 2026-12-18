const { BrowserWindow, desktopCapturer, screen } = require("electron");

class SnipOverlayController {
  constructor(options = {}) {
    this.preloadPath = options.preloadPath;
    this.htmlPath = options.htmlPath;
    this.overlayWin = null;
    this.capturedImage = null;
    this.pendingResolve = null;
  }

  isOpen() {
    return Boolean(this.overlayWin && !this.overlayWin.isDestroyed());
  }

  async captureRegion() {
    if (this.isOpen()) {
      return null;
    }
    const cursor = screen.getCursorScreenPoint();
    const display = screen.getDisplayNearestPoint(cursor) || screen.getPrimaryDisplay();
    const scale = display.scaleFactor || 1;
    const widthPx = Math.max(1, Math.round(display.bounds.width * scale));
    const heightPx = Math.max(1, Math.round(display.bounds.height * scale));

    const sources = await desktopCapturer.getSources({
      types: ["screen"],
      thumbnailSize: { width: widthPx, height: heightPx },
    });
    const matched =
      sources.find((s) => String(s.display_id) === String(display.id)) || sources[0];
    if (!matched || matched.thumbnail.isEmpty()) {
      throw new Error("Không thể chụp ảnh màn hình lúc này.");
    }

    this.capturedImage = matched.thumbnail;
    const screenshotDataUrl = this.capturedImage.toDataURL();

    return new Promise((resolve) => {
      this.pendingResolve = resolve;
      this.overlayWin = new BrowserWindow({
        x: display.bounds.x,
        y: display.bounds.y,
        width: display.bounds.width,
        height: display.bounds.height,
        frame: false,
        alwaysOnTop: true,
        skipTaskbar: true,
        resizable: false,
        movable: false,
        backgroundColor: "#000000",
        webPreferences: {
          preload: this.preloadPath,
          contextIsolation: true,
          nodeIntegration: false,
          sandbox: false,
        },
      });

      this.overlayWin.loadFile(this.htmlPath);
      this.overlayWin.webContents.once("did-finish-load", () => {
        if (this.overlayWin && !this.overlayWin.isDestroyed()) {
          this.overlayWin.webContents.send("snip:init", {
            screenshotDataUrl,
            displayWidth: display.bounds.width,
            displayHeight: display.bounds.height,
            scaleFactor: scale,
          });
        }
      });

      this.overlayWin.on("closed", () => {
        this.overlayWin = null;
        this.capturedImage = null;
        if (this.pendingResolve) {
          const done = this.pendingResolve;
          this.pendingResolve = null;
          done(null);
        }
      });
    });
  }

  completeSelection(rect) {
    if (!this.capturedImage || !rect || rect.width < 12 || rect.height < 12) {
      this.cancel();
      return null;
    }
    const scale = Number(rect.scaleFactor || 1);
    const cropRect = {
      x: Math.max(0, Math.round(rect.x * scale)),
      y: Math.max(0, Math.round(rect.y * scale)),
      width: Math.max(12, Math.round(rect.width * scale)),
      height: Math.max(12, Math.round(rect.height * scale)),
    };
    const imgSize = this.capturedImage.getSize();
    cropRect.width = Math.min(cropRect.width, Math.max(1, imgSize.width - cropRect.x));
    cropRect.height = Math.min(cropRect.height, Math.max(1, imgSize.height - cropRect.y));

    const cropped = this.capturedImage.crop(cropRect);
    const base64Png = cropped.toPNG().toString("base64");
    const done = this.pendingResolve;
    this.pendingResolve = null;
    this.capturedImage = null;
    if (this.overlayWin && !this.overlayWin.isDestroyed()) {
      this.overlayWin.close();
    }
    if (done) {
      done({ mimeType: "image/png", data: base64Png, width: cropRect.width, height: cropRect.height });
    }
    return base64Png;
  }

  cancel() {
    const done = this.pendingResolve;
    this.pendingResolve = null;
    this.capturedImage = null;
    if (this.overlayWin && !this.overlayWin.isDestroyed()) {
      this.overlayWin.close();
    }
    if (done) {
      done(null);
    }
  }
}

module.exports = {
  SnipOverlayController,
};
