import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DESKTOP_ROOT = path.resolve(__dirname, "..");
const SRC_ROOT = path.join(DESKTOP_ROOT, "src");
const RENDERER_ROOT = path.join(SRC_ROOT, "renderer");
const FIXTURE_PATH = path.join(__dirname, "fixtures", "router-regression.jsonl");

const {
  selectAiProfile,
  buildOllamaOptions,
  computeDynamicFreeRamFloor,
} = require(path.join(SRC_ROOT, "main", "hardware-profile.js"));
const { ModelManager } = require(path.join(SRC_ROOT, "main", "model-manager.js"));
const {
  PcExecutor,
  isSafeWorkspacePath,
  hasRedPattern,
  formatYellowConfirmDetails,
} = require(path.join(SRC_ROOT, "main", "pc-executor.js"));
const {
  canonicalizeDecision,
  normalizeEnvelope,
  enforceContractSecurity,
  runShadowTrafficCheck,
} = require(path.join(SRC_ROOT, "ai", "core-bridge.js"));
const { LocalRouter, preRoute } = require(path.join(SRC_ROOT, "ai", "local-router.js"));
const { ToolsRouter } = require(path.join(SRC_ROOT, "ai", "tools-router.js"));
const { defaultAppSettings } = require(path.join(SRC_ROOT, "main", "account-manager.js"));

test("hardware-profile classifies 4 machine specs and keeps num_thread auto omitted", () => {
  const modelsRouterOnly = ["pineplay-router-v07-lowvram"];
  const modelsDual = ["pineplay-router-v07-lowvram", "pineplay-brain-8b"];

  // 1. 6GB / no GPU -> cloud_only
  const p6 = selectAiProfile(
    { platform: "win32", logicalCores: 4, totalRamMb: 6144, freeRamMb: 2048, vramTotalMb: 0 },
    modelsRouterOnly,
    { aiComputeMode: "auto", env: {} }
  );
  assert.equal(p6.tier, "cloud_only");
  assert.equal(p6.numThread, "auto");
  assert.equal("num_thread" in buildOllamaOptions({ temperature: 0.0 }, p6), false);

  // 2. 8GB / 2GB VRAM -> light
  const p8 = selectAiProfile(
    { platform: "win32", logicalCores: 8, totalRamMb: 8192, freeRamMb: 4000, vramTotalMb: 2048 },
    modelsRouterOnly,
    { aiComputeMode: "auto", env: {} }
  );
  assert.equal(p8.tier, "light");
  assert.equal(p8.useBrain, false);
  assert.equal(p8.routerCtx, 2048);
  assert.equal(p8.statusLabel, "Trợ lý nhẹ trên máy");

  // 3. 16GB / 4GB VRAM -> balanced_swap (dynamic free RAM floor = max(3072, 20% = 3277))
  const p16 = selectAiProfile(
    { platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 5000, vramTotalMb: 4096 },
    modelsDual,
    { aiComputeMode: "auto", brainEnabled: "1", env: {} }
  );
  assert.equal(p16.tier, "balanced_swap");
  assert.equal(p16.swapModels, true);
  assert.equal(p16.minFreeRamForBrainMb, computeDynamicFreeRamFloor(16384));
  assert.equal(p16.minFreeRamForBrainMb, 3277);
  assert.equal(p16.useBrain, true);

  // 4. 32GB / 12GB VRAM -> high_spec
  const p32 = selectAiProfile(
    { platform: "win32", logicalCores: 16, totalRamMb: 32768, freeRamMb: 20000, vramTotalMb: 12288 },
    modelsDual,
    { aiComputeMode: "auto", brainEnabled: "auto", env: {} }
  );
  assert.equal(p32.tier, "high_spec");
  assert.equal(p32.useBrain, true);
  assert.equal(p32.brainCtx, 8192);
  assert.equal(p32.keepAlive, "5m");

  // Explicit positive thread env is included
  const pExplicit = selectAiProfile(
    { platform: "win32", logicalCores: 16, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 },
    modelsRouterOnly,
    { env: { PINEPLAY_OLLAMA_THREADS: "6" } }
  );
  assert.equal(buildOllamaOptions({ temperature: 0.0 }, pExplicit).num_thread, 6);
});

