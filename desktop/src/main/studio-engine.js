const { spawn } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { ensureMediaFolders, resolveFfmpegExecutable } = require("../config/app-config");
const { sanitizeFilename } = require("./downloader");

const VIDEO_EXTS = new Set([".mp4", ".mov", ".mkv", ".webm", ".m4v"]);

function parseFfmpegTimeSeconds(text) {
  const m = String(text || "").match(/(\d+):(\d+):(\d+(?:\.\d+)?)/);
  if (!m) return 0;
  return Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3]);
}

class StudioEngine {
  constructor(accountStore, emitEvent = () => {}) {
    this.accountStore = accountStore;
    this.emitEvent = emitEvent;
    this.watcher = null;
    this.watchTimer = null;
    this.activeChild = null;
    this.cancelled = false;
  }

  getDirs() {
    const settings = this.accountStore.getPublicSettings();
    return ensureMediaFolders(settings.mediaBaseDir);
  }

  startWatchingRecordings() {
    this.stopWatchingRecordings();
    const dirs = this.getDirs();
    try {
      this.watcher = fs.watch(dirs.recordings, () => {
        if (this.watchTimer) clearTimeout(this.watchTimer);
        this.watchTimer = setTimeout(() => {
          this.emitEvent("studio:recordings-updated", this.listClips());
        }, 500);
      });
    } catch {
      // Ignore watch error if path disappears
    }
  }

  stopWatchingRecordings() {
    if (this.watchTimer) {
      clearTimeout(this.watchTimer);
      this.watchTimer = null;
    }
    if (this.watcher) {
      try {
        this.watcher.close();
      } catch {
        // ignore
      }
      this.watcher = null;
    }
  }

  listClips() {
    const dirs = this.getDirs();
    const collect = (folderPath, groupLabel) => {
      if (!fs.existsSync(folderPath)) return [];
      const out = [];
      for (const name of fs.readdirSync(folderPath)) {
        const ext = path.extname(name).toLowerCase();
        if (!VIDEO_EXTS.has(ext) || name.startsWith(".tmp_")) continue;
        const fullPath = path.join(folderPath, name);
        try {
          const st = fs.statSync(fullPath);
          if (!st.isFile()) continue;
          out.push({
            name,
            title: path.basename(name, ext),
            filePath: fullPath,
            folder: groupLabel,
            sizeBytes: st.size,
            modifiedAt: st.mtime.toISOString(),
          });
        } catch {
          // ignore
        }
      }
      return out;
    };

    return [
      ...collect(dirs.recordings, "Bản ghi màn hình"),
      ...collect(dirs.downloads, "Video đã tải"),
      ...collect(dirs.exports, "Video đã xuất"),
    ].sort((a, b) => b.modifiedAt.localeCompare(a.modifiedAt));
  }

  getStorageStats() {
    const dirs = this.getDirs();
    const dirBytes = (folder) => {
      if (!fs.existsSync(folder)) return 0;
      let total = 0;
      for (const name of fs.readdirSync(folder)) {
        try {
          const st = fs.statSync(path.join(folder, name));
          if (st.isFile()) total += st.size;
        } catch {
          // ignore
        }
      }
      return total;
    };
    const downloadsBytes = dirBytes(dirs.downloads);
    const exportsBytes = dirBytes(dirs.exports);
    const thumbnailsBytes = dirBytes(dirs.thumbnails);
    const recordingsBytes = dirBytes(dirs.recordings);
    return {
      dirs,
      downloadsBytes,
      exportsBytes,
      thumbnailsBytes,
      recordingsBytes,
      totalBytes: downloadsBytes + exportsBytes + thumbnailsBytes + recordingsBytes,
    };
  }

