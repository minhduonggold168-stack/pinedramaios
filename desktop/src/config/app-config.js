const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const BRIDGE_BASE_URL = "https://pineplay-bridge.minhduonggold168.workers.dev";
const GOOGLE_DESKTOP_CLIENT_ID_PLACEHOLDER = "DAN_GOOGLE_DESKTOP_CLIENT_ID_VAO_DAY";
const GOOGLE_DESKTOP_CLIENT_ID = "741435256696-0mjedr8usr00cfjrf97ee87t3le3llrs.apps.googleusercontent.com";

const AI_MODELS = {
  fast: "gemini-flash-latest",
  deep: "gemini-pro-latest",
};

const AI_MODEL_FALLBACKS = {
  fast: ["gemini-flash-latest", "gemini-2.5-flash-lite", "gemini-2.0-flash"],
  deep: ["gemini-pro-latest", "gemini-flash-latest", "gemini-2.5-flash-lite"],
};

const PLATFORMS = {
  youtube: {
    id: "youtube",
    label: "Trang chủ",
    url: "https://www.youtube.com",
    partitionKind: "google",
    supportsUnreadBadge: false,
  },
  tiktok: {
    id: "tiktok",
    label: "TikTok",
    url: "https://www.tiktok.com",
    partitionKind: "social",
    supportsUnreadBadge: false,
  },
  facebook: {
    id: "facebook",
    label: "Facebook",
    url: "https://www.facebook.com",
    partitionKind: "social",
    supportsUnreadBadge: true,
  },
  messenger: {
    id: "messenger",
    label: "Messenger",
    url: "https://www.messenger.com",
    fallbackUrl: "https://www.facebook.com/messages",
    partitionKind: "social",
    supportsUnreadBadge: true,
  },
  discord: {
    id: "discord",
    label: "Discord",
    url: "https://discord.com/app",
    partitionKind: "social",
    supportsUnreadBadge: true,
  },
  gemini: {
    id: "gemini",
    label: "Gemini Web",
    url: "https://gemini.google.com/app",
    partitionKind: "google",
    supportsUnreadBadge: false,
    secondary: true,
  },
};

const SYNC_COLLECTIONS = [
  "liked",
  "history",
  "subscriptions",
  "search_history",
  "preferences",
  "ideas",
  "projects",
  "snippets",
  "calendar",
];

function isGoogleClientConfigured(clientId) {
  const clean = String(clientId || "").trim();
  return Boolean(clean && clean !== GOOGLE_DESKTOP_CLIENT_ID_PLACEHOLDER);
}

function getDefaultMediaBaseDir() {
  return path.join(os.homedir(), "Videos", "PinePlay");
}

function resolveMediaFolders(baseDir) {
  const root = baseDir && String(baseDir).trim() ? path.resolve(String(baseDir).trim()) : getDefaultMediaBaseDir();
  return {
    base: root,
    downloads: path.join(root, "TaiVe"),
    exports: path.join(root, "DaXuat"),
    thumbnails: path.join(root, "Thumbnail"),
    recordings: path.join(root, "BanGhiManHinh"),
  };
}

function ensureMediaFolders(baseDir) {
  const dirs = resolveMediaFolders(baseDir);
  for (const dirPath of Object.values(dirs)) {
    fs.mkdirSync(dirPath, { recursive: true });
  }
  return dirs;
}

function resolveFfmpegExecutable() {
  try {
    const rawPath = require("ffmpeg-static");
    if (typeof rawPath === "string" && rawPath) {
      const unpacked = rawPath.replace(/app\.asar([\\/])/i, "app.asar.unpacked$1");
      if (fs.existsSync(unpacked)) {
        return unpacked;
      }
      if (fs.existsSync(rawPath)) {
        return rawPath;
      }
    }
  } catch {
    // Fallback to system PATH
  }
  return "ffmpeg";
}

module.exports = {
  BRIDGE_BASE_URL,
  GOOGLE_DESKTOP_CLIENT_ID,
  GOOGLE_DESKTOP_CLIENT_ID_PLACEHOLDER,
  AI_MODELS,
  AI_MODEL_FALLBACKS,
  PLATFORMS,
  SYNC_COLLECTIONS,
  isGoogleClientConfigured,
  getDefaultMediaBaseDir,
  resolveMediaFolders,
  ensureMediaFolders,
  resolveFfmpegExecutable,
};
