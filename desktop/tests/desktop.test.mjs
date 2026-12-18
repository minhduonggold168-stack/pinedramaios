import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const require = createRequire(import.meta.url);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DESKTOP_ROOT = path.resolve(__dirname, "..");
const SRC_ROOT = path.join(DESKTOP_ROOT, "src");
const RENDERER_ROOT = path.join(SRC_ROOT, "renderer");

const { shouldBlockRequest, buildPlatformCosmeticCss } = require(path.join(SRC_ROOT, "adblock", "rules.js"));
const { parseLocalCommand, detectSafetyBlock } = require(path.join(SRC_ROOT, "ai", "command-parser.js"));
const { AccountStore, SOCIAL_PARTITION, getPartitionForPlatform } = require(path.join(
  SRC_ROOT,
  "main",
  "account-manager.js"
));
const { StudioEngine } = require(path.join(SRC_ROOT, "main", "studio-engine.js"));
const { detectPlatformFromUrl, extractYouTubeVideoId } = require(path.join(
  SRC_ROOT,
  "main",
  "downloader.js"
));
const {
  appendStartupLog,
  readGpuCompatState,
  writeGpuCompatState,
  shouldDisableHardwareAcceleration,
  recordGpuCrashAndShouldRelaunch,
} = require(path.join(SRC_ROOT, "main", "startup-guard.js"));
const { GOOGLE_DESKTOP_CLIENT_ID } = require(path.join(SRC_ROOT, "config", "app-config.js"));
const { AuthSyncService } = require(path.join(SRC_ROOT, "main", "auth-sync.js"));
const {
  AppUpdaterController,
  formatFriendlyUpdateError,
  PORTABLE_DOWNLOAD_URL,
  RELEASES_LATEST_URL,
  INITIAL_CHECK_DELAY_MS,
  PERIODIC_CHECK_INTERVAL_MS,
} = require(path.join(SRC_ROOT, "main", "updater.js"));

function walkFiles(dir, extFilter) {
  const out = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      out.push(...walkFiles(full, extFilter));
    } else if (!extFilter || extFilter.test(entry.name)) {
      out.push(full);
    }
  }
  return out;
}

test("all desktop JS files parse with valid syntax", () => {
  const jsFiles = walkFiles(SRC_ROOT, /\.js$/);
  assert.ok(jsFiles.length >= 10);
  for (const filePath of jsFiles) {
    const code = fs.readFileSync(filePath, "utf8");
    const wrapped = `(function (exports, require, module, __filename, __dirname) {\n${code}\n})`;
    assert.doesNotThrow(() => new vm.Script(wrapped, { filename: filePath }));
  }
});

test("adblock rules protect essential platform domains and block ad/telemetry servers", () => {
  const essentialUrls = [
    "https://www.tiktok.com/foryou",
    "https://v16.tiktokcdn.com/video/123.mp4",
    "https://s20.tiktokv.com/aweme/v1/feed/",
    "https://lf16-tiktok-common.byteoversea.com/obj/asset.js",
    "https://sf16-scmcdn-va.ibytedtos.com/style.css",
    "https://sf16-website-login.neutral.ttwstatic.com/app.js",
    "https://musical.ly/",
    "https://www.facebook.com/home.php",
    "https://static.xx.fbcdn.net/rsrc.php/app.js",
    "https://upload.fbsbx.com/file",
    "https://www.messenger.com/t/12345",
    "https://discord.com/api/v9/channels/123/messages",
    "https://cdn.discordapp.com/attachments/1/2/a.png",
    "https://media.discordapp.net/attachments/1/2/b.png",
    "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
    "https://rr1---sn-abc.googlevideo.com/videoplayback?expire=1",
    "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg",
    "https://yt3.ggpht.com/ytc/avatar.jpg",
    "https://accounts.google.com/o/oauth2/v2/auth",
    "https://oauth2.googleapis.com/token",
    "https://gemini.google.com/app",
  ];
  for (const url of essentialUrls) {
    const res = shouldBlockRequest(url, { adblockEnabled: true, cleanDiscordPromo: true });
    assert.equal(res.block, false, `Essential domain wrongly blocked: ${url} (${res.reason})`);
  }

  const adUrls = [
    "https://googleads.g.doubleclick.net/pagead/viewthroughconversion/",
    "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js",
    "https://adservice.google.com/adsid/integrator.js",
    "https://cdn.taboola.com/libtrc/impl.js",
    "https://www.youtube.com/pagead/interaction/?ai=1",
    "https://www.youtube.com/api/stats/ads?v=123",
  ];
  for (const url of adUrls) {
    const res = shouldBlockRequest(url, { adblockEnabled: true });
    assert.equal(res.block, true, `Ad URL should be blocked: ${url}`);
  }

  // Discord science telemetry toggle
  assert.equal(
    shouldBlockRequest("https://discord.com/api/v9/science", { adblockEnabled: true, cleanDiscordPromo: true }).block,
    true
  );
  assert.equal(
    shouldBlockRequest("https://discord.com/api/v9/science", { adblockEnabled: true, cleanDiscordPromo: false }).block,
    false
  );

  // Disabled global toggle allows all
  assert.equal(
    shouldBlockRequest("https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js", { adblockEnabled: false }).block,
    false
  );

  assert.ok(buildPlatformCosmeticCss("youtube", { adblockEnabled: true }).includes("#masthead-ad"));
  assert.ok(buildPlatformCosmeticCss("tiktok", { adblockEnabled: true }).includes("bottom-get-app-banner"));
});

