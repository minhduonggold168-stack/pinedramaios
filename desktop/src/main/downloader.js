const { spawn } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { ensureMediaFolders, resolveFfmpegExecutable } = require("../config/app-config");

const DESKTOP_USER_AGENT =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

function sanitizeFilename(rawName, fallback = "video") {
  const cleaned = String(rawName || "")
    .replace(/[<>:"/\\|?*\x00-\x1f]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 80);
  return cleaned || fallback;
}

function detectPlatformFromUrl(rawUrl) {
  let parsed;
  try {
    parsed = new URL(String(rawUrl || "").trim());
  } catch {
    return "unknown";
  }
  const host = parsed.hostname.toLowerCase();
  if (host.includes("youtube.com") || host === "youtu.be") return "youtube";
  if (host.includes("tiktok.com")) return "tiktok";
  if (host.includes("facebook.com") || host === "fb.watch") return "facebook";
  return "unknown";
}

function extractYouTubeVideoId(rawUrl) {
  try {
    const u = new URL(String(rawUrl || "").trim());
    if (u.hostname === "youtu.be") {
      return u.pathname.replace(/^\/+/, "").split("/")[0] || "";
    }
    if (u.searchParams.get("v")) {
      return u.searchParams.get("v");
    }
    const match = u.pathname.match(/\/(?:shorts|embed|live|v)\/([A-Za-z0-9_-]{6,})/);
    return match ? match[1] : "";
  } catch {
    return "";
  }
}

class MediaDownloader {
  constructor(accountStore, emitEvent = () => {}) {
    this.accountStore = accountStore;
    this.emitEvent = emitEvent;
    this.activeJobs = new Map();
  }

  getMediaDirs() {
    const settings = this.accountStore.getPublicSettings();
    return ensureMediaFolders(settings.mediaBaseDir);
  }

  listDownloadedMedia() {
    const dirs = this.getMediaDirs();
    const exts = new Set([".mp4", ".m4a", ".mp3", ".wav", ".webm", ".mkv", ".mov"]);
    const entries = [];
    if (!fs.existsSync(dirs.downloads)) return entries;
    for (const name of fs.readdirSync(dirs.downloads)) {
      const fullPath = path.join(dirs.downloads, name);
      try {
        const stat = fs.statSync(fullPath);
        if (!stat.isFile()) continue;
        if (!exts.has(path.extname(name).toLowerCase())) continue;
        entries.push({
          id: name,
          title: path.basename(name, path.extname(name)),
          filePath: fullPath,
          sizeBytes: stat.size,
          createdAt: stat.mtime.toISOString(),
          ext: path.extname(name).toLowerCase(),
        });
      } catch {
        // skip unreadable entry
      }
    }
    entries.sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    return entries;
  }

  cancelJob(jobId) {
    const job = this.activeJobs.get(jobId);
    if (!job) return false;
    job.cancelled = true;
    try {
      job.controller.abort();
    } catch {
      // ignore
    }
    if (job.child && !job.child.killed) {
      try {
        job.child.kill("SIGTERM");
      } catch {
        // ignore
      }
    }
    return true;
  }

  async downloadFromUrl({ url, quality = "1080p", jobId: customJobId }) {
    const targetUrl = String(url || "").trim();
    if (!targetUrl) {
      throw new Error("Vui lòng dán liên kết video hợp lệ.");
    }
    const platform = detectPlatformFromUrl(targetUrl);
    const jobId = customJobId || `dl_${Date.now()}`;
    const controller = new AbortController();
    const job = { id: jobId, url: targetUrl, platform, quality, controller, cancelled: false, child: null };
    this.activeJobs.set(jobId, job);

    const report = (pct, stage) => {
      this.emitEvent("download:progress", { jobId, platform, percent: Math.round(pct), stage });
    };

    try {
      report(3, "Đang phân tích liên kết video...");
      let result;
      if (platform === "youtube") {
        result = await this.downloadYouTube(targetUrl, quality, job, report);
      } else if (platform === "tiktok") {
        result = await this.downloadTikTokNoLogo(targetUrl, job, report);
      } else if (platform === "facebook") {
        result = await this.downloadFacebookVideo(targetUrl, job, report);
      } else {
        throw new Error("Chỉ hỗ trợ tải trực tiếp liên kết từ YouTube, TikTok và Facebook.");
      }

      this.emitEvent("download:done", { jobId, ...result });
      return { ok: true, jobId, ...result };
    } catch (err) {
      const message = job.cancelled ? "Đã hủy tải video." : err.message || "Không thể tải video.";
      this.emitEvent("download:error", { jobId, error: message, cancelled: job.cancelled });
      throw new Error(message);
    } finally {
      this.activeJobs.delete(jobId);
    }
  }

  async streamToFile(url, destPath, signal, headers = {}, onProgress = null) {
    const res = await fetch(url, {
      method: "GET",
      headers: { "User-Agent": DESKTOP_USER_AGENT, ...headers },
      signal,
    });
    if (!res.ok || !res.body) {
      throw new Error(`Máy chủ nguồn trả về lỗi (mã ${res.status})`);
    }
    const total = Number(res.headers.get("content-length") || 0);
    let received = 0;
    const out = fs.createWriteStream(destPath);
    try {
      const reader = res.body.getReader();
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        if (signal.aborted) {
          throw new Error("Đã hủy tải.");
        }
        received += value.byteLength;
        await new Promise((resolve, reject) => {
          out.write(Buffer.from(value), (writeErr) => (writeErr ? reject(writeErr) : resolve()));
        });
        if (onProgress && total > 0) {
          onProgress(Math.min(1, received / total), received, total);
        }
      }
      await new Promise((resolve) => out.end(resolve));
    } catch (err) {
      out.destroy();
      try {
        if (fs.existsSync(destPath)) fs.unlinkSync(destPath);
      } catch {
        // ignore
      }
      throw err;
    }
  }

  async runFfmpeg(args, job) {
    const ffmpegExe = resolveFfmpegExecutable();
    await new Promise((resolve, reject) => {
      const child = spawn(ffmpegExe, args, { windowsHide: true });
      job.child = child;
      let stderr = "";
      child.stderr.on("data", (chunk) => {
        stderr += chunk.toString("utf8").slice(-2000);
      });
      child.on("error", (err) => reject(new Error(`Không thể chạy bộ xử lý video: ${err.message}`)));
      child.on("close", (code) => {
        job.child = null;
        if (job.cancelled) {
          reject(new Error("Đã hủy tải video."));
        } else if (code === 0) {
          resolve();
        } else {
          reject(new Error(`Ghép video thất bại (mã ${code}): ${stderr.slice(-240)}`));
        }
      });
    });
  }

  async downloadYouTube(targetUrl, quality, job, report) {
    const videoId = extractYouTubeVideoId(targetUrl);
    if (!videoId) {
      throw new Error("Không tìm thấy mã video YouTube trong đường dẫn.");
    }

    const playerRes = await fetch("https://www.youtube.com/youtubei/v1/player", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "User-Agent": "com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12; en_US)",
      },
      signal: job.controller.signal,
      body: JSON.stringify({
        videoId,
        context: {
          client: {
            clientName: "ANDROID_VR",
            clientVersion: "1.56.21",
            androidSdkVersion: 32,
            hl: "vi",
            gl: "VN",
          },
        },
      }),
    });
    if (!playerRes.ok) {
      throw new Error(`Không lấy được thông tin video YouTube (mã ${playerRes.status}).`);
    }
    const data = await playerRes.json();
    const details = data.videoDetails || {};
    const title = sanitizeFilename(details.title, `youtube_${videoId}`);
    const adaptive = (data.streamingData && data.streamingData.adaptiveFormats) || [];
    const progressive = (data.streamingData && data.streamingData.formats) || [];

    const dirs = this.getMediaDirs();
    const maxHeight = quality === "360p" ? 360 : quality === "720p" ? 720 : 1080;

    if (quality === "audio") {
      const audioStreams = adaptive
        .filter((f) => f.url && String(f.mimeType || "").startsWith("audio/mp4"))
        .sort((a, b) => (b.bitrate || 0) - (a.bitrate || 0));
      const bestAudio = audioStreams[0];
      if (!bestAudio) {
        throw new Error("Video này không cho phép tách âm thanh trực tiếp.");
      }
      const outAudio = path.join(dirs.downloads, `${title}.m4a`);
      await this.streamToFile(bestAudio.url, outAudio, job.controller.signal, {}, (ratio) => {
        report(10 + ratio * 88, "Đang tải âm thanh...");
      });
      report(100, "Tải hoàn tất");
      return { title, filePath: outAudio, platform: "youtube" };
    }

    const videoCandidates = adaptive
      .filter((f) => f.url && String(f.mimeType || "").startsWith("video/mp4") && (f.height || 0) <= maxHeight)
      .sort((a, b) => (b.height || 0) - (a.height || 0) || (b.bitrate || 0) - (a.bitrate || 0));
    const audioCandidates = adaptive
      .filter((f) => f.url && String(f.mimeType || "").startsWith("audio/mp4"))
      .sort((a, b) => (b.bitrate || 0) - (a.bitrate || 0));

    const bestVideo = videoCandidates[0];
    const bestAudio = audioCandidates[0];
    const outFile = path.join(dirs.downloads, `${title}.mp4`);

    if (bestVideo && bestAudio) {
      const tmpVideo = path.join(dirs.downloads, `.tmp_${job.id}_v.mp4`);
      const tmpAudio = path.join(dirs.downloads, `.tmp_${job.id}_a.m4a`);
      try {
        await this.streamToFile(bestVideo.url, tmpVideo, job.controller.signal, {}, (ratio) => {
          report(8 + ratio * 56, `Đang tải hình ảnh (${bestVideo.height || maxHeight}p)...`);
        });
        await this.streamToFile(bestAudio.url, tmpAudio, job.controller.signal, {}, (ratio) => {
          report(65 + ratio * 20, "Đang tải luồng âm thanh...");
        });
        report(88, "Đang ghép video và âm thanh chuẩn HD...");
        await this.runFfmpeg(
          ["-y", "-i", tmpVideo, "-i", tmpAudio, "-c:v", "copy", "-c:a", "copy", "-movflags", "+faststart", outFile],
          job
        );
      } finally {
        for (const p of [tmpVideo, tmpAudio]) {
          try {
            if (fs.existsSync(p)) fs.unlinkSync(p);
          } catch {
            // ignore
          }
        }
      }
      report(100, "Tải hoàn tất");
      return { title, filePath: outFile, platform: "youtube" };
    }

    const fallbackProg = progressive.filter((f) => f.url).sort((a, b) => (b.height || 0) - (a.height || 0))[0];
    if (!fallbackProg) {
      throw new Error("Video YouTube này hiện không hỗ trợ tải trực tiếp (có thể bị giới hạn độ tuổi).");
    }
    await this.streamToFile(fallbackProg.url, outFile, job.controller.signal, {}, (ratio) => {
      report(10 + ratio * 88, "Đang tải video...");
    });
    report(100, "Tải hoàn tất");
    return { title, filePath: outFile, platform: "youtube" };
  }

  async downloadTikTokNoLogo(targetUrl, job, report) {
    const resolveRes = await fetch("https://www.tikwm.com/api/?url=" + encodeURIComponent(targetUrl), {
      method: "GET",
      headers: { "User-Agent": DESKTOP_USER_AGENT },
      signal: job.controller.signal,
    });
    if (!resolveRes.ok) {
      throw new Error("Không thể phân tích video TikTok không logo lúc này.");
    }
    const json = await resolveRes.json();
    const info = json && json.data ? json.data : null;
    const downloadUrl = info && (info.hdplay || info.play || "");
    if (!downloadUrl) {
      throw new Error("Không tìm thấy luồng video TikTok không logo.");
    }
    const title = sanitizeFilename(info.title || info.id, `tiktok_${Date.now()}`);
    const dirs = this.getMediaDirs();
    const outFile = path.join(dirs.downloads, `${title}_nologo.mp4`);
    await this.streamToFile(downloadUrl, outFile, job.controller.signal, { Referer: "https://www.tiktok.com/" }, (r) => {
      report(15 + r * 83, "Đang tải video TikTok không logo...");
    });
    report(100, "Tải hoàn tất");
    return { title, filePath: outFile, platform: "tiktok" };
  }

  async downloadFacebookVideo(targetUrl, job, report) {
    const pageRes = await fetch(targetUrl, {
      method: "GET",
      headers: {
        "User-Agent": DESKTOP_USER_AGENT,
        Accept: "text/html,application/xhtml+xml",
        "Accept-Language": "vi-VN,vi;q=0.9",
      },
      redirect: "follow",
      signal: job.controller.signal,
    });
    if (!pageRes.ok) {
      throw new Error("Không thể đọc trang video Facebook (có thể bài viết ở chế độ riêng tư).");
    }
    const html = await pageRes.text();
    const patterns = [
      /"browser_native_hd_url":"([^"]+)"/,
      /"playable_url_quality_hd":"([^"]+)"/,
      /"hd_src_no_ratelimit":"([^"]+)"/,
      /"browser_native_sd_url":"([^"]+)"/,
      /"playable_url":"([^"]+)"/,
    ];
    let streamUrl = "";
    for (const pat of patterns) {
      const m = html.match(pat);
      if (m && m[1]) {
        streamUrl = m[1].replace(/\\u0025/g, "%").replace(/\\\//g, "/").replace(/\\u0026/g, "&");
        break;
      }
    }
    if (!streamUrl) {
      throw new Error("Không tìm thấy luồng video công khai trên bài Facebook này.");
    }
    const titleMatch = html.match(/<title>([^<]+)<\/title>/i);
    const title = sanitizeFilename(titleMatch ? titleMatch[1] : "", `facebook_${Date.now()}`);
    const dirs = this.getMediaDirs();
    const outFile = path.join(dirs.downloads, `${title}.mp4`);
    await this.streamToFile(streamUrl, outFile, job.controller.signal, { Referer: "https://www.facebook.com/" }, (r) => {
      report(15 + r * 83, "Đang tải video Facebook...");
    });
    report(100, "Tải hoàn tất");
    return { title, filePath: outFile, platform: "facebook" };
  }
}

module.exports = {
  MediaDownloader,
  detectPlatformFromUrl,
  extractYouTubeVideoId,
  sanitizeFilename,
};