  async probeVideo(filePath) {
    const ffmpegExe = resolveFfmpegExecutable();
    return new Promise((resolve) => {
      const child = spawn(ffmpegExe, ["-i", filePath], { windowsHide: true });
      let stderr = "";
      child.stderr.on("data", (d) => {
        stderr += d.toString("utf8");
      });
      child.on("close", () => {
        const durMatch = stderr.match(/Duration:\s*(\d+:\d+:\d+(?:\.\d+)?)/);
        const dimMatch = stderr.match(/Stream #0:\d+[^\n]*Video:[^\n]*?,\s*(\d{2,5})x(\d{2,5})/);
        resolve({
          durationSec: durMatch ? parseFfmpegTimeSeconds(durMatch[1]) : 0,
          width: dimMatch ? Number(dimMatch[1]) : 1920,
          height: dimMatch ? Number(dimMatch[2]) : 1080,
          hasAudio: /Audio:/i.test(stderr),
        });
      });
      child.on("error", () => {
        resolve({ durationSec: 0, width: 1920, height: 1080, hasAudio: true });
      });
    });
  }

  cancelExport() {
    this.cancelled = true;
    if (this.activeChild && !this.activeChild.killed) {
      try {
        this.activeChild.kill("SIGTERM");
      } catch {
        // ignore
      }
    }
  }

  runFfmpegWithProgress(args, durationSec, onProgress) {
    const ffmpegExe = resolveFfmpegExecutable();
    this.cancelled = false;
    return new Promise((resolve, reject) => {
      const child = spawn(ffmpegExe, args, { windowsHide: true });
      this.activeChild = child;
      let tail = "";
      child.stderr.on("data", (chunk) => {
        const text = chunk.toString("utf8");
        tail = (tail + text).slice(-2500);
        const timeMatch = text.match(/time=(\d+:\d+:\d+(?:\.\d+)?)/);
        if (timeMatch && durationSec > 0 && onProgress) {
          const cur = parseFfmpegTimeSeconds(timeMatch[1]);
          onProgress(Math.min(99, Math.max(1, Math.round((cur / durationSec) * 100))));
        }
      });
      child.on("error", (err) => {
        this.activeChild = null;
        reject(new Error(`Không thể chạy bộ dựng video: ${err.message}`));
      });
      child.on("close", (code) => {
        this.activeChild = null;
        if (this.cancelled) {
          reject(new Error("Đã hủy xuất video."));
        } else if (code === 0) {
          if (onProgress) onProgress(100);
          resolve();
        } else {
          reject(new Error(`Xuất video thất bại (mã ${code}): ${tail.slice(-260)}`));
        }
      });
    });
  }

  buildExportFilterComplex(options, targetWidth, targetHeight, hasLogoInput) {
    const aspectMode = options.aspectMode || "original";
    const focusX = Math.max(0, Math.min(1, Number(options.focusX ?? 0.5)));
    const filters = [];
    let currentLabel = "0:v";

    if (aspectMode === "vertical_focus") {
      filters.push(
        `[${currentLabel}]scale=-2:1920,crop=1080:1920:(iw-1080)*${focusX.toFixed(3)}:0,setsar=1[v_framed]`
      );
      currentLabel = "v_framed";
    } else if (aspectMode === "vertical_split") {
      filters.push(
        `[${currentLabel}]split=2[vs_top][vs_bot];` +
          `[vs_top]scale=1080:960:force_original_aspect_ratio=increase,crop=1080:960[top_f];` +
          `[vs_bot]scale=-2:1440,crop=1080:960:(iw-1080)*${focusX.toFixed(3)}:(ih-960)/2[bot_f];` +
          `[top_f][bot_f]vstack=inputs=2,setsar=1[v_framed]`
      );
      currentLabel = "v_framed";
    } else {
      filters.push(`[${currentLabel}]setsar=1[v_framed]`);
      currentLabel = "v_framed";
    }

    // Apply timed blur masks (relative coordinates x,y,w,h in 0..1)
    const masks = Array.isArray(options.blurMasks) ? options.blurMasks : [];
    masks.forEach((mask, idx) => {
      const mx = Math.max(0, Math.min(0.95, Number(mask.x || 0.2)));
      const my = Math.max(0, Math.min(0.95, Number(mask.y || 0.2)));
      const mw = Math.max(0.04, Math.min(1 - mx, Number(mask.w || 0.25)));
      const mh = Math.max(0.04, Math.min(1 - my, Number(mask.h || 0.15)));
      const px = Math.round(mx * targetWidth);
      const py = Math.round(my * targetHeight);
      const pw = Math.max(16, Math.round(mw * targetWidth));
      const ph = Math.max(16, Math.round(mh * targetHeight));
      const radius = Math.max(4, Math.min(40, Math.round(Number(mask.strength || 18))));
      const t0 = Math.max(0, Number(mask.startSec || 0));
      const t1 = Math.max(t0 + 0.1, Number(mask.endSec || 99999));

      const baseLbl = `vb_${idx}`;
      const cropSrc = `vc_src_${idx}`;
      const blurredLbl = `vc_blur_${idx}`;
      const nextLbl = `v_after_mask_${idx}`;
      filters.push(`[${currentLabel}]split=2[${baseLbl}][${cropSrc}]`);
      filters.push(`[${cropSrc}]crop=${pw}:${ph}:${px}:${py},boxblur=${radius}:2[${blurredLbl}]`);
      filters.push(
        `[${baseLbl}][${blurredLbl}]overlay=${px}:${py}:enable='between(t,${t0.toFixed(2)},${t1.toFixed(2)})'[${nextLbl}]`
      );
      currentLabel = nextLbl;
    });

    if (hasLogoInput) {
      const logoOpacity = Math.max(0.15, Math.min(1, Number(options.logoOpacity ?? 0.85)));
      const pos = options.logoPosition || "top-right";
      let posExpr = "W-w-28:28";
      if (pos === "top-left") posExpr = "28:28";
      else if (pos === "bottom-left") posExpr = "28:H-h-28";
      else if (pos === "bottom-right") posExpr = "W-w-28:H-h-28";

      filters.push(
        `[1:v]scale=140:-1,format=rgba,colorchannelmixer=aa=${logoOpacity.toFixed(2)}[wm_logo]`
      );
      filters.push(`[${currentLabel}][wm_logo]overlay=${posExpr}[v_out]`);
      currentLabel = "v_out";
    }

    return { filterComplex: filters.join(";"), outputLabel: currentLabel };
  }

  async exportClip(options) {
    const inputPath = String(options.inputPath || "").trim();
    if (!inputPath || !fs.existsSync(inputPath)) {
      throw new Error("Không tìm thấy tệp video nguồn để dựng.");
    }
    const probe = await this.probeVideo(inputPath);
    const startSec = Math.max(0, Number(options.startSec || 0));
    const endSec = Number(options.endSec || 0) > startSec ? Number(options.endSec) : probe.durationSec || 0;
    const expectedDur = endSec > startSec ? endSec - startSec : probe.durationSec || 30;

    const aspectMode = options.aspectMode || "original";
    const targetWidth = aspectMode === "original" ? probe.width || 1920 : 1080;
    const targetHeight = aspectMode === "original" ? probe.height || 1080 : 1920;

    const logoPath =
      options.logoPath && fs.existsSync(String(options.logoPath).trim())
        ? String(options.logoPath).trim()
        : "";

    const { filterComplex, outputLabel } = this.buildExportFilterComplex(
      options,
      targetWidth,
      targetHeight,
      Boolean(logoPath)
    );

    const dirs = this.getDirs();
    const baseName = sanitizeFilename(options.outputName || path.basename(inputPath, path.extname(inputPath)), "clip");
    const outPath = path.join(dirs.exports, `${baseName}_${Date.now()}.mp4`);

    const args = ["-y"];
    if (startSec > 0) args.push("-ss", startSec.toFixed(2));
    if (endSec > startSec) args.push("-to", endSec.toFixed(2));
    args.push("-i", inputPath);
    if (logoPath) {
      args.push("-i", logoPath);
    }
    args.push(
      "-filter_complex",
      filterComplex,
      "-map",
      `[${outputLabel}]`,
      "-map",
      "0:a?",
      "-c:v",
      "libx264",
      "-preset",
      "veryfast",
      "-crf",
      "20",
      "-pix_fmt",
      "yuv420p",
      "-c:a",
      "aac",
      "-b:a",
      "192k",
      "-movflags",
      "+faststart",
      outPath
    );

    await this.runFfmpegWithProgress(args, expectedDur, (pct) => {
      this.emitEvent("studio:progress", { percent: pct, stage: "Đang dựng và xuất video..." });
    });
    return { ok: true, outputPath: outPath };
  }

  async extractAudio({ inputPath, format = "mp3" }) {
    if (!inputPath || !fs.existsSync(inputPath)) {
      throw new Error("Không tìm thấy video nguồn.");
    }
    const probe = await this.probeVideo(inputPath);
    const dirs = this.getDirs();
    const ext = format === "wav" ? "wav" : "mp3";
    const base = sanitizeFilename(path.basename(inputPath, path.extname(inputPath)), "audio");
    const outPath = path.join(dirs.exports, `${base}_${Date.now()}.${ext}`);
    const args = ["-y", "-i", inputPath, "-vn"];
    if (ext === "mp3") {
      args.push("-c:a", "libmp3lame", "-q:a", "2");
    } else {
      args.push("-c:a", "pcm_s16le");
    }
    args.push(outPath);
    await this.runFfmpegWithProgress(args, probe.durationSec || 10, (pct) => {
      this.emitEvent("studio:progress", { percent: pct, stage: `Đang tách âm thanh .${ext}...` });
    });
    return { ok: true, outputPath: outPath };
  }

  async captureThumbnail({ inputPath, timeSec = 1 }) {
    if (!inputPath || !fs.existsSync(inputPath)) {
      throw new Error("Không tìm thấy video nguồn.");
    }
    const dirs = this.getDirs();
    const base = sanitizeFilename(path.basename(inputPath, path.extname(inputPath)), "thumb");
    const outPath = path.join(dirs.thumbnails, `${base}_${Math.round(timeSec)}s_${Date.now()}.jpg`);
    await this.runFfmpegWithProgress(
      ["-y", "-ss", Math.max(0, Number(timeSec)).toFixed(2), "-i", inputPath, "-frames:v", "1", "-q:v", "2", outPath],
      1,
      null
    );
    return { ok: true, outputPath: outPath };
  }

  // Optional hook for external offline whisper.cpp binary (never bundled inside installer)
  async runWhisperSubtitles({ inputPath, whisperBinaryPath, whisperModelPath }) {
    if (!whisperBinaryPath || !fs.existsSync(whisperBinaryPath)) {
      throw new Error("Chưa chọn file chạy bộ tách phụ đề ngoại tuyến trong Cài đặt.");
    }
    if (!whisperModelPath || !fs.existsSync(whisperModelPath)) {
      throw new Error("Chưa chọn tệp dữ liệu ngôn ngữ tiếng Việt cho bộ tách phụ đề.");
    }
    if (!inputPath || !fs.existsSync(inputPath)) {
      throw new Error("Không tìm thấy video nguồn.");
    }

    const dirs = this.getDirs();
    const base = sanitizeFilename(path.basename(inputPath, path.extname(inputPath)), "subs");
    const tempWav = path.join(dirs.exports, `.tmp_${Date.now()}.wav`);
    const outPrefix = path.join(dirs.exports, `${base}_sub_${Date.now()}`);

    try {
      await this.runFfmpegWithProgress(
        ["-y", "-i", inputPath, "-vn", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", tempWav],
        10,
        null
      );
      await new Promise((resolve, reject) => {
        const child = spawn(
          whisperBinaryPath,
          ["-m", whisperModelPath, "-f", tempWav, "-l", "vi", "-osrt", "-of", outPrefix],
          { windowsHide: true }
        );
        child.on("error", (err) => reject(err));
        child.on("close", (code) => {
          if (code === 0) resolve();
          else reject(new Error(`Tách phụ đề thất bại (mã ${code}).`));
        });
      });
      return { ok: true, srtPath: `${outPrefix}.srt` };
    } finally {
      try {
        if (fs.existsSync(tempWav)) fs.unlinkSync(tempWav);
      } catch {
        // ignore
      }
    }
  }
}

module.exports = {
  StudioEngine,
  parseFfmpegTimeSeconds,
};