test("local voice command parser and hard safety boundary", () => {
  const rMess = parseLocalCommand("hãy cho tôi xem bạn tôi nhắn gì", "youtube");
  assert.equal(rMess.tool, "openPlatform");
  assert.equal(rMess.args.platform, "messenger");
  assert.equal(rMess.args.readUnread, true);

  const rCheckMess = parseLocalCommand("check mess", "youtube");
  assert.equal(rCheckMess.tool, "openPlatform");
  assert.equal(rCheckMess.args.platform, "messenger");

  const rDiscord = parseLocalCommand("qua discord", "youtube");
  assert.equal(rDiscord.tool, "openPlatform");
  assert.equal(rDiscord.args.platform, "discord");

  const rSearchAll = parseLocalCommand("tìm review máy ảnh trên tất cả nền tảng", "youtube");
  assert.equal(rSearchAll.tool, "multiSearch");
  assert.equal(rSearchAll.args.query, "review máy ảnh");
  assert.deepEqual(rSearchAll.args.platforms, ["youtube", "tiktok", "facebook", "discord", "local"]);

  const rSum = parseLocalCommand("tóm tắt cho tôi bài viết này trên Facebook", "facebook");
  assert.equal(rSum.tool, "summarizeActiveContent");
  assert.equal(rSum.args.targetPlatform, "facebook");

  assert.equal(parseLocalCommand("tải video này không logo").tool, "downloadCurrentVideo");
  assert.equal(parseLocalCommand("bật cửa sổ nổi").tool, "togglePiP");
  assert.equal(parseLocalCommand("bật chế độ nhẹ").tool, "toggleLightMode");
  assert.equal(parseLocalCommand("đổi tài khoản 2").args.target, "2");

  // Hard safety boundary tests
  const blkMsg = detectSafetyBlock("gửi tin nhắn cho Minh nói tối nay họp");
  assert.equal(blkMsg.blockedBySafety, true);
  assert.equal(blkMsg.blockedAction, "sendMessage");

  const blkPost = detectSafetyBlock("tự động đăng bài này lên Facebook");
  assert.equal(blkPost.blockedBySafety, true);
  assert.equal(blkPost.blockedAction, "postContent");

  const blkDel = detectSafetyBlock("xóa toàn bộ dữ liệu tài khoản");
  assert.equal(blkDel.blockedBySafety, true);
  assert.equal(blkDel.blockedAction, "deleteData");
});

