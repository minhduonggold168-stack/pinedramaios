const fs = require("node:fs");
const path = require("node:path");
const {
  AI_MODELS,
  GOOGLE_DESKTOP_CLIENT_ID,
  SYNC_COLLECTIONS,
  getDefaultMediaBaseDir,
} = require("../config/app-config");

const SOCIAL_PARTITION = "persist:social";

function sanitizeSecretInput(raw) {
  if (typeof raw !== "string") return "";
  let clean = raw.replace(/[\r\n\u200B-\u200D\uFEFF]/g, "").trim();
  if (
    (clean.startsWith('"') && clean.endsWith('"') && clean.length >= 2) ||
    (clean.startsWith("'") && clean.endsWith("'") && clean.length >= 2)
  ) {
    clean = clean.slice(1, -1).trim();
  }
  return clean;
}

function sanitizePartitionId(rawId) {
  const clean = String(rawId || "")
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 48);
  return clean || "default";
}

function getPartitionForPlatform(platformId, activeAccountId = null) {
  const key = String(platformId || "").toLowerCase();
  if (key === "youtube" || key === "gemini") {
    return activeAccountId ? `persist:google_${sanitizePartitionId(activeAccountId)}` : "persist:google_default";
  }
  if (key === "tiktok" || key === "facebook" || key === "messenger" || key === "discord") {
    return SOCIAL_PARTITION;
  }
  return SOCIAL_PARTITION;
}

function createEmptyCollectionsMap() {
  const map = {};
  for (const col of SYNC_COLLECTIONS) {
    map[col] = {};
  }
  return map;
}

function defaultAppSettings() {
  return {
    googleClientIdOverride: "",
    googleClientSecretOverride: "",
    aiMode: "fast",
    chatBrainMode: "auto",
    aiModelFast: AI_MODELS.fast,
    aiModelDeep: AI_MODELS.deep,
    adblockEnabled: true,
    hideFacebookSponsored: true,
    cleanDiscordPromo: true,
    wakeWordEnabled: false,
    autoStartWindows: false,
    autoSleepTabs: true,
    lightMode: false,
    autoUpdateEnabled: false,
    aiComputeMode: "auto",
    ollamaUrl: "http://127.0.0.1:11434",
    ollamaThreads: "auto",
    routerModelName: "pineplay-router-v07-lowvram",
    brainModelName: "pineplay-brain-8b",
    allowedWorkspaces: [],
    cloudSyncEnabled: false,
    cloudBridgeUrl: "",
    mobilePairingEnabled: false,
    mediaBaseDir: getDefaultMediaBaseDir(),
    whisperBinaryPath: "",
    whisperModelPath: "",
    encryptedPersonalGeminiKey: "",
    encryptedGoogleClientSecret: "",
    downloadsIndex: [],
  };
}

class AccountStore {
  constructor(options = {}) {
    this.storageFile = options.storageFile || null;
    this.secretProvider = options.secretProvider || null;
    this.volatileSecrets = new Map();
    this.state = {
      accounts: [],
      activeAccountId: null,
      accountBuckets: {},
      settings: defaultAppSettings(),
    };
    this.load();
  }

  canEncryptSecrets() {
    return Boolean(
      this.secretProvider &&
        typeof this.secretProvider.isEncryptionAvailable === "function" &&
        this.secretProvider.isEncryptionAvailable()
    );
  }

  encryptSecret(secretKey, plainValue) {
    const clean = String(plainValue || "");
    if (!clean) {
      this.volatileSecrets.delete(secretKey);
      return "";
    }
    if (this.canEncryptSecrets()) {
      const buf = this.secretProvider.encryptString(clean);
      return `enc:${Buffer.from(buf).toString("base64")}`;
    }
    this.volatileSecrets.set(secretKey, clean);
    return "";
  }

  decryptSecret(secretKey, storedValue) {
    const raw = String(storedValue || "");
    if (raw.startsWith("enc:") && this.canEncryptSecrets()) {
      try {
        const buf = Buffer.from(raw.slice(4), "base64");
        return this.secretProvider.decryptString(buf);
      } catch {
        return "";
      }
    }
    return this.volatileSecrets.get(secretKey) || "";
  }