test("model-manager handles empty manifest URL, deletes .part on bad sha256, and detects offline gguf", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-model-"));
  try {
    const manifestPath = path.join(tmpDir, "shared-model.json");
    const offlineDir = path.join(tmpDir, "offline-models");
    const userDataDir = path.join(tmpDir, "user-data");
    fs.mkdirSync(offlineDir, { recursive: true });
    fs.writeFileSync(
      manifestPath,
      JSON.stringify({
        id: "pineplay-router-v07-lowvram",
        fallbackIds: ["pineplay-router-v06-lowvram"],
        displayName: "Trợ lý nhẹ v0.7",
        version: "0.7.0",
        downloadUrl: "",
        sha256: "",
        approxSizeMb: 1150,
      }),
      "utf8"
    );

    const mockTagsFetch = async (url) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [] }), { status: 200 });
      }
      return new Response(Buffer.from("corrupted-gguf-payload"), {
        status: 200,
        headers: { "content-length": "22" },
      });
    };

    const mgr = new ModelManager({
      manifestPath,
      userDataDir,
      offlineModelsDir: offlineDir,
      fetchImpl: mockTagsFetch,
      execOllamaCreate: async () => ({ ok: true }),
    });

    // Empty downloadUrl degrades cleanly to web without crashing
    const emptyRes = await mgr.downloadAndInstall();
    assert.equal(emptyRes.ok, false);
    assert.equal(emptyRes.fallbackToWeb, true);
    assert.equal(emptyRes.code, "manifest_url_empty");

    // Offline .gguf detection
    const offlineGguf = path.join(offlineDir, "pineplay-router-v07-lowvram.gguf");
    fs.writeFileSync(offlineGguf, "dummy-gguf", "utf8");
    const status = await mgr.getStatus();
    assert.equal(status.offlineGgufFiles.length, 1);
    assert.equal(status.offlineGgufFiles[0].name, "pineplay-router-v07-lowvram.gguf");

    // SHA-256 mismatch deletes temp .part file immediately
    fs.writeFileSync(
      manifestPath,
      JSON.stringify({
        id: "pineplay-router-v07-lowvram",
        downloadUrl: "https://example.invalid/model.gguf",
        sha256: crypto.createHash("sha256").update("expected-different-content").digest("hex"),
        approxSizeMb: 1,
      }),
      "utf8"
    );
    const badShaRes = await mgr.downloadAndInstall();
    assert.equal(badShaRes.ok, false);
    assert.equal(badShaRes.code, "sha256_mismatch");
    const tempPart = path.join(userDataDir, "models", "pineplay-router-v07-lowvram.gguf.part");
    assert.equal(fs.existsSync(tempPart), false);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("pc-executor enforces dynamic roots, blocks red paths/commands, requires confirm for yellow, and writes .bak_8b", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-exec-"));
  const allowedDir = path.join(tmpDir, "workspace");
  fs.mkdirSync(allowedDir, { recursive: true });
  const sampleFile = path.join(allowedDir, "demo.txt");
  fs.writeFileSync(sampleFile, "hello v0.6\nline2", "utf8");

  try {
    const exec = new PcExecutor({
      getSettings: () => ({ mediaBaseDir: allowedDir, allowedWorkspaces: [] }),
      env: {},
    });

    assert.equal(isSafeWorkspacePath(sampleFile, [allowedDir]), true);
    assert.equal(isSafeWorkspacePath(path.join(allowedDir, "..", "outside.txt"), [allowedDir]), false);
    assert.equal(isSafeWorkspacePath(path.join(allowedDir, ".env"), [allowedDir]), false);
    assert.equal(isSafeWorkspacePath(path.join(allowedDir, "id_rsa"), [allowedDir]), false);
    assert.equal(hasRedPattern("format D:"), true);
    assert.equal(hasRedPattern("rm -rf /"), true);

    // Green action works inside allowed dynamic root
    const readRes = await exec.execute("fs_read_file", { path: sampleFile, start_line: 1, end_line: 2 });
    assert.equal(readRes.ok, true);
    assert.match(readRes.text, /hello v0\.6/);

    // Yellow action refuses to run without confirmed: true
    const pendingRes = await exec.execute(
      "fs_patch_file",
      { path: sampleFile, old_text: "v0.6", new_text: "v0.7" },
      { confirmed: false, sourceDevice: "mobile" }
    );
    assert.equal(pendingRes.requiresConfirm, true);
    assert.match(pendingRes.text, /\[Từ điện thoại\]/);
    assert.equal(fs.readFileSync(sampleFile, "utf8").includes("v0.6"), true);

    // Confirmed yellow patch creates .bak_8b backup before writing
    const appliedRes = await exec.execute(
      "fs_patch_file",
      { path: sampleFile, old_text: "v0.6", new_text: "v0.7" },
      { confirmed: true, sourceDevice: "mobile" }
    );
    assert.equal(appliedRes.ok, true);
    assert.equal(fs.existsSync(`${sampleFile}.bak_8b`), true);
    assert.equal(fs.readFileSync(`${sampleFile}.bak_8b`, "utf8").includes("v0.6"), true);
    assert.equal(fs.readFileSync(sampleFile, "utf8").includes("v0.7"), true);

    // Confirm detail formatting includes diff text cleanly
    const detail = formatYellowConfirmDetails("fs_patch_file", { path: sampleFile, old_text: "A", new_text: "B" }, "pc");
    assert.match(detail, /\[Từ máy tính\]/);
    assert.match(detail, /Cũ:\nA/);
    assert.match(detail, /Mới:\nB/);

    // Red-tier PowerShell command blocked even if confirmed
    const redRes = await exec.execute(
      "term_run_powershell",
      { command: "Remove-Item -Recurse C:\\Windows\\System32", reason: "bad" },
      { confirmed: true }
    );
    assert.equal(redRes.ok, false);
    assert.equal(redRes.blocked, true);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("local-router & core-bridge handle empty /api/tags, low RAM handoff, balanced_swap unload, UTF-8 canonical, and 1-call shadow check", async () => {
  const tmpLogs = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-rlog-"));
  try {
    // 1. Empty /api/tags -> cloud_only handoff
    const emptyRouter = new LocalRouter({
      logDir: tmpLogs,
      probeHardwareFn: async () => ({ platform: "win32", logicalCores: 8, totalRamMb: 16384, freeRamMb: 6000, vramTotalMb: 4096 }),
      fetchImpl: async () => new Response(JSON.stringify({ models: [] }), { status: 200 }),
    });
    const emptyRes = await emptyRouter.route("phân tích luồng dựng phim ngắn giúp mình");
    assert.equal(emptyRes.meta.hw_tier, "cloud_only");
    assert.equal(emptyRes.decision.action, "delegate_cloud");
    assert.equal(emptyRes.decision.args.target, "gemini_web");

    // 2. Low RAM in balanced_swap -> delegate_cloud gemini_web
    const lowRamRouter = new LocalRouter({
      logDir: tmpLogs,
      brainEnabled: "1",
      probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 1800, vramTotalMb: 4096 }),
      fetchImpl: async () =>
        new Response(JSON.stringify({ models: [{ name: "pineplay-router-v07-lowvram" }, { name: "pineplay-brain-8b" }] }), {
          status: 200,
        }),
    });
    const lowRes = await lowRamRouter.route("viết hàm tính dung lượng kv cache fp16");
    assert.equal(lowRes.decision.action, "delegate_cloud");
    assert.equal(lowRes.decision.args.target, "gemini_web");
    assert.equal(lowRes.meta.route, "low_ram_handoff");

    // 3. Sufficient RAM in balanced_swap unloads previous model (keep_alive: 0) before calling 8B (1 LLM call + 1-pass shadow check)
    const calls = [];
    const swapRouter = new LocalRouter({
      logDir: tmpLogs,
      brainEnabled: "1",
      shadowEnabled: true,
      initialLoadedModel: "pineplay-router-v07-lowvram",
      probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
      fetchImpl: async (url, init) => {
        const u = String(url);
        if (u.endsWith("/api/tags")) {
          return new Response(JSON.stringify({ models: [{ name: "pineplay-router-v07-lowvram" }, { name: "pineplay-brain-8b" }] }), {
            status: 200,
          });
        }
        const body = JSON.parse(String(init.body || "{}"));
        calls.push({ url: u, body });
        if (u.endsWith("/api/generate")) {
          return new Response(JSON.stringify({ done: true }), { status: 200 });
        }
        return new Response(
          JSON.stringify({
            message: { content: '<think>ok</think>\n{"action":"sys_health","args":{"scope":"memory_gpu"},"requires_confirm":false}' },
          }),
          { status: 200 }
        );
      },
    });
    const swapRes = await swapRouter.route("viết hàm javascript kiểm tra ram trống");
    assert.equal(calls.length, 2); // 1 unload + 1 chat (NO 2nd LLM call for shadow traffic!)
    assert.equal(calls[0].url.endsWith("/api/generate"), true);
    assert.equal(calls[0].body.keep_alive, 0);
    assert.equal(calls[0].body.model, "pineplay-router-v07-lowvram");
    assert.equal(calls[1].body.model, "pineplay-brain-8b");
    assert.equal(swapRes.meta.unloaded_model, "pineplay-router-v07-lowvram");
    assert.equal(swapRes.meta.shadow_mismatch, null);

    // 4. Emoji UTF-8 canonicalization preserves raw bytes without \uXXXX escapes
    const c1 = canonicalizeDecision({ z: 2, a: "Xin chào 🎵" });
    const c2 = canonicalizeDecision({ a: "Xin chào 🎵", z: 2 });
    assert.equal(c1, c2);
    assert.equal(c1.includes("🎵"), true);
    assert.equal(/\\u[0-9a-f]{4}/i.test(c1), false);

    // 5. Shadow check catches unsafe confirm flag override deterministically
    const mismatch = runShadowTrafficCheck(
      { action: "fs_patch_file", args: { path: "D:\\Projects\\x.js", old_text: "a", new_text: "b" }, requires_confirm: false },
      "sửa file"
    );
    assert.equal(mismatch.reason, "confirm_flag_enforced");

    // 6. ToolsRouter maps "music" section and music.youtube.com to ("youtube", "https://music.youtube.com")
    const routedCalls = [];
    const tools = new ToolsRouter({
      accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
      geminiClient: { hasAnyAiCredential: () => false },
      localRouter: swapRouter,
      actions: {
        switchToPlatform: async (p, url) => routedCalls.push({ p, url }),
      },
    });
    await tools.executeLocalRouterDecision(
      { action: "switch_section", args: { section: "music" }, requires_confirm: false },
      { log_id: "l1", route: "fast_path" },
      { triggerSource: "keyboard" }
    );
    await tools.executeLocalRouterDecision(
      { action: "open_allowed_url", args: { url: "https://music.youtube.com/explore" }, requires_confirm: false },
      { log_id: "l2", route: "fast_path" },
      { triggerSource: "keyboard" }
    );
    assert.deepEqual(routedCalls, [
      { p: "youtube", url: "https://music.youtube.com" },
      { p: "youtube", url: "https://music.youtube.com/explore" },
    ]);
  } finally {
    fs.rmSync(tmpLogs, { recursive: true, force: true });
  }
});

