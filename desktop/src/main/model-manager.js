const { execFile } = require("node:child_process");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const {
  DEFAULT_OLLAMA_URL,
  DEFAULT_ROUTER_MODEL,
  FALLBACK_ROUTER_MODEL,
  matchInstalledModel,
  normalizeOllamaUrl,
} = require("./hardware-profile");

const DEFAULT_MANIFEST = Object.freeze({
  id: DEFAULT_ROUTER_MODEL,
  fallbackIds: [FALLBACK_ROUTER_MODEL],
  displayName: "Trợ lý nhẹ PinePlay v0.7",
  version: "0.7.0",
  downloadUrl: "",
  sha256: "",
  approxSizeMb: 1150,
  modelfileTemplate:
    "FROM {{GGUF_PATH}}\nPARAMETER num_ctx 2048\nPARAMETER num_predict 256\nPARAMETER temperature 0.0\nPARAMETER top_k 1\n",
});

function sanitizeModelfile(template, ggufPath) {
  const base = String(template || DEFAULT_MANIFEST.modelfileTemplate);
  const replaced = base.replace(/\{\{GGUF_PATH\}\}/g, String(ggufPath).replace(/\\/g, "/"));
  // Guarantee no hardcoded num_thread parameter is baked into shared models
  const lines = replaced
    .split(/\r?\n/)
    .filter((line) => !/^\s*PARAMETER\s+num_thread\b/i.test(line));
  return `${lines.join("\n").trim()}\n`;
}

function defaultExecOllamaCreate(modelId, modelfilePath) {
  return new Promise((resolve, reject) => {
    execFile(
      "ollama",
      ["create", modelId, "-f", modelfilePath],
      { timeout: 120000, windowsHide: true, maxBuffer: 2 * 1024 * 1024 },
      (err, stdout, stderr) => {
        if (err) {
          reject(new Error((stderr || err.message || "Không thể tạo mô hình cục bộ.").trim()));
          return;
        }
        resolve({ ok: true, output: String(stdout || "").trim() });
      }
    );
  });
}

class ModelManager {
  constructor(opts = {}) {
    this.manifestPath = opts.manifestPath || path.resolve(__dirname, "..", "..", "config", "shared-model.json");
    this.userDataDir = opts.userDataDir || path.join(os.homedir(), ".pineplay");
    this.offlineModelsDir = opts.offlineModelsDir || path.resolve(__dirname, "..", "..", "models");
    this.ollamaUrl = normalizeOllamaUrl(opts.ollamaUrl || DEFAULT_OLLAMA_URL);
    this.fetchImpl = opts.fetchImpl || fetch;
    this.execOllamaCreate = opts.execOllamaCreate || defaultExecOllamaCreate;
    this.probeTimeoutMs = Number(opts.probeTimeoutMs || 2200);
    this.activeAbort = null;
  }

  loadManifest() {
    try {
      if (!this.manifestPath || !fs.existsSync(this.manifestPath)) {
        return { ...DEFAULT_MANIFEST };
      }
      const parsed = JSON.parse(fs.readFileSync(this.manifestPath, "utf8"));
      if (!parsed || typeof parsed !== "object") {
        return { ...DEFAULT_MANIFEST };
      }
      const id = String(parsed.id || DEFAULT_MANIFEST.id).trim();
      // Policy guard: never advertise or auto-download 8B brain for end users
      const safeId = /8b/i.test(id) ? DEFAULT_MANIFEST.id : id;
      return {
        id: safeId,
        fallbackIds: Array.isArray(parsed.fallbackIds) && parsed.fallbackIds.length > 0
          ? parsed.fallbackIds.filter((x) => typeof x === "string" && !/8b/i.test(x))
          : [...DEFAULT_MANIFEST.fallbackIds],
        displayName: String(parsed.displayName || DEFAULT_MANIFEST.displayName),
        version: String(parsed.version || DEFAULT_MANIFEST.version),
        downloadUrl: String(parsed.downloadUrl || "").trim(),
        sha256: String(parsed.sha256 || "").trim().toLowerCase(),
        approxSizeMb: Number(parsed.approxSizeMb || DEFAULT_MANIFEST.approxSizeMb),
        modelfileTemplate: String(parsed.modelfileTemplate || DEFAULT_MANIFEST.modelfileTemplate),
      };
    } catch {
      return { ...DEFAULT_MANIFEST };
    }
  }

  scanOfflineModels(dir = this.offlineModelsDir) {
    try {
      if (!dir || !fs.existsSync(dir)) return [];
      return fs
        .readdirSync(dir)
        .filter((name) => name.toLowerCase().endsWith(".gguf"))
        .map((name) => {
          const fullPath = path.join(dir, name);
          let sizeBytes = 0;
          try {
            sizeBytes = fs.statSync(fullPath).size;
          } catch {
            // ignore
          }
          return { name, filePath: fullPath, sizeBytes };
        })
        .sort((a, b) => a.name.localeCompare(b.name));
    } catch {
      return [];
    }
  }