  load() {
    if (!this.storageFile || !fs.existsSync(this.storageFile)) {
      return;
    }
    try {
      const raw = JSON.parse(fs.readFileSync(this.storageFile, "utf8"));
      if (Array.isArray(raw.accounts)) {
        this.state.accounts = raw.accounts;
      }
      if (typeof raw.activeAccountId === "string" || raw.activeAccountId === null) {
        this.state.activeAccountId = raw.activeAccountId;
      }
      if (raw.accountBuckets && typeof raw.accountBuckets === "object") {
        this.state.accountBuckets = raw.accountBuckets;
      }
      if (raw.settings && typeof raw.settings === "object") {
        this.state.settings = { ...defaultAppSettings(), ...raw.settings };
      }
    } catch {
      // Keep clean default state if file is unreadable
    }
  }

  save() {
    if (!this.storageFile) {
      return;
    }
    fs.mkdirSync(path.dirname(this.storageFile), { recursive: true });
    fs.writeFileSync(this.storageFile, JSON.stringify(this.state, null, 2), "utf8");
  }

  ensureBucket(accountId) {
    const key = accountId || "guest";
    if (!this.state.accountBuckets[key]) {
      this.state.accountBuckets[key] = {
        collections: createEmptyCollectionsMap(),
        pendingOutbox: [],
        lastSyncAt: "",
        aiCache: {},
      };
    }
    const bucket = this.state.accountBuckets[key];
    for (const col of SYNC_COLLECTIONS) {
      if (!bucket.collections[col]) {
        bucket.collections[col] = {};
      }
    }
    if (!Array.isArray(bucket.pendingOutbox)) {
      bucket.pendingOutbox = [];
    }
    if (!bucket.aiCache || typeof bucket.aiCache !== "object") {
      bucket.aiCache = {};
    }
    return bucket;
  }

  listAccounts() {
    return this.state.accounts.map((acc, index) => ({
      id: acc.id,
      email: acc.email,
      name: acc.name || acc.email,
      picture: acc.picture || "",
      shortTag: `G${index + 1}`,
      expiresAt: acc.expiresAt || "",
      isActive: acc.id === this.state.activeAccountId,
      partition: getPartitionForPlatform("youtube", acc.id),
    }));
  }

  getActiveAccount() {
    if (!this.state.activeAccountId) {
      return null;
    }
    const idx = this.state.accounts.findIndex((item) => item.id === this.state.activeAccountId);
    if (idx < 0) {
      return null;
    }
    const acc = this.state.accounts[idx];
    return {
      ...acc,
      shortTag: `G${idx + 1}`,
      partition: getPartitionForPlatform("youtube", acc.id),
    };
  }

  getActiveShortTag() {
    const active = this.getActiveAccount();
    return active ? active.shortTag : "G0";
  }

  getActiveSessionToken() {
    const active = this.getActiveAccount();
    if (!active) {
      return "";
    }
    return this.decryptSecret(`session:${active.id}`, active.encryptedSessionToken);
  }

  upsertAccount({ user, sessionToken, expiresAt }) {
    if (!user || !user.id || !user.email) {
      throw new Error("Invalid Google user profile");
    }
    const encrypted = this.encryptSecret(`session:${user.id}`, sessionToken || "");
    const existingIdx = this.state.accounts.findIndex(
      (item) => item.id === user.id || item.email.toLowerCase() === String(user.email).toLowerCase()
    );
    const entry = {
      id: user.id,
      email: String(user.email).toLowerCase(),
      name: user.name || "",
      picture: user.picture || "",
      expiresAt: expiresAt || "",
      encryptedSessionToken: encrypted,
      addedAt: existingIdx >= 0 ? this.state.accounts[existingIdx].addedAt : new Date().toISOString(),
    };
    if (existingIdx >= 0) {
      this.state.accounts[existingIdx] = entry;
    } else {
      this.state.accounts.push(entry);
    }
    this.state.activeAccountId = entry.id;
    this.ensureBucket(entry.id);
    this.save();
    return this.getActiveAccount();
  }