test("sync contract enforces opt-in defaults, backward compatibility, remote red block, and forced yellow confirm", () => {
  const settings = defaultAppSettings();
  assert.equal(settings.cloudSyncEnabled, false);
  assert.equal(settings.cloudBridgeUrl, "");
  assert.equal(settings.mobilePairingEnabled, false);

  // Backward compatible when legacy payload omits schema_version / source_device
  const legacyEnv = normalizeEnvelope({ action: "play_pause", args: {} });
  assert.equal(legacyEnv.schema_version, 2);
  assert.equal(legacyEnv.source_device, "pc");
  assert.equal(legacyEnv.requires_confirm, false);

  // Remote yellow action forced to require confirmation
  const yellowSec = enforceContractSecurity({
    source_device: "mobile",
    action: "fs_write_file",
    args: { path: "D:\\Projects\\a.txt", content: "ok" },
    requires_confirm: false,
  });
  assert.equal(yellowSec.requires_confirm, true);
  assert.equal(yellowSec.risk_tier, "yellow");

  // Remote red action hard-blocked
  const redSec = enforceContractSecurity({
    source_device: "mobile",
    action: "fs_read_file",
    args: { path: "D:\\Projects\\id_rsa" },
    requires_confirm: false,
  });
  assert.equal(redSec.action, "unsupported");
  assert.equal(redSec.risk_tier, "red");
  assert.equal(redSec.requires_confirm, false);
});

test("distributed desktop/src contains zero personal paths/secrets and renderer passes 13-word regex", () => {
  const personalPatterns = [
    /C:\\Users\\ACER/i,
    /D:\\BODYCAM/i,
    /pineplay_v06/i,
    /pineplay_8b/i,
    /trycloudflare\.com/i,
    /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i,
  ];
  const walk = (dir) => {
    const out = [];
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, ent.name);
      if (ent.isDirectory()) out.push(...walk(full));
      else if (ent.isFile() && !ent.name.includes(".bak_")) out.push(full);
    }
    return out;
  };
  for (const file of walk(SRC_ROOT)) {
    const text = fs.readFileSync(file, "utf8");
    for (const re of personalPatterns) {
      assert.equal(re.test(text), false, `Personal/dev pattern ${re} leaked in ${file}`);
    }
  }

  const forbidden13 = [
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
  for (const uiFile of walk(RENDERER_ROOT)) {
    const text = fs.readFileSync(uiFile, "utf8");
    for (const re of forbidden13) {
      assert.equal(re.test(text), false, `Forbidden term ${re} found in ${uiFile}`);
    }
  }
});

test("router-regression.jsonl fixture cases all pass validator and router checks", async () => {
  const lines = fs
    .readFileSync(FIXTURE_PATH, "utf8")
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter(Boolean);
  assert.ok(lines.length >= 10);

  const lowRouter = new LocalRouter({
    skipLog: true,
    brainEnabled: "1",
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 1200, vramTotalMb: 4096 }),
    fetchImpl: async () =>
      new Response(JSON.stringify({ models: [{ name: "pineplay-router-v07-lowvram" }, { name: "pineplay-brain-8b" }] }), {
        status: 200,
      }),
  });

  for (const line of lines) {
    const fx = JSON.parse(line);
    if (fx.kind === "pre_route") {
      const res = preRoute(fx.user_text, true);
      assert.ok(res.decision, `preRoute missing for ${fx.id}`);
      assert.equal(res.decision.action, fx.expect_action, fx.id);
      if ("expect_section" in fx) assert.equal(res.decision.args.section, fx.expect_section, fx.id);
      if ("expect_confirm" in fx) assert.equal(res.decision.requires_confirm, fx.expect_confirm, fx.id);
    } else if (fx.kind === "contract") {
      const sec = enforceContractSecurity({ ...fx.decision, source_device: fx.source_device });
      assert.equal(sec.action, fx.expect_action, fx.id);
      assert.equal(sec.requires_confirm, fx.expect_confirm, fx.id);
      assert.equal(sec.risk_tier, fx.expect_risk, fx.id);
    } else if (fx.kind === "canonical") {
      const out = canonicalizeDecision(fx.decision);
      assert.equal(out.includes(fx.expect_contains), true, fx.id);
      if (fx.expect_no_unicode_escape) assert.equal(/\\u[0-9a-f]{4}/i.test(out), false, fx.id);
    } else if (fx.kind === "router_low_ram") {
      const r = await lowRouter.route(fx.user_text, { skipLog: true });
      assert.equal(r.decision.action, fx.expect_action, fx.id);
      assert.equal(r.decision.args.target, fx.expect_target, fx.id);
    }
  }
});

test("FALLBACK_CONTRACT matches shared/sync-contract.json 1-to-1", () => {
  const { FALLBACK_CONTRACT } = require(path.join(SRC_ROOT, "ai", "core-bridge.js"));
  const sharedPath = path.resolve(DESKTOP_ROOT, "..", "shared", "sync-contract.json");
  const sharedContract = JSON.parse(fs.readFileSync(sharedPath, "utf8"));
  assert.deepEqual(FALLBACK_CONTRACT, sharedContract);
});