  async probeOllamaTags(overrideUrl = "") {
    const baseUrl = normalizeOllamaUrl(overrideUrl || this.ollamaUrl);
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.probeTimeoutMs);
    try {
      const resp = await this.fetchImpl(`${baseUrl}/api/tags`, {
        method: "GET",
        signal: controller.signal,
      });
      if (!resp || !resp.ok) {
        return { reachable: false, models: [] };
      }
      const data = await resp.json().catch(() => null);
      const rawModels = Array.isArray(data?.models) ? data.models : [];
      const models = rawModels
        .map((m) => (typeof m === "string" ? m : String(m?.name || m?.model || "").trim()))
        .filter(Boolean);
      return { reachable: true, models };
    } catch {
      return { reachable: false, models: [] };
    } finally {
      clearTimeout(timer);
    }
  }

  async getStatus(overrideUrl = "") {
    const manifest = this.loadManifest();
    const targetUrl = normalizeOllamaUrl(overrideUrl || this.ollamaUrl);
    const tags = await this.probeOllamaTags(targetUrl);
    const candidates = [manifest.id, ...(manifest.fallbackIds || [])];
    const installedRouterModel = matchInstalledModel(tags.models, candidates);
    const hasRouterModel = Boolean(installedRouterModel);
    const offlineGgufFiles = this.scanOfflineModels();
    const canDownloadOnline = Boolean(manifest.downloadUrl && /^https?:\/\//i.test(manifest.downloadUrl));

    let statusLabel = "Đang dùng gợi ý web";
    let guidance = "";
    if (!tags.reachable) {
      statusLabel = "Đang dùng gợi ý web";
      guidance = "Chưa phát hiện máy chủ trợ lý cục bộ. Bạn vẫn dùng đầy đủ PinePlay bằng gợi ý web.";
    } else if (hasRouterModel) {
      statusLabel = "Trợ lý nhẹ trên máy";
      guidance = `Đã sẵn sàng mô hình nhẹ ${installedRouterModel}.`;
    } else if (offlineGgufFiles.length > 0) {
      statusLabel = "Tải mô hình nhẹ";
      guidance = `Tìm thấy ${offlineGgufFiles.length} tệp mô hình ngoại tuyến cạnh ứng dụng. Bấm Cài đặt để nạp ngay.`;
    } else if (canDownloadOnline) {
      statusLabel = "Tải mô hình nhẹ";
      guidance = `Có thể tải ${manifest.displayName} (~${manifest.approxSizeMb} MB).`;
    } else {
      statusLabel = "Đang dùng gợi ý web";
      guidance = "Chưa có liên kết tải chính thức cho bản nhẹ v0.7. Hãy chép tệp .gguf vào thư mục models cạnh ứng dụng hoặc tiếp tục dùng gợi ý web.";
    }

    return {
      ollamaUrl: targetUrl,
      ollamaAvailable: tags.reachable,
      installedModels: tags.models,
      installedRouterModel,
      hasRouterModel,
      manifest,
      offlineGgufFiles,
      canDownloadOnline,
      statusLabel,
      guidance,
    };
  }

  cancelDownload() {
    if (this.activeAbort) {
      try {
        this.activeAbort.abort();
      } catch {
        // ignore
      }
      this.activeAbort = null;
      return true;
    }
    return false;
  }

  async _installFromGguf(ggufPath, manifest, onProgress) {
    const modelsDir = path.join(this.userDataDir, "models");
    fs.mkdirSync(modelsDir, { recursive: true });
    const modelfilePath = path.join(modelsDir, `Modelfile.${manifest.id}`);
    const content = sanitizeModelfile(manifest.modelfileTemplate, ggufPath);
    fs.writeFileSync(modelfilePath, content, "utf8");
    if (typeof onProgress === "function") {
      onProgress({ percent: 95, stage: "Đang nạp mô hình nhẹ vào máy chủ cục bộ..." });
    }
    await this.execOllamaCreate(manifest.id, modelfilePath);
    if (typeof onProgress === "function") {
      onProgress({ percent: 100, stage: "Hoàn tất cài đặt mô hình nhẹ." });
    }
    return { ok: true, modelId: manifest.id, ggufPath, modelfilePath };
  }

  async downloadAndInstall({ ollamaUrl = "", onProgress = null, offlineFilePath = "" } = {}) {
    const manifest = this.loadManifest();
    const targetUrl = normalizeOllamaUrl(ollamaUrl || this.ollamaUrl);
    const tags = await this.probeOllamaTags(targetUrl);

    if (!tags.reachable) {
      return {
        ok: false,
        fallbackToWeb: true,
        code: "ollama_missing",
        message: "Chưa thấy máy chủ trợ lý cục bộ đang chạy. Ứng dụng sẽ dùng gợi ý web bình thường.",
      };
    }

    // Check explicit offline file or auto-detected USB/portable models/ folder first if no online URL
    const offlineList = this.scanOfflineModels();
    const chosenOffline =
      offlineFilePath && fs.existsSync(offlineFilePath)
        ? offlineFilePath
        : !manifest.downloadUrl && offlineList.length > 0
          ? offlineList[0].filePath
          : "";

    if (chosenOffline) {
      try {
        return await this._installFromGguf(chosenOffline, manifest, onProgress);
      } catch (err) {
        return {
          ok: false,
          fallbackToWeb: true,
          code: "ollama_create_failed",
          message: `Không thể nạp tệp mô hình ngoại tuyến: ${err.message}`,
        };
      }
    }

    if (!manifest.downloadUrl || !/^https?:\/\//i.test(manifest.downloadUrl)) {
      return {
        ok: false,
        fallbackToWeb: true,
        code: "manifest_url_empty",
        message:
          "Liên kết tải mô hình nhẹ v0.7 chưa được công bố. Bạn có thể đặt tệp .gguf vào thư mục models cạnh ứng dụng hoặc tiếp tục dùng gợi ý web.",
      };
    }

    const modelsDir = path.join(this.userDataDir, "models");
    fs.mkdirSync(modelsDir, { recursive: true });
    const tempPath = path.join(modelsDir, `${manifest.id}.gguf.part`);
    const finalPath = path.join(modelsDir, `${manifest.id}.gguf`);

    const abortController = new AbortController();
    this.activeAbort = abortController;
    const hash = crypto.createHash("sha256");

    try {
      const resp = await this.fetchImpl(manifest.downloadUrl, {
        method: "GET",
        signal: abortController.signal,
      });
      if (!resp || !resp.ok) {
        return {
          ok: false,
          fallbackToWeb: true,
          code: "download_http_error",
          message: `Không thể tải mô hình nhẹ lúc này (mã ${resp ? resp.status : 0}).`,
        };
      }

      const totalBytes = Number(resp.headers && typeof resp.headers.get === "function" ? resp.headers.get("content-length") : 0);
      let receivedBytes = 0;

      const ws = fs.createWriteStream(tempPath);
      const writeChunk = (buf) =>
        new Promise((resolve, reject) => {
          ws.write(buf, (err) => (err ? reject(err) : resolve()));
        });

      if (resp.body && typeof resp.body.getReader === "function") {
        const reader = resp.body.getReader();
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          const chunk = Buffer.from(value);
          hash.update(chunk);
          await writeChunk(chunk);
          receivedBytes += chunk.length;
          if (typeof onProgress === "function") {
            const pct = totalBytes > 0 ? Math.min(92, Math.round((receivedBytes / totalBytes) * 92)) : 50;
            onProgress({ percent: pct, stage: `Đang tải mô hình nhẹ (${pct}%)...` });
          }
        }
      } else {
        const buf = Buffer.from(await resp.arrayBuffer());
        hash.update(buf);
        await writeChunk(buf);
        receivedBytes = buf.length;
      }

      await new Promise((resolve, reject) => {
        ws.end((err) => (err ? reject(err) : resolve()));
      });

      const actualSha = hash.digest("hex").toLowerCase();
      if (manifest.sha256 && actualSha !== manifest.sha256) {
        try {
          if (fs.existsSync(tempPath)) fs.unlinkSync(tempPath);
        } catch {
          // ignore
        }
        return {
          ok: false,
          fallbackToWeb: true,
          code: "sha256_mismatch",
          expectedSha256: manifest.sha256,
          actualSha256: actualSha,
          message: "Tệp mô hình tải về không khớp mã kiểm tra an toàn nên đã tự động xóa.",
        };
      }

      if (fs.existsSync(finalPath)) {
        try {
          fs.unlinkSync(finalPath);
        } catch {
          // ignore
        }
      }
      fs.renameSync(tempPath, finalPath);
      return await this._installFromGguf(finalPath, manifest, onProgress);
    } catch (err) {
      try {
        if (fs.existsSync(tempPath)) fs.unlinkSync(tempPath);
      } catch {
        // ignore
      }
      const aborted = err && err.name === "AbortError";
      return {
        ok: false,
        fallbackToWeb: true,
        code: aborted ? "download_cancelled" : "download_failed",
        message: aborted ? "Đã hủy tải mô hình nhẹ." : `Tải mô hình nhẹ thất bại: ${err.message}`,
      };
    } finally {
      if (this.activeAbort === abortController) {
        this.activeAbort = null;
      }
    }
  }
}

module.exports = {
  ModelManager,
  DEFAULT_MANIFEST,
  sanitizeModelfile,
};