  switchAccount(accountIdOrQuery) {
    const q = String(accountIdOrQuery || "").trim().toLowerCase();
    let target = this.state.accounts.find((a) => a.id.toLowerCase() === q || a.email.toLowerCase() === q);
    if (!target) {
      const gMatch = q.match(/^(?:g|tai\s*khoan|tài\s*khoản)?\s*(\d+)$/i);
      if (gMatch) {
        const index = Number(gMatch[1]) - 1;
        if (index >= 0 && index < this.state.accounts.length) {
          target = this.state.accounts[index];
        }
      }
    }
    if (!target) {
      const byName = this.state.accounts.find((a) => (a.name || "").toLowerCase().includes(q));
      if (byName) target = byName;
    }
    if (!target) {
      return null;
    }
    this.state.activeAccountId = target.id;
    this.ensureBucket(target.id);
    this.save();
    return this.getActiveAccount();
  }

  removeAccount(accountId) {
    const targetId = accountId || this.state.activeAccountId;
    if (!targetId) {
      return null;
    }
    this.state.accounts = this.state.accounts.filter((a) => a.id !== targetId);
    delete this.state.accountBuckets[targetId];
    this.volatileSecrets.delete(`session:${targetId}`);
    if (this.state.activeAccountId === targetId) {
      this.state.activeAccountId = this.state.accounts.length > 0 ? this.state.accounts[0].id : null;
    }
    this.save();
    return this.getActiveAccount();
  }

  setPersonalGeminiKey(rawKey) {
    this.state.settings.encryptedPersonalGeminiKey = this.encryptSecret("gemini_personal_key", rawKey || "");
    this.save();
  }

  getPersonalGeminiKey() {
    return this.decryptSecret("gemini_personal_key", this.state.settings.encryptedPersonalGeminiKey);
  }

  hasPersonalGeminiKey() {
    return Boolean(this.getPersonalGeminiKey());
  }

  getEffectiveGoogleClientId() {
    const override = String(this.state.settings.googleClientIdOverride || "").trim();
    return override || GOOGLE_DESKTOP_CLIENT_ID;
  }

  hasCustomGoogleClientId() {
    const override = String(this.state.settings.googleClientIdOverride || "").trim();
    return Boolean(override && override !== GOOGLE_DESKTOP_CLIENT_ID);
  }

  setGoogleClientSecret(rawSecret) {
    const clean = sanitizeSecretInput(String(rawSecret || ""));
    delete this.state.settings.googleClientSecretOverride;
    if (!clean) {
      this.volatileSecrets.delete("google_client_secret");
      this.state.settings.encryptedGoogleClientSecret = "";
      this.save();
      return { cleared: true, secretLength: 0 };
    }
    const stored = this.encryptSecret("google_client_secret", clean);
    this.state.settings.encryptedGoogleClientSecret = stored;
    if (stored) {
      const verified = this.decryptSecret("google_client_secret", stored);
      if (verified !== clean) {
        this.state.settings.encryptedGoogleClientSecret = "";
        this.volatileSecrets.set("google_client_secret", clean);
      }
    }
    this.save();
    return { cleared: false, secretLength: clean.length };
  }

  getEffectiveGoogleClientSecret() {
    const encrypted = this.decryptSecret(
      "google_client_secret",
      this.state.settings.encryptedGoogleClientSecret
    );
    if (encrypted) {
      return sanitizeSecretInput(encrypted);
    }
    return sanitizeSecretInput(String(this.state.settings.googleClientSecretOverride || ""));
  }

  updateSettings(patch = {}) {
    const safePatch = { ...patch };
    delete safePatch.encryptedPersonalGeminiKey;
    delete safePatch.encryptedGoogleClientSecret;
    if (typeof safePatch.googleClientSecretOverride === "string") {
      this.state.settings.encryptedGoogleClientSecret = this.encryptSecret(
        "google_client_secret",
        safePatch.googleClientSecretOverride.trim()
      );
      delete safePatch.googleClientSecretOverride;
    }
    this.state.settings = { ...this.state.settings, ...safePatch };
    this.save();
    return this.getPublicSettings();
  }