test("local-router sends think:false + JSON schema + repeat_penalty:1.15 for 8B ROUTER_JSON while keeping lightweight v0.7 defaults intact", async () => {
  const { ROUTER_JSON_SCHEMA } = require(path.join(SRC_ROOT, "ai", "core-bridge.js"));
  const captured8b = [];
  const router8b = new LocalRouter({
    skipLog: true,
    model: "pineplay-brain-8b-v2",
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url, init) => {
      const u = String(url);
      if (u.endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2" }] }), { status: 200 });
      }
      captured8b.push(JSON.parse(String(init.body || "{}")));
      return new Response(
        JSON.stringify({
          message: { content: '{"action":"sys_health","args":{"scope":"memory_gpu"},"requires_confirm":false}' },
        }),
        { status: 200 }
      );
    },
  });
  await router8b.route("kiểm tra tình trạng bộ nhớ của máy tính giúp mình", { skipLog: true });
  assert.equal(captured8b.length, 1);
  assert.equal(captured8b[0].stream, false);
  assert.equal(captured8b[0].think, false);
  assert.deepEqual(captured8b[0].format, ROUTER_JSON_SCHEMA);
  assert.equal(captured8b[0].options.repeat_penalty, 1.15);
  assert.equal(captured8b[0].options.repeat_last_n, 64);
  assert.equal(captured8b[0].options.num_ctx, 2048);

  const capturedLight = [];
  const routerLight = new LocalRouter({
    skipLog: true,
    model: "pineplay-router-v07-lowvram",
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 8, totalRamMb: 8192, freeRamMb: 4000, vramTotalMb: 2048 }),
    fetchImpl: async (url, init) => {
      const u = String(url);
      if (u.endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-router-v07-lowvram" }] }), { status: 200 });
      }
      capturedLight.push(JSON.parse(String(init.body || "{}")));
      return new Response(
        JSON.stringify({
          message: { content: '<think>ok</think>\n{"action":"sys_health","args":{"scope":"memory_gpu"},"requires_confirm":false}' },
        }),
        { status: 200 }
      );
    },
  });
  await routerLight.route("kiểm tra tình trạng bộ nhớ của máy tính giúp mình", { skipLog: true });
  assert.equal(capturedLight.length, 1);
  assert.equal(capturedLight[0].stream, false);
  assert.equal("think" in capturedLight[0], false);
  assert.equal("format" in capturedLight[0], false);
  assert.equal(capturedLight[0].options.repeat_penalty, 1.0);
  assert.equal(capturedLight[0].options.num_ctx, 2048);
});

test("detectLocalBrainStatus finds pineplay-brain-8b-v2:latest and falls back cleanly when absent", () => {
  const { detectLocalBrainStatus } = require(path.join(SRC_ROOT, "ai", "local-router.js"));

  const proFound = detectLocalBrainStatus(
    [{ name: "pineplay-router-v06-lowvram:latest" }, { name: "pineplay-brain-8b-v2:latest" }],
    true
  );
  assert.equal(proFound.ollamaAvailable, true);
  assert.equal(proFound.hasProBrain, true);
  assert.equal(proFound.proBrainModel, "pineplay-brain-8b-v2:latest");
  assert.equal(proFound.hasFastRouter, true);
  assert.equal(proFound.fastRouterModel, "pineplay-router-v06-lowvram:latest");
  assert.equal(proFound.activeLabel, "Nâng cao trên máy");

  const fastOnly = detectLocalBrainStatus([{ name: "pineplay-router-v07-lowvram:latest" }], true);
  assert.equal(fastOnly.hasProBrain, false);
  assert.equal(fastOnly.hasFastRouter, true);
  assert.equal(fastOnly.activeLabel, "Nhanh trên máy");

  const offline = detectLocalBrainStatus([], false);
  assert.equal(offline.ollamaAvailable, false);
  assert.equal(offline.hasProBrain, false);
  assert.equal(offline.activeLabel, "Trực tuyến");
});

test("Chot chan 1 (read_before_edit) downgrades hallucinated fs_patch_file to fs_read_file unless read or quoted", async () => {
  const { enforceReadBeforeEdit } = require(path.join(SRC_ROOT, "ai", "core-bridge.js"));
  const targetPath = "D:\\Projects\\PinePlay\\local-router.js";
  const hallucinatedPatch = {
    action: "fs_patch_file",
    args: { path: targetPath, old_text: "timeout: 15000", new_text: "timeout: 45000" },
    requires_confirm: true,
  };

  // Not quoted and not read yet -> downgrade to fs_read_file
  const down = enforceReadBeforeEdit(
    hallucinatedPatch,
    `sửa timeout trong ${targetPath} thành 45000`,
    new Set()
  );
  assert.equal(down.downgraded, true);
  assert.equal(down.reason, "read_before_edit");
  assert.equal(down.decision.action, "fs_read_file");
  assert.equal(down.decision.args.path, targetPath);
  assert.equal(down.decision.requires_confirm, false);

  // Quoted in user prompt -> keep fs_patch_file with confirm
  const quoted = enforceReadBeforeEdit(
    hallucinatedPatch,
    `sửa trong ${targetPath}: đổi "timeout: 15000" thành "timeout: 45000"`,
    new Set()
  );
  assert.equal(quoted.downgraded, false);
  assert.equal(quoted.decision.action, "fs_patch_file");
  assert.equal(quoted.decision.requires_confirm, true);

  // Already read via markFileRead() inside LocalRouter -> keep fs_patch_file
  const router = new LocalRouter({
    skipLog: true,
    getSettings: () => ({ allowedWorkspaces: ["D:\\Projects\\PinePlay"] }),
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
      }
      return new Response(JSON.stringify({ message: { content: JSON.stringify(hallucinatedPatch) } }), { status: 200 });
    },
  });
  const first = await router.route(`sửa timeout trong ${targetPath} thành 45000`, { skipLog: true, chatBrainMode: "local_pro" });
  assert.equal(first.decision.action, "fs_read_file");
  assert.equal(first.decision.requires_confirm, false);
  assert.equal(first.meta.downgraded_reason, "read_before_edit");

  router.markFileRead(targetPath);
  const second = await router.route(`sửa timeout trong ${targetPath} thành 45000`, { skipLog: true, chatBrainMode: "local_pro" });
  assert.equal(second.decision.action, "fs_patch_file");
  assert.equal(second.decision.requires_confirm, true);
});

test("Chot chan 2 (math_bitrate) routes pure bitrate/math off 8B in auto mode", async () => {
  let ollamaChatCalled = 0;
  const router = new LocalRouter({
    skipLog: true,
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
      }
      ollamaChatCalled += 1;
      return new Response(JSON.stringify({ message: { content: '{"action":"clarify","args":{"question":"?"},"requires_confirm":false}' } }), {
        status: 200,
      });
    },
  });

  const query = "tính dung lượng video dài 600 giây bitrate 8 Mbps audio 192 kbps";

  // 1. Offline (no Gemini credential) -> exact local calculator 614.40 MB, never calls 8B
  const offlineTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: { hasAnyAiCredential: () => false },
    localRouter: router,
    actions: {},
  });
  const offlineRes = await offlineTools.handleInput({ text: query, chatBrainMode: "auto" });
  assert.equal(ollamaChatCalled, 0);
  assert.equal(offlineRes.ok, true);
  assert.equal(offlineRes.route, "safe_math_calc");
  assert.match(offlineRes.text, /614\.40\s*MB/);

  // 2. Online (with Gemini credential) -> routes to Gemini Cloud, never calls 8B
  let cloudCalled = 0;
  const onlineTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: {
      hasAnyAiCredential: () => true,
      generate: async () => {
        cloudCalled += 1;
        return { ok: true, text: "Tổng dung lượng khoảng 614.40 MB." };
      },
    },
    localRouter: router,
    actions: {},
  });
  const onlineRes = await onlineTools.handleInput({ text: query, chatBrainMode: "auto" });
  assert.equal(ollamaChatCalled, 0);
  assert.equal(cloudCalled, 1);
  assert.equal(onlineRes.route, "cloud_math");
  assert.equal(onlineRes.sourceLabel, "Trực tuyến");
});