test("multi-account Google partitions, encryption, and social partition isolation", () => {
  assert.equal(getPartitionForPlatform("tiktok", "u_1"), SOCIAL_PARTITION);
  assert.equal(getPartitionForPlatform("facebook", "u_2"), SOCIAL_PARTITION);
  assert.equal(getPartitionForPlatform("messenger", "u_1"), SOCIAL_PARTITION);
  assert.equal(getPartitionForPlatform("discord", "u_2"), SOCIAL_PARTITION);
  assert.notEqual(getPartitionForPlatform("youtube", "u_1"), getPartitionForPlatform("youtube", "u_2"));
  assert.notEqual(getPartitionForPlatform("gemini", "u_1"), getPartitionForPlatform("gemini", "u_2"));

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-acc-"));
  const storageFile = path.join(tmpDir, "state.json");
  const fakeSafeStorage = {
    isEncryptionAvailable: () => true,
    encryptString: (str) => Buffer.from(`ENC(${str})`, "utf8"),
    decryptString: (buf) => {
      const s = buf.toString("utf8");
      return s.startsWith("ENC(") && s.endsWith(")") ? s.slice(4, -1) : s;
    },
  };

  try {
    const store = new AccountStore({ storageFile, secretProvider: fakeSafeStorage });
    store.upsertAccount({
      user: { id: "u_one", email: "one@gmail.com", name: "KenH 1" },
      sessionToken: "secret-session-token-user-1",
      expiresAt: "2027-03-01T00:00:00Z",
    });
    store.upsertAccount({
      user: { id: "u_two", email: "two@gmail.com", name: "KenH 2" },
      sessionToken: "secret-session-token-user-2",
      expiresAt: "2027-03-01T00:00:00Z",
    });
    store.setPersonalGeminiKey("personal-gemini-key-demo");

    // Raw tokens must NOT appear in plaintext in state file
    const diskText = fs.readFileSync(storageFile, "utf8");
    assert.equal(diskText.includes("secret-session-token-user-1"), false);
    assert.equal(diskText.includes("secret-session-token-user-2"), false);
    assert.equal(diskText.includes("personal-gemini-key-demo"), false);

    // Reload from disk verifies decryption and per-account sync isolation
    const reloaded = new AccountStore({ storageFile, secretProvider: fakeSafeStorage });
    assert.equal(reloaded.getActiveSessionToken(), "secret-session-token-user-2");
    assert.equal(reloaded.getPersonalGeminiKey(), "personal-gemini-key-demo");

    reloaded.switchAccount("G1");
    assert.equal(reloaded.getActiveAccount().email, "one@gmail.com");
    assert.equal(reloaded.getActiveSessionToken(), "secret-session-token-user-1");

    reloaded.putLocalSyncItem("ideas", "id-a", { note: "KenH 1 idea" });
    reloaded.switchAccount("u_two");
    assert.equal(reloaded.getCollectionItems("ideas").length, 0);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("studio FFmpeg filter builder and downloader URL parsers", () => {
  const store = new AccountStore({});
  const engine = new StudioEngine(store);
  const { filterComplex, outputLabel } = engine.buildExportFilterComplex(
    {
      aspectMode: "vertical_split",
      focusX: 0.65,
      blurMasks: [{ x: 0.1, y: 0.7, w: 0.4, h: 0.12, startSec: 2, endSec: 8, strength: 16 }],
      logoPosition: "bottom-right",
      logoOpacity: 0.8,
    },
    1080,
    1920,
    true
  );
  assert.ok(filterComplex.includes("vstack=inputs=2"));
  assert.ok(filterComplex.includes("boxblur=16:2"));
  assert.ok(filterComplex.includes("between(t,2.00,8.00)"));
  assert.equal(outputLabel, "v_out");

  assert.equal(detectPlatformFromUrl("https://www.youtube.com/shorts/abc12345"), "youtube");
  assert.equal(detectPlatformFromUrl("https://www.tiktok.com/@creator/video/7123456"), "tiktok");
  assert.equal(detectPlatformFromUrl("https://www.facebook.com/reel/987654"), "facebook");
  assert.equal(extractYouTubeVideoId("https://youtu.be/dQw4w9WgXcQ?t=42"), "dQw4w9WgXcQ");
});

test("renderer UI contains zero forbidden technical jargon", () => {
  const uiFiles = walkFiles(RENDERER_ROOT, /\.(html|js|css)$/i);
  const forbiddenPatterns = [
    /\belectron\b/i,
    /\bchromium\b/i,
    /\bwebcontentsview\b/i,
    /\bpartition\b/i,
    /\bcookies?\b/i,
    /\bhash\s*rule\b/i,
    /\bcloudflared\b/i,
    /\btrycloudflare\b/i,
    /\bnetworkextension\b/i,
    /\bpacket\s*tunnel\b/i,
    /\bapi\b/i,
    /\ballowlist\b/i,
    /\bsafestorage\b/i,
  ];
  for (const filePath of uiFiles) {
    const content = fs.readFileSync(filePath, "utf8");
    for (const pat of forbiddenPatterns) {
      assert.equal(
        pat.test(content),
        false,
        `Forbidden technical term (${pat}) found in renderer file ${path.basename(filePath)}`
      );
    }
  }
});

test("desktop and bridge contain no hardcoded secrets or Admin tokens", () => {
  const allFiles = [
    ...walkFiles(SRC_ROOT, /\.(js|html)$/i),
    path.resolve(DESKTOP_ROOT, "..", "bridge", "worker.js"),
  ];
  for (const filePath of allFiles) {
    const content = fs.readFileSync(filePath, "utf8");
    assert.equal(/AIza[0-9A-Za-z\-_]{20,}/.test(content), false, `Potential Google key in ${filePath}`);
    assert.equal(/GOCSPX-[0-9A-Za-z\-_]{10,}/.test(content), false, `Potential OAuth secret in ${filePath}`);
    assert.equal(/ADMIN_TOKEN/.test(content), false, `Deprecated ADMIN_TOKEN found in ${filePath}`);
  }
});

test("startup-guard logging, GPU compat fallback, and main.js BrowserWindow regression checks", () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-guard-"));
  const logFile = path.join(tmpDir, "startup.log");
  const compatFile = path.join(tmpDir, "gpu-compat.json");

  try {
    assert.equal(appendStartupLog(logFile, "INFO", "boot ok", { v: 1 }), true);
    assert.ok(fs.readFileSync(logFile, "utf8").includes("boot ok"));

    const defState = readGpuCompatState(compatFile);
    assert.equal(defState.disableHardwareAcceleration, false);
    assert.equal(shouldDisableHardwareAcceleration(defState, [], {}), false);
    assert.equal(shouldDisableHardwareAcceleration(defState, ["--disable-gpu"], {}), true);
    assert.equal(shouldDisableHardwareAcceleration(defState, [], { PINEPLAY_SOFTWARE_GPU: "1" }), true);

    // First GPU crash flips disableHardwareAcceleration=true and triggers 1 relaunch
    const firstCrash = recordGpuCrashAndShouldRelaunch(compatFile, 100000, "crashed");
    assert.equal(firstCrash.shouldRelaunch, true);
    assert.equal(firstCrash.state.disableHardwareAcceleration, true);
    assert.equal(shouldDisableHardwareAcceleration(firstCrash.state, [], {}), true);

    // Immediate repeated crash within cooldown must NOT relaunch infinitely
    const secondCrash = recordGpuCrashAndShouldRelaunch(compatFile, 105000, "crashed-again");
    assert.equal(secondCrash.shouldRelaunch, false);

    // Resetting compat manually restores hardware acceleration preference
    writeGpuCompatState(compatFile, { disableHardwareAcceleration: false });
    assert.equal(readGpuCompatState(compatFile).disableHardwareAcceleration, false);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }

  // Ensure main.js uses BrowserWindow for the shell (not BaseWindow without ready-to-show)
  const mainJs = fs.readFileSync(path.join(SRC_ROOT, "main", "main.js"), "utf8");
  assert.equal(/mainWindow\s*=\s*new\s+BaseWindow\b/.test(mainJs), false);
  assert.match(mainJs, /mainWindow\s*=\s*new\s+BrowserWindow\(/);
  assert.match(mainJs, /did-fail-load/);
  assert.match(mainJs, /render-process-gone/);
  assert.match(mainJs, /openDevTools/);
  assert.match(mainJs, /disableHardwareAcceleration/);
  assert.match(mainJs, /quitCleanly/);
  assert.match(mainJs, /drawerOpenOnBoot/);
});

test("one-click NSIS packaging, auto-updater, Worker exchange, and Settings/UI polish checks", () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(DESKTOP_ROOT, "package.json"), "utf8"));
  assert.equal(pkg.version, "1.0.4");
  assert.equal(
    GOOGLE_DESKTOP_CLIENT_ID,
    "741435256696-0mjedr8usr00cfjrf97ee87t3le3llrs.apps.googleusercontent.com"
  );
  assert.equal(pkg.build.win.verifyUpdateCodeSignature, false);
  assert.equal(pkg.build.nsis.oneClick, true);
  assert.equal(pkg.build.nsis.perMachine, false);
  assert.equal(pkg.build.nsis.allowToChangeInstallationDirectory, false);
  assert.equal(pkg.build.nsis.deleteAppDataOnUninstall, false);
  assert.equal(pkg.build.nsis.differentialPackage, false);
  assert.ok(pkg.dependencies["electron-updater"]);
  assert.ok(Array.isArray(pkg.build.publish) && pkg.build.publish[0].provider === "github");

  const indexHtml = fs.readFileSync(path.join(RENDERER_ROOT, "index.html"), "utf8");
  assert.match(indexHtml, /<details id="advancedSettingsDetails" class="card advanced-details">/);
  assert.equal(/<details id="advancedSettingsDetails"[^>]*\bopen\b/.test(indexHtml), false);
  assert.match(indexHtml, /<div id="drawerEmptyState"/);
  assert.match(indexHtml, /id="drawerResultText"[^>]*spellcheck="false"/);
  assert.match(indexHtml, /id="updateBanner"/);
  assert.match(indexHtml, /id="setAutoUpdate"/);
  assert.match(indexHtml, /id="updateStatusText"/);

  const stylesCss = fs.readFileSync(path.join(RENDERER_ROOT, "styles.css"), "utf8");
  assert.match(stylesCss, /::-webkit-scrollbar-thumb/);
  assert.match(stylesCss, /white-space:\s*nowrap/);
  assert.match(stylesCss, /visibility:\s*hidden/);

  const geminiJs = fs.readFileSync(path.join(SRC_ROOT, "ai", "gemini-client.js"), "utf8");
  assert.match(geminiJs, /rateLimited:\s*true/);
  assert.match(geminiJs, /needsSetup:\s*true/);

  const authSyncJs = fs.readFileSync(path.join(SRC_ROOT, "main", "auth-sync.js"), "utf8");
  assert.match(authSyncJs, /\/auth\/google\/exchange/);
});

