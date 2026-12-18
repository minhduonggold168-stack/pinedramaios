const path = require("node:path");
const { BrowserWindow, WebContentsView, screen } = require("electron");

const CONTROL_BAR_HEIGHT = 44;
const SNAP_THRESHOLD_PX = 36;
const CORNER_MARGIN_PX = 16;

class PipWindowController {
  constructor(options = {}) {
    this.preloadPath = options.preloadPath;
    this.htmlPath = options.htmlPath;
    this.onControl = options.onControl || (() => {});
    this.onClosed = options.onClosed || (() => {});
    this.onLog = options.onLog || (() => {});
    this.pipWin = null;
    this.controlsView = null;
    this.attachedView = null;
    this.moveTimer = null;
    this.opacity = 1;
    this.isSnapping = false;
  }

  isOpen() {
    return Boolean(this.pipWin && !this.pipWin.isDestroyed());
  }

  open({ attachView = null, title = "PinePlay PiP", mediaSrc = "" } = {}) {
    if (this.isOpen()) {
      this.close({ reopenAttachment: false });
    }

    const workArea = screen.getPrimaryDisplay().workArea;
    const width = 420;
    const height = attachView ? 280 : 120;
    const x = workArea.x + workArea.width - width - CORNER_MARGIN_PX;
    const y = workArea.y + workArea.height - height - CORNER_MARGIN_PX;

    this.pipWin = new BrowserWindow({
      width,
      height,
      minWidth: 300,
      minHeight: 110,
      maxWidth: 820,
      maxHeight: 540,
      x,
      y,
      frame: false,
      alwaysOnTop: true,
      resizable: true,
      skipTaskbar: false,
      backgroundColor: "#000000",
    });

    this.pipWin.setOpacity(this.opacity);

    this.controlsView = new WebContentsView({
      webPreferences: {
        preload: this.preloadPath,
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: false,
      },
    });
    this.pipWin.contentView.addChildView(this.controlsView);
    this.controlsView.webContents.on("did-fail-load", (_ev, code, desc) => {
      if (code !== -3) this.onLog("ERROR", "PiP controls did-fail-load", { code, desc });
    });
    this.controlsView.webContents.loadFile(this.htmlPath, {
      query: {
        title: String(title || "PinePlay"),
        hasVideoView: attachView ? "1" : "0",
        mediaSrc: mediaSrc ? String(mediaSrc) : "",
        opacity: String(this.opacity),
      },
    });

    if (attachView) {
      this.attachedView = attachView;
      this.pipWin.contentView.addChildView(attachView);
    }

    this.layoutViews();
    this.pipWin.on("show", () => this.layoutViews());

    this.pipWin.on("resize", () => this.layoutViews());
    this.pipWin.on("moved", () => {
      if (this.isSnapping) return;
      if (this.moveTimer) clearTimeout(this.moveTimer);
      this.moveTimer = setTimeout(() => this.snapToEdgeOrCorner(), 140);
    });
    this.pipWin.on("closed", () => {
      const viewToReturn = this.attachedView;
      this.attachedView = null;
      this.controlsView = null;
      this.pipWin = null;
      this.onClosed(viewToReturn);
    });
  }

  layoutViews() {
    if (!this.isOpen()) return;
    const [width, height] = this.pipWin.getContentSize();
    if (this.attachedView) {
      const videoHeight = Math.max(80, height - CONTROL_BAR_HEIGHT);
      this.attachedView.setBounds({ x: 0, y: 0, width, height: videoHeight });
      this.controlsView.setBounds({
        x: 0,
        y: videoHeight,
        width,
        height: Math.max(CONTROL_BAR_HEIGHT, height - videoHeight),
      });
    } else if (this.controlsView) {
      this.controlsView.setBounds({ x: 0, y: 0, width, height });
    }
  }

  snapToEdgeOrCorner() {
    if (!this.isOpen()) return;
    const bounds = this.pipWin.getBounds();
    const display = screen.getDisplayMatching(bounds);
    const wa = display.workArea;

    let nextX = bounds.x;
    let nextY = bounds.y;

    if (Math.abs(bounds.x - wa.x) <= SNAP_THRESHOLD_PX) {
      nextX = wa.x + CORNER_MARGIN_PX;
    } else if (Math.abs(bounds.x + bounds.width - (wa.x + wa.width)) <= SNAP_THRESHOLD_PX) {
      nextX = wa.x + wa.width - bounds.width - CORNER_MARGIN_PX;
    }

    if (Math.abs(bounds.y - wa.y) <= SNAP_THRESHOLD_PX) {
      nextY = wa.y + CORNER_MARGIN_PX;
    } else if (Math.abs(bounds.y + bounds.height - (wa.y + wa.height)) <= SNAP_THRESHOLD_PX) {
      nextY = wa.y + wa.height - bounds.height - CORNER_MARGIN_PX;
    }

    if (nextX !== bounds.x || nextY !== bounds.y) {
      this.isSnapping = true;
      this.pipWin.setBounds({ ...bounds, x: nextX, y: nextY });
      setTimeout(() => {
        this.isSnapping = false;
      }, 60);
    }
  }

  setOpacity(value) {
    this.opacity = Math.max(0.35, Math.min(1, Number(value || 1)));
    if (this.isOpen()) {
      this.pipWin.setOpacity(this.opacity);
    }
    return this.opacity;
  }

  updateNowPlaying(meta = {}) {
    if (this.controlsView && !this.controlsView.webContents.isDestroyed()) {
      this.controlsView.webContents.send("pip:meta", meta);
    }
  }

  close({ detachOnly = false } = {}) {
    if (!this.isOpen()) {
      return null;
    }
    const view = this.attachedView;
    if (view && this.pipWin.contentView) {
      try {
        this.pipWin.contentView.removeChildView(view);
      } catch {
        // ignore
      }
      this.attachedView = null;
    }
    if (!detachOnly) {
      const win = this.pipWin;
      this.pipWin = null;
      win.destroy();
      this.onClosed(view);
    }
    return view;
  }
}

module.exports = {
  PipWindowController,
};