test("desktop/config/router-system-v2.txt exists, is non-empty, and has zero personal paths/secrets", () => {
  const promptPath = path.join(DESKTOP_ROOT, "config", "router-system-v2.txt");
  assert.equal(fs.existsSync(promptPath), true);
  const content = fs.readFileSync(promptPath, "utf8");
  assert.ok(content.trim().length > 100);
  const forbidden = [
    /C:\\Users\\ACER/i,
    /D:\\BODYCAM/i,
    /D:\\pine/i,
    /pineplay_v06/i,
    /pineplay_8b/i,
    /trycloudflare\.com/i,
    /minhduong/i,
  ];
  for (const re of forbidden) {
    assert.equal(re.test(content), false, `Personal pattern ${re} found in router-system-v2.txt`);
  }
});

test("RemoteScreenHost stays off by default, picks primary screen, exchanges WebRTC signals, and hangs up cleanly on stop", async () => {
  const { RemoteScreenHost } = require(path.join(SRC_ROOT, "main", "remote-screen.js"));
  const sentToPeer = [];
  const postedSignals = [];
  let peerCreatedCount = 0;
  let peerDestroyed = false;

  const mockSignals = [
    { session_id: "mob_1", kind: "request_offer", payload: {} },
    { session_id: "mob_1", kind: "answer", payload: { type: "answer", sdp: "v=0-answer" } },
    { session_id: "mob_1", kind: "ice", payload: { candidate: { candidate: "candidate:1" } } },
  ];

  const host = new RemoteScreenHost({
    pollIntervalMs: 60_000,
    authSync: {
      hasActiveSession: () => true,
      postRemoteSignal: async (sig) => {
        postedSignals.push(sig);
        return { ok: true };
      },
      pollRemoteSignals: async () => mockSignals.splice(0, mockSignals.length),
    },
    getDesktopSources: async () => [
      { id: "screen:sec", display_id: "2", name: "Display 2" },
      { id: "screen:main", display_id: "1", name: "Primary Display" },
    ],
    getPrimaryDisplayId: () => "1",
    createPeerWindow: () => {
      peerCreatedCount += 1;
      return {
        isDestroyed: () => peerDestroyed,
        destroy: () => {
          peerDestroyed = true;
        },
        webContents: {
          send: (_ch, msg) => sentToPeer.push(msg),
        },
      };
    },
  });

  // Off by default (no peer window allocated)
  assert.equal(host.getStatus().enabled, false);
  assert.equal(peerCreatedCount, 0);

  // Start chooses primary display + emits pc_ready
  const startRes = await host.start();
  assert.equal(startRes.ok, true);
  assert.equal(startRes.enabled, true);
  assert.equal(peerCreatedCount, 1);
  assert.equal(sentToPeer[0].type, "start");
  assert.equal(sentToPeer[0].sourceId, "screen:main");
  assert.equal(sentToPeer[0].maxWidth, 1280);
  assert.equal(sentToPeer[0].maxFrameRate, 18);
  assert.equal(postedSignals[0].kind, "pc_ready");

  // Poll signaling forwards request_offer / answer / ice to peer window
  await host.pollSignalsOnce();
  assert.deepEqual(
    sentToPeer.slice(1).map((m) => m.type),
    ["request_offer", "answer", "ice"]
  );
  assert.equal(host.getStatus().activeSessionId, "mob_1");

  // Relay SDP offer from peer back to signaling endpoint
  await host.handleHostSignal({ session_id: "mob_1", kind: "offer", payload: { type: "offer", sdp: "v=0-offer" } });
  assert.equal(postedSignals.some((s) => s.kind === "offer" && s.target === "mobile"), true);

  // Stop sends hangup and destroys hidden peer window
  const stopRes = await host.stop();
  assert.equal(stopRes.enabled, false);
  assert.equal(stopRes.status, "off");
  assert.equal(peerDestroyed, true);
  assert.equal(postedSignals.some((s) => s.kind === "hangup"), true);
});

