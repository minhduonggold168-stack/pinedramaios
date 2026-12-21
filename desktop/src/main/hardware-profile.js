const { execFile } = require("node:child_process");
const os = require("node:os");

const DEFAULT_OLLAMA_URL = "http://127.0.0.1:11434";
const DEFAULT_ROUTER_MODEL = "pineplay-router-v07-lowvram";
const FALLBACK_ROUTER_MODEL = "pineplay-router-v06-lowvram";
const DEFAULT_BRAIN_MODEL = "pineplay-brain-8b";
const VALID_COMPUTE_MODES = new Set(["auto", "cloud_only", "light", "balanced_swap", "high_spec"]);

function normalizeOllamaUrl(rawUrl) {
  const clean = String(rawUrl || "").trim().replace(/\/+$/, "");
  if (!clean) return DEFAULT_OLLAMA_URL;
  return clean.replace(/\/api\/(chat|generate|tags)$/i, "");
}

function normalizeThreadSetting(value, env = process.env) {
  const raw = value !== undefined && value !== null && String(value).trim() !== ""
    ? String(value).trim()
    : String(env.PINEPLAY_OLLAMA_THREADS || "").trim();
  if (!raw || raw.toLowerCase() === "auto") return "auto";
  const parsed = Number.parseInt(raw, 10);
  if (Number.isFinite(parsed) && parsed > 0 && String(parsed) === raw) {
    return parsed;
  }
  return "auto";
}

function computeDynamicFreeRamFloor(totalRamMb) {
  const total = Number(totalRamMb || 0);
  return Math.max(3072, Math.round(total * 0.20));
}

function parseNvidiaSmiCsv(stdout) {
  const line = String(stdout || "")
    .split(/\r?\n/)
    .map((l) => l.trim())
    .find(Boolean);
  if (!line) return { gpuName: null, vramTotalMb: 0, vramFreeMb: 0 };
  const parts = line.split(",").map((p) => p.trim());
  const gpuName = parts[0] || null;
  const totalNum = Number.parseFloat(parts[1]);
  const freeNum = Number.parseFloat(parts[2]);
  return {
    gpuName,
    vramTotalMb: Number.isFinite(totalNum) ? Math.max(0, Math.round(totalNum)) : 0,
    vramFreeMb: Number.isFinite(freeNum) ? Math.max(0, Math.round(freeNum)) : 0,
  };
}

function detectNvidiaGpu(opts = {}) {
  const execFileImpl = opts.execFileImpl || execFile;
  const timeoutMs = Number(opts.timeoutMs || 2000);
  return new Promise((resolve) => {
    try {
      execFileImpl(
        "nvidia-smi",
        ["--query-gpu=name,memory.total,memory.free", "--format=csv,noheader,nounits"],
        { timeout: timeoutMs, windowsHide: true, maxBuffer: 64 * 1024 },
        (err, stdout) => {
          if (err) {
            resolve({ gpuName: null, vramTotalMb: 0, vramFreeMb: 0 });
            return;
          }
          resolve(parseNvidiaSmiCsv(stdout));
        }
      );
    } catch {
      resolve({ gpuName: null, vramTotalMb: 0, vramFreeMb: 0 });
    }
  });
}

async function probeHardware(opts = {}) {
  const totalRamMb = Math.round((opts.totalMemBytes ?? os.totalmem()) / (1024 * 1024));
  const freeRamMb = Math.round((opts.freeMemBytes ?? os.freemem()) / (1024 * 1024));
  const cpus = typeof os.cpus === "function" ? os.cpus() : [];
  const gpu = opts.gpuInfo || (opts.skipGpuProbe ? { gpuName: null, vramTotalMb: 0, vramFreeMb: 0 } : await detectNvidiaGpu(opts));
  return {
    platform: opts.platform || process.platform,
    logicalCores: opts.logicalCores ?? Math.max(1, cpus.length || 1),
    totalRamMb,
    freeRamMb,
    gpuName: gpu.gpuName || null,
    vramTotalMb: Number(gpu.vramTotalMb || 0),
    vramFreeMb: Number(gpu.vramFreeMb || 0),
  };
}

function matchInstalledModel(installedModels, candidates) {
  if (!Array.isArray(installedModels) || installedModels.length === 0) return "";
  const normalized = installedModels.map((item) =>
    typeof item === "string" ? item.trim() : String(item?.name || item?.model || "").trim()
  ).filter(Boolean);
  for (const candidate of candidates) {
    const clean = String(candidate || "").trim();
    if (!clean) continue;
    const hit = normalized.find(
      (name) => name === clean || name === `${clean}:latest` || name.startsWith(`${clean}:`)
    );
    if (hit) return hit;
  }
  return "";
}

function getTierStatusLabel(tier, useBrain, hasRouterModel, ollamaReachable) {
  if (tier === "cloud_only") {
    return ollamaReachable && !hasRouterModel ? "Tải mô hình nhẹ" : "Đang dùng gợi ý web";
  }
  if (useBrain) return "Suy luận sâu";
  if (hasRouterModel) return "Trợ lý nhẹ trên máy";
  return "Tải mô hình nhẹ";
}

