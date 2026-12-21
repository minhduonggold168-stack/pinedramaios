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