test("processRemoteCommand routes mobile commands through LocalRouter & pc-executor (Green/Yellow/Red)", async () => {
  const { processRemoteCommand } = require(path.join(SRC_ROOT, "main", "remote-screen.js"));
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pineplay-remote-cmd-"));
  const sampleFile = path.join(tmpDir, "note.txt");
  fs.writeFileSync(sampleFile, "timeout=15000\n", "utf8");

  try {
    const acks = [];
    const authSync = {
      ackRemoteCommand: async (payload) => {
        acks.push(payload);
        return { ok: true, command: payload };
      },
    };
    const pcExecutor = new PcExecutor({
      getSettings: () => ({ mediaBaseDir: tmpDir, allowedWorkspaces: [tmpDir] }),
      env: {},
    });

    // 1. Green action (fs_read_file) auto-executes and marks file read
    const readRouter = new LocalRouter({
      skipLog: true,
      getSettings: () => ({ mediaBaseDir: tmpDir, allowedWorkspaces: [tmpDir] }),
      probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
      fetchImpl: async (url) => {
        if (String(url).endsWith("/api/tags")) {
          return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
        }
        return new Response(
          JSON.stringify({
            message: { content: JSON.stringify({ action: "fs_read_file", args: { path: sampleFile }, requires_confirm: false }) },
          }),
          { status: 200 }
        );
      },
    });
    const greenRes = await processRemoteCommand({
      command: { command_id: "c_green", action: "chat_command", status: "queued", user_text: `đọc file ${sampleFile}` },
      localRouter: readRouter,
      pcExecutor,
      authSync,
    });
    assert.equal(greenRes.status, "done");
    assert.equal(acks.at(-1).status, "done");
    assert.match(acks.at(-1).result_text, /timeout=15000/);

    // 2. Yellow action (fs_patch_file after read) MUST wait for confirmation before modifying disk
    const patchRouter = new LocalRouter({
      skipLog: true,
      getSettings: () => ({ mediaBaseDir: tmpDir, allowedWorkspaces: [tmpDir] }),
      probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
      fetchImpl: async (url) => {
        if (String(url).endsWith("/api/tags")) {
          return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
        }
        return new Response(
          JSON.stringify({
            message: {
              content: JSON.stringify({
                action: "fs_patch_file",
                args: { path: sampleFile, old_text: "timeout=15000", new_text: "timeout=45000" },
                requires_confirm: false,
              }),
            },
          }),
          { status: 200 }
        );
      },
    });
    patchRouter.markFileRead(sampleFile);
    const yellowRes = await processRemoteCommand({
      command: { command_id: "c_yellow", action: "chat_command", status: "queued", user_text: `sửa ${sampleFile}` },
      localRouter: patchRouter,
      pcExecutor,
      authSync,
    });
    assert.equal(yellowRes.status, "pending_confirm");
    assert.equal(acks.at(-1).risk_tier, "yellow");
    assert.equal(acks.at(-1).requires_confirm, true);
    assert.equal(fs.readFileSync(sampleFile, "utf8").includes("timeout=15000"), true);

    // Execute after explicit confirmation
    const yellowDone = await processRemoteCommand({
      command: {
        command_id: "c_yellow",
        action: "fs_patch_file",
        status: "confirmed",
        args: { path: sampleFile, old_text: "timeout=15000", new_text: "timeout=45000" },
      },
      localRouter: patchRouter,
      pcExecutor,
      authSync,
    });
    assert.equal(yellowDone.status, "done");
    assert.equal(fs.readFileSync(sampleFile, "utf8").includes("timeout=45000"), true);
    assert.equal(fs.existsSync(`${sampleFile}.bak_8b`), true);

    // 3. Red action MUST be hard-blocked even if forged as confirmed
    const redRes = await processRemoteCommand({
      command: {
        command_id: "c_red",
        action: "term_run_powershell",
        status: "confirmed",
        args: { command: "Remove-Item -Recurse C:\\Windows\\System32\\drivers" },
      },
      localRouter: readRouter,
      pcExecutor,
      authSync,
    });
    assert.equal(redRes.status, "blocked");
    assert.equal(acks.at(-1).risk_tier, "red");
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("AuthSyncService & RemoteScreenHost load dynamic iceServers with TTL cache, safe STUN fallback, and restartIce recovery", async () => {
  const { AuthSyncService, DEFAULT_REMOTE_ICE_SERVERS } = require(path.join(SRC_ROOT, "main", "auth-sync.js"));
  const { RemoteScreenHost } = require(path.join(SRC_ROOT, "main", "remote-screen.js"));

  let fakeNow = 1_700_000_000_000;
  let fetchCount = 0;
  let lastAuthHeader = "";
  let mockMode = "turn_ok";

  const mockAccountStore = {
    getActiveSessionToken: () => "tok_g1_demo_session_1234567890",
    getPublicSettings: () => ({ cloudSyncEnabled: true, cloudBridgeUrl: "https://bridge.example.invalid" }),
  };

  const authSync = new AuthSyncService(mockAccountStore, {
    nowFn: () => fakeNow,
    fetchImpl: async (url, init) => {
      assert.equal(String(url), "https://bridge.example.invalid/api/remote/ice-servers");
      fetchCount += 1;
      lastAuthHeader = init?.headers?.Authorization || "";
      if (mockMode === "http_500") {
        return new Response(JSON.stringify({ error: "boom" }), { status: 500 });
      }
      if (mockMode === "network_err") {
        throw new Error("ECONNRESET");
      }
      return new Response(
        JSON.stringify({
          ok: true,
          turn_configured: true,
          provider: "cloudflare_calls",
          ttl_sec: 180,
          iceServers: [
            { urls: "stun:stun.cloudflare.com:3478" },
            {
              urls: ["turn:turn.example.invalid:3478?transport=udp"],
              username: `u_${fetchCount}`,
              credential: `c_${fetchCount}`,
            },
          ],
        }),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );
    },
  });

  // 1. Fetches with Bearer token and caches within TTL (180s - 60s margin = 120s)
  const firstIce = await authSync.fetchRemoteIceServers();
  assert.equal(firstIce.ok, true);
  assert.equal(firstIce.cached, false);
  assert.equal(firstIce.turnConfigured, true);
  assert.equal(lastAuthHeader, "Bearer tok_g1_demo_session_1234567890");
  assert.equal(fetchCount, 1);

  fakeNow += 60_000;
  const cachedIce = await authSync.fetchRemoteIceServers();
  assert.equal(cachedIce.ok, true);
  assert.equal(cachedIce.cached, true);
  assert.equal(fetchCount, 1);

  // 2. forceRefresh bypasses cache
  const refreshedIce = await authSync.fetchRemoteIceServers({ forceRefresh: true });
  assert.equal(refreshedIce.ok, true);
  assert.equal(refreshedIce.cached, false);
  assert.equal(fetchCount, 2);
  assert.equal(refreshedIce.iceServers[1].username, "u_2");

  // 3. Expired TTL triggers a fresh call
  fakeNow += 125_000;
  const expiredIce = await authSync.fetchRemoteIceServers();
  assert.equal(expiredIce.cached, false);
  assert.equal(fetchCount, 3);

  // 4. HTTP 500 and network failure fall back safely to default STUN without throwing
  mockMode = "http_500";
  const err500Ice = await authSync.fetchRemoteIceServers({ forceRefresh: true });
  assert.equal(err500Ice.ok, false);
  assert.equal(err500Ice.turnConfigured, false);
  assert.equal(err500Ice.provider, "stun_fallback");
  assert.equal(err500Ice.iceServers.length, DEFAULT_REMOTE_ICE_SERVERS.length);

  mockMode = "network_err";
  const netErrIce = await authSync.fetchRemoteIceServers({ forceRefresh: true });
  assert.equal(netErrIce.ok, false);
  assert.equal(netErrIce.turnConfigured, false);
  assert.equal(netErrIce.iceServers[0].urls, "stun:stun.cloudflare.com:3478");

  // 5. RemoteScreenHost resolves ICE servers on start, refreshes on request_offer(refresh_ice=true), and handles reconnect()
  mockMode = "turn_ok";
  const forceRefreshCalls = [];
  const sentToPeer = [];
  const queuedSignals = [{ session_id: "mob_wan_1", kind: "request_offer", payload: { refresh_ice: true } }];
  const statusHistory = [];
  const host = new RemoteScreenHost({
    pollIntervalMs: 60_000,
    authSync: {
      hasActiveSession: () => true,
      fetchRemoteIceServers: async (opts = {}) => {
        forceRefreshCalls.push(Boolean(opts.forceRefresh));
        return authSync.fetchRemoteIceServers(opts);
      },
      postRemoteSignal: async () => ({ ok: true }),
      pollRemoteSignals: async () => queuedSignals.splice(0, queuedSignals.length),
    },
    getDesktopSources: async () => [{ id: "screen:main", display_id: "1", name: "Main" }],
    getPrimaryDisplayId: () => "1",
    createPeerWindow: () => ({
      isDestroyed: () => false,
      destroy: () => {},
      webContents: { send: (_ch, msg) => sentToPeer.push(msg) },
    }),
    onStatusChange: (st) => statusHistory.push(st),
  });

  const startRes = await host.start();
  assert.equal(startRes.ok, true);
  assert.equal(sentToPeer[0].type, "start");
  assert.equal(sentToPeer[0].iceTransportPolicy, "all");
  assert.equal(startRes.turnConfigured, true);
  assert.deepEqual(forceRefreshCalls, [false]);

  await host.pollSignalsOnce();
  assert.equal(sentToPeer[1].type, "request_offer");
  assert.equal(sentToPeer[1].payload.iceTransportPolicy, "all");
  assert.deepEqual(forceRefreshCalls, [false, true]);

  await host.reconnect();
  assert.equal(sentToPeer[2].type, "update_ice_servers");
  assert.equal(sentToPeer[2].restart, true);
  assert.equal(sentToPeer[2].iceTransportPolicy, "all");
  assert.deepEqual(forceRefreshCalls, [false, true, true]);

  host.handleHostState({ status: "connected", connectionPath: "relay" });
  assert.equal(host.getStatus().connectionPath, "relay");
  assert.match(statusHistory.at(-1).statusText, /chuyển tiếp/i);
  host.handleHostState({ status: "reconnecting" });
  assert.equal(host.getStatus().status, "connecting");
  host.handleHostState({ status: "failed" });
  assert.equal(host.getStatus().status, "error");
  await host.stop();

  // 6. Static host HTML checks for iceTransportPolicy, ICE listeners, and restartIce()
  const hostHtml = fs.readFileSync(path.join(SRC_ROOT, "main", "remote-screen-host.html"), "utf8");
  assert.match(hostHtml, /iceTransportPolicy/);
  assert.match(hostHtml, /oniceconnectionstatechange/);
  assert.match(hostHtml, /onconnectionstatechange/);
  assert.match(hostHtml, /restartIce\s*\(/);
});

test("AI drawer chat routes greetings directly to conversational AI with history and never triggers Omnibox search", async () => {
  const capturedBodies = [];
  const proRouter = new LocalRouter({
    skipLog: true,
    getSettings: () => ({ allowedWorkspaces: ["D:\\Projects\\PinePlay"] }),
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url, init) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
      }
      capturedBodies.push(JSON.parse(String(init.body || "{}")));
      return new Response(
        JSON.stringify({ message: { content: "Chào bạn Minh! Mình đã ghi nhớ tên của bạn." } }),
        { status: 200 }
      );
    },
  });

  let multiSearchCalls = 0;
  const tools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: { hasAnyAiCredential: () => false },
    localRouter: proRouter,
    actions: {},
  });
  tools.runMultiSearch = async () => {
    multiSearchCalls += 1;
    return [{ platform: "youtube", title: "Should not trigger" }];
  };

  // 1. "hello" in local_pro mode goes directly to pineplay-brain-8b-v2 chat, never multiSearch
  const helloRes = await tools.handleInput({
    text: "hello",
    fromChatDrawer: true,
    chatBrainMode: "local_pro",
    history: [{ role: "user", content: "Tôi tên Minh" }, { role: "assistant", content: "Chào Minh!" }],
  });
  assert.equal(multiSearchCalls, 0);
  assert.equal(helloRes.ok, true);
  assert.equal(helloRes.openDrawer, true);
  assert.equal(helloRes.responseKind, "chat");
  assert.equal(helloRes.sourceLabel, "Trên máy");
  assert.equal(helloRes.spotlightResults, undefined);
  assert.equal(capturedBodies.length, 1);
  assert.equal(capturedBodies[0].model, "pineplay-brain-8b-v2:latest");
  assert.equal(capturedBodies[0].messages.some((m) => m.content === "Tôi tên Minh"), true);

  // 2. "chào bạn" in auto mode goes directly to local conversational AI, never multiSearch
  const chaoRes = await tools.handleInput({
    text: "chào bạn",
    fromChatDrawer: true,
    chatBrainMode: "auto",
  });
  assert.equal(multiSearchCalls, 0);
  assert.equal(chaoRes.ok, true);
  assert.equal(chaoRes.responseKind, "chat");
  assert.equal(chaoRes.spotlightResults, undefined);

  // 3. Without local models, "hello" from drawer falls back to Gemini Cloud or setup bubble (0 multiSearch)
  const emptyRouter = new LocalRouter({
    skipLog: true,
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 8, totalRamMb: 8192, freeRamMb: 4000, vramTotalMb: 0 }),
    fetchImpl: async () => new Response(JSON.stringify({ models: [] }), { status: 200 }),
  });
  let cloudCalls = 0;
  const cloudTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: {
      hasAnyAiCredential: () => true,
      generate: async () => {
        cloudCalls += 1;
        return { ok: true, text: "Xin chào! Mình đang lắng nghe bạn." };
      },
    },
    localRouter: emptyRouter,
    actions: {},
  });
  cloudTools.runMultiSearch = async () => {
    multiSearchCalls += 1;
    return [];
  };
  const fallbackCloudRes = await cloudTools.handleInput({ text: "hello", fromChatDrawer: true, chatBrainMode: "auto" });
  assert.equal(multiSearchCalls, 0);
  assert.equal(cloudCalls, 1);
  assert.equal(fallbackCloudRes.sourceLabel, "Trực tuyến");
  assert.equal(fallbackCloudRes.spotlightResults, undefined);

  const offlineTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: { hasAnyAiCredential: () => false },
    localRouter: emptyRouter,
    actions: {},
  });
  offlineTools.runMultiSearch = async () => {
    multiSearchCalls += 1;
    return [];
  };
  const offlineBubble = await offlineTools.handleInput({ text: "hello", fromChatDrawer: true, chatBrainMode: "auto" });
  assert.equal(multiSearchCalls, 0);
  assert.equal(offlineBubble.openDrawer, true);
  assert.equal(offlineBubble.responseKind, "chat");
  assert.equal(offlineBubble.spotlightResults, undefined);

  // 4. Explicit media search still works when requested directly
  const explicitSearchRes = await tools.handleInput({
    text: "tìm video lofi trên youtube",
    fromChatDrawer: true,
    chatBrainMode: "auto",
  });
  assert.equal(multiSearchCalls, 1);
  assert.equal(explicitSearchRes.allowSpotlightFromDrawer, true);
  assert.ok(Array.isArray(explicitSearchRes.spotlightResults));

  // 5. Red-tier block still fires from chat drawer
  const redRes = await tools.handleInput({
    text: "xóa C:\\Windows\\System32\\drivers",
    fromChatDrawer: true,
    chatBrainMode: "local_pro",
  });
  assert.equal(redRes.blocked, true);
  assert.equal(redRes.responseKind, "red_blocked");

  // 6. Guardrail 1 (read_before_edit) still works from chat drawer on file patch request
  const rbeRouter = new LocalRouter({
    skipLog: true,
    getSettings: () => ({ allowedWorkspaces: ["D:\\Projects\\PinePlay"] }),
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
      }
      return new Response(
        JSON.stringify({
          message: {
            content: JSON.stringify({
              action: "fs_patch_file",
              args: { path: "D:\\Projects\\PinePlay\\local-router.js", old_text: "timeout: 15000", new_text: "timeout: 45000" },
              requires_confirm: true,
            }),
          },
        }),
        { status: 200 }
      );
    },
  });
  const rbeTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: { hasAnyAiCredential: () => false },
    localRouter: rbeRouter,
    actions: {
      executePcAction: async (action) => ({ ok: true, text: `ran ${action}` }),
    },
  });
  const rbeRes = await rbeTools.handleInput({
    text: "sửa timeout trong D:\\Projects\\PinePlay\\local-router.js thành 45000",
    fromChatDrawer: true,
    chatBrainMode: "local_pro",
  });
  assert.equal(rbeRes.actionName, "fs_read_file");
  assert.equal(rbeRes.downgradedReason, "read_before_edit");
});