function selectAiProfile(hw = {}, installedModels = [], userPrefs = {}) {
  const env = userPrefs.env || process.env;
  const totalRamMb = Number(hw.totalRamMb || 0);
  const freeRamMb = Number(hw.freeRamMb || 0);
  const vramTotalMb = Number(hw.vramTotalMb || 0);
  const vramFreeMb = Number(hw.vramFreeMb || 0);
  const ollamaReachable = installedModels !== null && userPrefs.ollamaReachable !== false;
  const modelList = Array.isArray(installedModels) ? installedModels : [];

  const preferredRouter = String(userPrefs.routerModelName || env.PINEPLAY_ROUTER_MODEL || DEFAULT_ROUTER_MODEL).trim();
  const preferredBrain = String(userPrefs.brainModelName || env.PINEPLAY_BRAIN_MODEL || DEFAULT_BRAIN_MODEL).trim();
  const requestedMode = VALID_COMPUTE_MODES.has(userPrefs.aiComputeMode)
    ? userPrefs.aiComputeMode
    : "auto";
  const brainEnabledRaw = String(
    userPrefs.brainEnabled !== undefined ? userPrefs.brainEnabled : (env.PINEPLAY_BRAIN_ENABLED ?? "0")
  ).trim().toLowerCase();
  const numThread = normalizeThreadSetting(userPrefs.ollamaThreads, env);
  const ollamaUrl = normalizeOllamaUrl(userPrefs.ollamaUrl || env.PINEPLAY_OLLAMA_API || DEFAULT_OLLAMA_URL);

  const routerCandidates = [preferredRouter, DEFAULT_ROUTER_MODEL, FALLBACK_ROUTER_MODEL];
  const installedRouterModel = matchInstalledModel(modelList, routerCandidates);
  const installedBrainModel = matchInstalledModel(modelList, [preferredBrain, "pineplay-brain-8b-v2", DEFAULT_BRAIN_MODEL]);
  const hasRouterModel = Boolean(installedRouterModel);
  const hasBrainModel = Boolean(installedBrainModel);
  const minFreeRamForBrainMb = computeDynamicFreeRamFloor(totalRamMb);

  let tier = "cloud_only";
  if (!ollamaReachable || requestedMode === "cloud_only" || totalRamMb < 8192 || (!hasRouterModel && !hasBrainModel)) {
    tier = "cloud_only";
  } else if (requestedMode !== "auto") {
    tier = requestedMode;
  } else if (vramTotalMb >= 8000 && totalRamMb >= 24000) {
    tier = "high_spec";
  } else if (totalRamMb >= 14000 && vramTotalMb < 8000) {
    tier = "balanced_swap";
  } else {
    tier = "light";
  }

  let useBrain = false;
  let routerCtx = 2048;
  let brainCtx = 0;
  let keepAlive = "5m";
  let swapModels = false;

  if (tier === "high_spec") {
    const brainAllowed = brainEnabledRaw !== "0";
    if (hasBrainModel && brainAllowed) {
      useBrain = true;
      brainCtx = 8192;
      keepAlive = "5m";
    } else if (!hasRouterModel && hasBrainModel) {
      useBrain = brainAllowed;
      brainCtx = brainAllowed ? 8192 : 0;
    }
    if (!useBrain && !hasRouterModel) {
      tier = "cloud_only";
    }
  } else if (tier === "balanced_swap") {
    swapModels = true;
    const explicitDevBrain = brainEnabledRaw === "1";
    if (hasBrainModel && explicitDevBrain) {
      useBrain = true;
      brainCtx = 4096;
      keepAlive = "2m";
    }
    if (!useBrain && !hasRouterModel) {
      tier = "cloud_only";
    }
  } else if (tier === "light") {
    useBrain = false;
    brainCtx = 0;
    routerCtx = 2048;
    if (!hasRouterModel) {
      tier = "cloud_only";
    }
  }

  const activeRouterModel = installedRouterModel || preferredRouter || DEFAULT_ROUTER_MODEL;
  const activeBrainModel = hasBrainModel ? installedBrainModel : preferredBrain || DEFAULT_BRAIN_MODEL;
  const statusLabel = getTierStatusLabel(tier, useBrain, hasRouterModel, ollamaReachable);

  return {
    tier,
    requestedMode,
    ollamaUrl,
    ollamaReachable,
    numThread,
    routerModel: activeRouterModel,
    brainModel: activeBrainModel,
    installedRouterModel,
    installedBrainModel,
    hasRouterModel,
    hasBrainModel,
    useBrain,
    swapModels,
    routerCtx,
    brainCtx,
    keepAlive,
    minFreeRamForBrainMb,
    freeRamMb,
    totalRamMb,
    vramTotalMb,
    vramFreeMb,
    gpuName: hw.gpuName || null,
    logicalCores: Number(hw.logicalCores || 1),
    platform: hw.platform || process.platform,
    statusLabel,
    delegateCodeMathToWeb: !useBrain,
    modelVersion: installedRouterModel.includes("v07")
      ? "v0.7"
      : installedRouterModel.includes("v06")
        ? "v0.6"
        : useBrain
          ? "8b"
          : "none",
  };
}

function buildOllamaOptions(baseOptions = {}, profile = null) {
  const out = { ...(baseOptions || {}) };
  if (profile && typeof profile.numThread === "number" && Number.isInteger(profile.numThread) && profile.numThread > 0) {
    out.num_thread = profile.numThread;
  } else {
    delete out.num_thread;
  }
  return out;
}

module.exports = {
  DEFAULT_OLLAMA_URL,
  DEFAULT_ROUTER_MODEL,
  FALLBACK_ROUTER_MODEL,
  DEFAULT_BRAIN_MODEL,
  VALID_COMPUTE_MODES,
  normalizeOllamaUrl,
  normalizeThreadSetting,
  computeDynamicFreeRamFloor,
  parseNvidiaSmiCsv,
  detectNvidiaGpu,
  probeHardware,
  matchInstalledModel,
  selectAiProfile,
  buildOllamaOptions,
};
