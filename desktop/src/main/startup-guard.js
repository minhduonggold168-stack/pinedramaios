const fs = require("node:fs");
const path = require("node:path");

const MAX_LOG_BYTES = 512 * 1024;
const RELAUNCH_COOLDOWN_MS = 60 * 1000;

function ensureParentDir(filePath) {
  if (!filePath) return;
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
}

function appendStartupLog(logFile, level, message, extra = null) {
  if (!logFile) return false;
  try {
    ensureParentDir(logFile);
    if (fs.existsSync(logFile)) {
      const stat = fs.statSync(logFile);
      if (stat.size >= MAX_LOG_BYTES) {
        const backup = `${logFile}.old`;
        try {
          if (fs.existsSync(backup)) fs.unlinkSync(backup);
          fs.renameSync(logFile, backup);
        } catch {
          fs.writeFileSync(logFile, "", "utf8");
        }
      }
    }
    const ts = new Date().toISOString();
    const extraStr =
      extra !== null && extra !== undefined
        ? ` | ${typeof extra === "string" ? extra : JSON.stringify(extra)}`
        : "";
    fs.appendFileSync(logFile, `[${ts}] [${String(level || "INFO").toUpperCase()}] ${message}${extraStr}\n`, "utf8");
    return true;
  } catch {
    return false;
  }
}

function defaultGpuCompatState() {
  return {
    disableHardwareAcceleration: false,
    reason: "",
    lastCrashAt: 0,
    lastAutoRelaunchAt: 0,
  };
}

function readGpuCompatState(compatFile) {
  if (!compatFile || !fs.existsSync(compatFile)) {
    return defaultGpuCompatState();
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(compatFile, "utf8"));
    return { ...defaultGpuCompatState(), ...(parsed && typeof parsed === "object" ? parsed : {}) };
  } catch {
    return defaultGpuCompatState();
  }
}

function writeGpuCompatState(compatFile, patch = {}) {
  const next = { ...readGpuCompatState(compatFile), ...(patch || {}) };
  if (compatFile) {
    try {
      ensureParentDir(compatFile);
      fs.writeFileSync(compatFile, JSON.stringify(next, null, 2), "utf8");
    } catch {
      // ignore write failure cleanly
    }
  }
  return next;
}

function shouldDisableHardwareAcceleration(compatState, argv = [], env = {}) {
  if (compatState && compatState.disableHardwareAcceleration === true) {
    return true;
  }
  const args = Array.isArray(argv) ? argv : [];
  if (args.includes("--disable-gpu") || args.includes("--software-gpu")) {
    return true;
  }
  if (env && String(env.PINEPLAY_SOFTWARE_GPU || "") === "1") {
    return true;
  }
  return false;
}

function recordGpuCrashAndShouldRelaunch(compatFile, nowMs = Date.now(), reason = "gpu-process-gone") {
  const prev = readGpuCompatState(compatFile);
  const elapsed = prev.lastAutoRelaunchAt ? nowMs - Number(prev.lastAutoRelaunchAt) : Infinity;
  const shouldRelaunch = !prev.disableHardwareAcceleration && elapsed >= RELAUNCH_COOLDOWN_MS;
  const next = writeGpuCompatState(compatFile, {
    disableHardwareAcceleration: true,
    reason,
    lastCrashAt: nowMs,
    lastAutoRelaunchAt: shouldRelaunch ? nowMs : prev.lastAutoRelaunchAt,
  });
  return { shouldRelaunch, state: next };
}

module.exports = {
  MAX_LOG_BYTES,
  RELAUNCH_COOLDOWN_MS,
  appendStartupLog,
  defaultGpuCompatState,
  readGpuCompatState,
  writeGpuCompatState,
  shouldDisableHardwareAcceleration,
  recordGpuCrashAndShouldRelaunch,
};