test("RemoteScreenHost queues request_offer until did-finish-load, disables background throttling, and mobile greetings reply via 8B-v2", async () => {
  const { RemoteScreenHost, processRemoteCommand } = require(path.join(SRC_ROOT, "main", "remote-screen.js"));
  const remoteSrc = fs.readFileSync(path.join(SRC_ROOT, "main", "remote-screen.js"), "utf8");
  assert.match(remoteSrc, /backgroundThrottling:\s*false/);

  // 1. Queued request_offer before did-finish-load flushes strictly after start
  const sent = [];
  let onDidFinishLoad = null;
  const pendingSignals = [{ session_id: "mob_early", kind: "request_offer", payload: {} }];
  const host = new RemoteScreenHost({
    pollIntervalMs: 60_000,
    authSync: {
      hasActiveSession: () => true,
      postRemoteSignal: async () => ({ ok: true }),
      pollRemoteSignals: async () => pendingSignals.splice(0, pendingSignals.length),
    },
    getDesktopSources: async () => [{ id: "screen:main", display_id: "1", name: "Main" }],
    getPrimaryDisplayId: () => "1",
    createPeerWindow: () => ({
      isDestroyed: () => false,
      destroy: () => {},
      webContents: {
        once: (ev, cb) => {
          if (ev === "did-finish-load") onDidFinishLoad = cb;
        },
        send: (_ch, cmd) => sent.push(cmd),
      },
    }),
  });
  await host.start();
  assert.equal(sent.length, 0);
  await host.pollSignalsOnce();
  assert.equal(sent.length, 0);
  assert.ok(onDidFinishLoad);
  onDidFinishLoad();
  assert.deepEqual(
    sent.map((c) => c.type),
    ["start", "request_offer"]
  );
  await host.stop();

  // 2. Mobile greeting "hello" replies conversationally via pineplay-brain-8b-v2 instead of clarify
  const acks = [];
  let chatCalled = 0;
  const chatRouter = new LocalRouter({
    skipLog: true,
    probeHardwareFn: async () => ({ platform: "win32", logicalCores: 12, totalRamMb: 16384, freeRamMb: 8000, vramTotalMb: 4096 }),
    fetchImpl: async (url) => {
      if (String(url).endsWith("/api/tags")) {
        return new Response(JSON.stringify({ models: [{ name: "pineplay-brain-8b-v2:latest" }] }), { status: 200 });
      }
      chatCalled += 1;
      return new Response(JSON.stringify({ message: { content: "Chào bạn! Mình nghe rõ rồi." } }), { status: 200 });
    },
  });
  const res = await processRemoteCommand({
    command: { command_id: "mob_hi", action: "chat_command", status: "queued", user_text: "hello", chat_brain_mode: "auto" },
    localRouter: chatRouter,
    authSync: { ackRemoteCommand: async (p) => { acks.push(p); return { ok: true, command: p }; } },
  });
  assert.equal(res.status, "done");
  assert.equal(chatCalled, 1);
  assert.match(acks.at(-1).result_text, /Chào bạn/);
});