  getPublicSettings() {
    const {
      encryptedPersonalGeminiKey,
      encryptedGoogleClientSecret,
      googleClientSecretOverride,
      ...rest
    } = this.state.settings;
    return {
      ...rest,
      hasPersonalGeminiKey: Boolean(this.getPersonalGeminiKey()),
      hasGoogleClientSecret: Boolean(this.getEffectiveGoogleClientSecret()),
      hasCustomGoogleClientId: this.hasCustomGoogleClientId(),
      effectiveGoogleClientId: this.getEffectiveGoogleClientId(),
    };
  }

  putLocalSyncItem(collection, itemId, payload, options = {}) {
    if (!SYNC_COLLECTIONS.includes(collection)) {
      throw new Error(`Unsupported sync collection: ${collection}`);
    }
    const cleanId = String(itemId || "").trim();
    if (!cleanId) {
      throw new Error("Missing itemId");
    }
    const accountId = options.accountId !== undefined ? options.accountId : this.state.activeAccountId;
    const bucket = this.ensureBucket(accountId);
    const updatedAt = options.updatedAt || new Date().toISOString();
    const deleted = Boolean(options.deleted);
    const record = {
      collection,
      item_id: cleanId,
      payload: deleted ? {} : payload || {},
      updated_at: updatedAt,
      deleted,
    };
    const existing = bucket.collections[collection][cleanId];
    if (!existing || updatedAt >= existing.updated_at) {
      bucket.collections[collection][cleanId] = record;
    }
    if (options.queueOutbox !== false && accountId) {
      bucket.pendingOutbox = bucket.pendingOutbox.filter(
        (entry) => !(entry.collection === collection && entry.item_id === cleanId)
      );
      bucket.pendingOutbox.push(record);
    }
    this.save();
    return record;
  }

  applyRemoteSyncItems(items = [], serverTime = "", accountId = this.state.activeAccountId) {
    const bucket = this.ensureBucket(accountId);
    let applied = 0;
    for (const item of items) {
      if (!item || !SYNC_COLLECTIONS.includes(item.collection) || !item.item_id) {
        continue;
      }
      const existing = bucket.collections[item.collection][item.item_id];
      const remoteTs = String(item.updated_at || "");
      const localTs = existing ? String(existing.updated_at || "") : "";
      if (!existing || remoteTs > localTs || (remoteTs === localTs && Boolean(item.deleted) >= Boolean(existing.deleted))) {
        bucket.collections[item.collection][item.item_id] = {
          collection: item.collection,
          item_id: item.item_id,
          payload: item.deleted ? {} : item.payload || {},
          updated_at: remoteTs,
          deleted: Boolean(item.deleted),
        };
        applied += 1;
      }
    }
    if (serverTime) {
      bucket.lastSyncAt = serverTime;
    }
    this.save();
    return applied;
  }

  getCollectionItems(collection, accountId = this.state.activeAccountId) {
    const bucket = this.ensureBucket(accountId);
    const entries = Object.values(bucket.collections[collection] || {});
    return entries
      .filter((item) => !item.deleted)
      .sort((a, b) => String(b.updated_at).localeCompare(String(a.updated_at)));
  }

  clearPendingOutbox(syncedKeys = [], accountId = this.state.activeAccountId) {
    const bucket = this.ensureBucket(accountId);
    const keySet = new Set(syncedKeys.map((k) => `${k.collection}::${k.item_id}::${k.updated_at}`));
    bucket.pendingOutbox = bucket.pendingOutbox.filter(
      (entry) => !keySet.has(`${entry.collection}::${entry.item_id}::${entry.updated_at}`)
    );
    this.save();
  }
}

module.exports = {
  SOCIAL_PARTITION,
  AccountStore,
  sanitizePartitionId,
  getPartitionForPlatform,
  defaultAppSettings,
};