test("AuthSyncService uses Worker exchange without local secret and blocks custom client ID missing secret before OAuth", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-auth-"));
  const storageFile = path.join(tmpDir, "state.json");
  const fakeSafeStorage = {
    isEncryptionAvailable: () => true,
    encryptString: (str) => Buffer.from(`ENC(${str})`, "utf8"),
    decryptString: (buf) => {
      const s = buf.toString("utf8");
      return s.startsWith("ENC(") && s.endsWith(")") ? s.slice(4, -1) : s;
    },
  };

  try {
    const store = new AccountStore({ storageFile, secretProvider: fakeSafeStorage });

    // 1. Default built-in Client ID exchanges via Worker /auth/google/exchange with NO local secret
    let seenExchangeUrl = "";
    const authSvc = new AuthSyncService(store, {
      oauthPopupRunner: async () => ({ code: "oauth-code-1", redirectUri: "http://127.0.0.1:44444/callback" }),
      fetchImpl: async (url) => {
        const target = String(url);
        if (target.endsWith("/auth/google/exchange")) {
          seenExchangeUrl = target;
          return new Response(
            JSON.stringify({
              session_token: "sess-tok-1234567890",
              expires_at: "2027-03-01T00:00:00Z",
              user: { id: "u_default", email: "user@gmail.com", name: "User" },
            }),
            { status: 200, headers: { "Content-Type": "application/json" } }
          );
        }
        return new Response(JSON.stringify({ server_time: "2026-12-18T10:00:00Z", items: [] }), { status: 200 });
      },
    });
    const signedIn = await authSvc.startGoogleSignIn();
    assert.equal(seenExchangeUrl, "https://pineplay-bridge.minhduonggold168.workers.dev/auth/google/exchange");
    assert.equal(signedIn.email, "user@gmail.com");

    // 2. Custom local Client ID without local secret MUST reject BEFORE opening OAuth popup
    let popupOpened = false;
    store.updateSettings({ googleClientIdOverride: "9999-custom.apps.googleusercontent.com" });
    const customAuthSvc = new AuthSyncService(store, {
      oauthPopupRunner: async () => {
        popupOpened = true;
        return { code: "should-not-run", redirectUri: "http://127.0.0.1:1/callback" };
      },
    });
    await assert.rejects(() => customAuthSvc.startGoogleSignIn(), /Mã phụ trợ Google/i);
    assert.equal(popupOpened, false);

    // 3. Saving googleClientSecret encrypts cleanly on disk and trims quotes/newlines; saving empty clears disk & memory
    store.setGoogleClientSecret('  "custom-secret-demo-value" \n');
    const diskText = fs.readFileSync(storageFile, "utf8");
    assert.equal(diskText.includes("custom-secret-demo-value"), false);
    assert.equal(store.getEffectiveGoogleClientSecret(), "custom-secret-demo-value");

    // Custom Client ID error MUST mask secret and report source=local + secretLength
    const customFailAuth = new AuthSyncService(store, {
      oauthPopupRunner: async () => ({ code: "c2", redirectUri: "http://127.0.0.1:44445/callback" }),
      fetchImpl: async () =>
        new Response(
          JSON.stringify({
            error: "invalid_client",
            error_description: "The provided client secret is invalid.",
          }),
          { status: 401, headers: { "Content-Type": "application/json" } }
        ),
    });
    let thrownCustomMsg = "";
    try {
      await customFailAuth.startGoogleSignIn();
    } catch (e) {
      thrownCustomMsg = e.message;
    }
    assert.match(thrownCustomMsg, /source=local/);
    assert.match(thrownCustomMsg, new RegExp(`secretLength=${"custom-secret-demo-value".length}\\b`));
    assert.match(thrownCustomMsg, /invalid_client/);
    assert.equal(thrownCustomMsg.includes("custom-secret-demo-value"), false);

    // Clearing local secret removes both disk encrypted value and volatile secret
    const clearInfo = store.setGoogleClientSecret("   ");
    assert.equal(clearInfo.cleared, true);
    assert.equal(store.getEffectiveGoogleClientSecret(), "");

    // Default Client ID ALWAYS uses Worker exchange (never falls back to stale local secret) and reports cloudflare source
    store.updateSettings({ googleClientIdOverride: "" });
    store.setGoogleClientSecret("stale-local-secret-should-be-ignored");
    let hitDirectGoogleToken = false;
    const defaultFailAuth = new AuthSyncService(store, {
      oauthPopupRunner: async () => ({ code: "c3", redirectUri: "http://127.0.0.1:44446/callback" }),
      fetchImpl: async (url) => {
        if (String(url).includes("oauth2.googleapis.com")) {
          hitDirectGoogleToken = true;
        }
        return new Response(
          JSON.stringify({
            error: "[source=cloudflare, secretLength=0] invalid_request: client_secret is missing.",
            source: "cloudflare",
            secretLength: 0,
          }),
          { status: 500, headers: { "Content-Type": "application/json" } }
        );
      },
    });
    await assert.rejects(() => defaultFailAuth.startGoogleSignIn(), /source=cloudflare/);
    assert.equal(hitDirectGoogleToken, false);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

function createMockAutoUpdater() {
  const emitter = new EventEmitter();
  emitter.autoDownload = true;
  emitter.autoInstallOnAppQuit = true;
  emitter.allowPrerelease = false;
  emitter.allowDowngrade = false;
  emitter.checkCalls = 0;
  emitter.downloadCalls = 0;
  emitter.quitCalls = [];
  emitter.checkForUpdates = async () => {
    emitter.checkCalls += 1;
    return { updateInfo: { version: "1.0.3" } };
  };
  emitter.downloadUpdate = async () => {
    emitter.downloadCalls += 1;
    return ["setup.exe"];
  };
  emitter.quitAndInstall = (silent, forceRun) => {
    emitter.quitCalls.push({ silent, forceRun });
  };
  return emitter;
}

test("AppUpdaterController supports click-to-update, auto-update, Portable links, Light Mode, friendly errors, and CI guards", async () => {
  const events = [];
  const openedUrls = [];
  let cleanupCalled = 0;
  let settings = { autoUpdateEnabled: false, lightMode: false };

  const mockUpdater = createMockAutoUpdater();
  const mockShell = {
    openExternal: (url) => {
      openedUrls.push(url);
      return Promise.resolve();
    },
  };

  // 1. Click-to-update mode (autoUpdateEnabled = false)
  const ctrl = new AppUpdaterController({
    autoUpdater: mockUpdater,
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.2",
    env: {},
    isSmokeTest: false,
    getSettings: () => settings,
    onBeforeInstall: () => {
      cleanupCalled += 1;
    },
    emitEvent: (ch, data) => events.push({ ch, data }),
  });

  assert.equal(mockUpdater.autoDownload, false);
  assert.equal(mockUpdater.autoInstallOnAppQuit, false);

  await ctrl.checkForUpdates(true);
  mockUpdater.emit("update-available", { version: "1.0.3" });
  assert.equal(ctrl.getState().status, "available");
  assert.equal(ctrl.getState().availableVersion, "1.0.3");
  assert.equal(ctrl.getState().message, "Đã có bản 1.0.3");
  assert.equal(ctrl.getState().showBanner, true);
  assert.equal(mockUpdater.downloadCalls, 0);

  await ctrl.downloadUpdate({ manual: true });
  assert.equal(mockUpdater.downloadCalls, 1);
  mockUpdater.emit("download-progress", { percent: 44.6 });
  assert.equal(ctrl.getState().status, "downloading");
  assert.equal(ctrl.getState().percent, 45);
  assert.equal(ctrl.getState().message, "Đang tải 45%");
  assert.equal(ctrl.getState().showBanner, true);

  mockUpdater.emit("update-downloaded", { version: "1.0.3" });
  assert.equal(ctrl.getState().status, "downloaded");
  assert.equal(ctrl.getState().message, "Sẵn sàng cài khi khởi động lại");
  // Must NOT restart automatically without user click
  assert.equal(mockUpdater.quitCalls.length, 0);

  const installRes = ctrl.installDownloadedUpdate();
  assert.equal(installRes.ok, true);
  assert.equal(cleanupCalled, 1);
  assert.deepEqual(mockUpdater.quitCalls, [{ silent: true, forceRun: true }]);

  // 2. Auto-update ON mode (background download + autoInstallOnAppQuit)
  const autoUpdater2 = createMockAutoUpdater();
  let settings2 = { autoUpdateEnabled: true, lightMode: false };
  const autoCtrl = new AppUpdaterController({
    autoUpdater: autoUpdater2,
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.2",
    env: {},
    getSettings: () => settings2,
    emitEvent: (ch, data) => events.push({ ch, data }),
  });
  assert.equal(autoUpdater2.autoDownload, true);
  assert.equal(autoUpdater2.autoInstallOnAppQuit, true);
  autoUpdater2.emit("update-available", { version: "1.0.3" });
  assert.equal(autoCtrl.getState().showBanner, false);
  autoUpdater2.emit("download-progress", { percent: 70 });
  assert.equal(autoCtrl.getState().showBanner, false);
  autoUpdater2.emit("update-downloaded", { version: "1.0.3" });
  assert.equal(autoCtrl.getState().status, "downloaded");
  assert.equal(autoCtrl.getState().showBanner, true);
  assert.equal(autoUpdater2.autoInstallOnAppQuit, true);

  // 3. Light Mode suppresses banner overlays completely even when available or downloaded
  settings2 = { autoUpdateEnabled: false, lightMode: true };
  autoCtrl.applySettings(settings2);
  assert.equal(autoCtrl.getState().showBanner, false);
  autoUpdater2.emit("update-available", { version: "1.0.3" });
  assert.equal(autoCtrl.getState().status, "available");
  assert.equal(autoCtrl.getState().showBanner, false);

  // 4. Portable build opens external Releases link instead of quitAndInstall
  const portableUpdater = createMockAutoUpdater();
  const portableCtrl = new AppUpdaterController({
    autoUpdater: portableUpdater,
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.2",
    env: { PORTABLE_EXECUTABLE_FILE: "C:\\Downloads\\PinePlay-PC-Portable.exe" },
    getSettings: () => ({ autoUpdateEnabled: true, lightMode: false }),
  });
  assert.equal(portableCtrl.isPortable, true);
  assert.equal(portableUpdater.autoDownload, false);
  portableUpdater.emit("update-available", { version: "1.0.3" });
  assert.equal(portableCtrl.getState().showBanner, true);
  const pDl = await portableCtrl.downloadUpdate();
  assert.equal(pDl.portable, true);
  assert.equal(pDl.url, PORTABLE_DOWNLOAD_URL);
  assert.equal(openedUrls.includes(PORTABLE_DOWNLOAD_URL), true);
  assert.equal(portableUpdater.quitCalls.length, 0);
  portableCtrl.installDownloadedUpdate();
  assert.equal(portableUpdater.quitCalls.length, 0);

  // 5. Friendly Vietnamese error messages + manual fallback
  assert.match(formatFriendlyUpdateError(new Error("net::ERR_INTERNET_DISCONNECTED")), /kết nối mạng/i);
  assert.match(formatFriendlyUpdateError(new Error("HttpError: 403 rate limit exceeded")), /tạm thời/i);
  assert.match(formatFriendlyUpdateError(new Error("sha512 checksum mismatch")), /không nguyên vẹn/i);
  portableUpdater.emit("error", new Error("net::ERR_INTERNET_DISCONNECTED"));
  assert.equal(portableCtrl.getState().status, "error");
  assert.match(portableCtrl.getState().message, /kết nối mạng/i);
  const manualRes = portableCtrl.openManualDownload(false);
  assert.equal(manualRes.url, RELEASES_LATEST_URL);

  // 6. CI / smoke-test / unpackaged disables periodic auto-check timers; packaged starts 10s + 4h timers
  const fakeTimeouts = [];
  const fakeIntervals = [];
  const clearedTimeouts = [];
  const clearedIntervals = [];

  const ciCtrl = new AppUpdaterController({
    autoUpdater: createMockAutoUpdater(),
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.3",
    env: { PINEPLAY_DISABLE_AUTO_UPDATE: "1" },
    setTimeoutFn: (fn, ms) => {
      fakeTimeouts.push({ fn, ms });
      return fakeTimeouts.length;
    },
    setIntervalFn: (fn, ms) => {
      fakeIntervals.push({ fn, ms });
      return fakeIntervals.length;
    },
  });
  assert.equal(ciCtrl.startPeriodicChecks(), false);
  assert.equal(fakeTimeouts.length, 0);
  assert.equal(fakeIntervals.length, 0);

  const smokeCtrl = new AppUpdaterController({
    autoUpdater: createMockAutoUpdater(),
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.3",
    env: {},
    isSmokeTest: true,
    setTimeoutFn: (fn, ms) => {
      fakeTimeouts.push({ fn, ms });
      return 1;
    },
  });
  assert.equal(smokeCtrl.startPeriodicChecks(), false);
  assert.equal(fakeTimeouts.length, 0);

  const prodCtrl = new AppUpdaterController({
    autoUpdater: createMockAutoUpdater(),
    shell: mockShell,
    isPackaged: true,
    appVersion: "1.0.3",
    env: {},
    isSmokeTest: false,
    setTimeoutFn: (fn, ms) => {
      fakeTimeouts.push({ fn, ms });
      return 101;
    },
    clearTimeoutFn: (id) => clearedTimeouts.push(id),
    setIntervalFn: (fn, ms) => {
      fakeIntervals.push({ fn, ms });
      return 202;
    },
    clearIntervalFn: (id) => clearedIntervals.push(id),
  });
  assert.equal(prodCtrl.startPeriodicChecks(), true);
  assert.equal(fakeTimeouts.length, 1);
  assert.equal(fakeTimeouts[0].ms, INITIAL_CHECK_DELAY_MS);
  assert.equal(fakeIntervals.length, 1);
  assert.equal(fakeIntervals[0].ms, PERIODIC_CHECK_INTERVAL_MS);
  prodCtrl.stopPeriodicChecks();
  assert.deepEqual(clearedTimeouts, [101]);
  assert.deepEqual(clearedIntervals, [202]);
});