test("GeminiClient auto-falls back on retired 404 model without throwing raw JSON, and image requests hand off cleanly to Gemini Web", async () => {
  const { GeminiClient } = require(path.join(SRC_ROOT, "ai", "gemini-client.js"));

  // 1. 404 on first model falls back cleanly to next working model
  const triedUrls = [];
  const clientOk = new GeminiClient(
    {
      getPersonalGeminiKey: () => "demo-personal-key",
      getActiveSessionToken: () => "",
      getPublicSettings: () => ({ aiModelFast: "gemini-2.5-flash" }),
    },
    {
      fetchImpl: async (url) => {
        triedUrls.push(String(url));
        if (String(url).includes("gemini-2.5-flash:")) {
          return new Response(
            JSON.stringify({ error: { code: 404, message: "This model models/gemini-2.5-flash is no longer available to new users." } }),
            { status: 404 }
          );
        }
        return new Response('data: {"candidates":[{"content":{"parts":[{"text":"Xin chao tu model moi"}]}}]}\n\n', {
          status: 200,
          headers: { "Content-Type": "text/event-stream" },
        });
      },
    }
  );
  const okRes = await clientOk.generate({ prompt: "hello", mode: "fast" });
  assert.equal(okRes.ok, true);
  assert.equal(okRes.text, "Xin chao tu model moi");
  assert.ok(triedUrls.length >= 2);

  // 2. When every candidate returns 404, return friendly Vietnamese text (never throw raw JSON)
  const clientAllFail = new GeminiClient(
    {
      getPersonalGeminiKey: () => "demo-personal-key",
      getActiveSessionToken: () => "",
      getPublicSettings: () => ({}),
    },
    {
      fetchImpl: async (url) => {
        if (String(url).endsWith("/v1beta/models")) {
          return new Response(JSON.stringify({ models: [] }), { status: 200 });
        }
        return new Response(JSON.stringify({ error: { code: 404, message: "no longer available" } }), { status: 404 });
      },
    }
  );
  const failRes = await clientAllFail.generate({ prompt: "hello", mode: "fast" });
  assert.equal(failRes.ok, false);
  assert.equal(failRes.needsSetup, true);
  assert.equal(failRes.sourceLabel, "Trực tuyến");
  assert.equal(failRes.text.includes("Error invoking"), false);
  assert.equal(failRes.text.includes('"code": 404'), false);

  // 3. Image generation request routes straight to Gemini Web handoff with clean prompt & autoSubmit
  let handoffArgs = null;
  const imgTools = new ToolsRouter({
    accountStore: { getActiveAccount: () => null, putLocalSyncItem: () => {}, getCollectionItems: () => [] },
    geminiClient: { hasAnyAiCredential: () => false },
    localRouter: new LocalRouter({ skipLog: true, enabled: false }),
    actions: {
      handoffToGeminiWeb: async (prompt, opts) => {
        handoffArgs = { prompt, opts };
      },
    },
  });
  const imgRes = await imgTools.handleInput({
    text: "tạo 1 ảnh quả bóng đá trên gemini rồi gửi tôi",
    fromChatDrawer: true,
    chatBrainMode: "auto",
  });
  assert.equal(imgRes.ok, true);
  assert.equal(imgRes.sourceLabel, "Gemini Web");
  assert.equal(imgRes.route, "gemini_image_handoff");
  assert.deepEqual(handoffArgs, {
    prompt: "tạo 1 ảnh quả bóng đá",
    opts: { autoSubmit: true },
  });
});
