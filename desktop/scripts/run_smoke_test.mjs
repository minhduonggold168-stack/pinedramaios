import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const DEFAULT_EXE = path.resolve(__dirname, "..", "dist", "win-unpacked", "PinePlay PC.exe");

async function runSingleSmokePass(exePath, extraArgs = [], label = "default") {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), `pineplay-smoke-${label}-`));
  const userDataDir = path.join(tmpDir, "userdata");
  const reportPath = path.join(tmpDir, "smoke-report.json");
  const args = [
    ...extraArgs,
    "--smoke-test",
    `--user-data-dir=${userDataDir}`,
    `--smoke-report=${reportPath}`,
  ];

  console.log(`\n=== Running packaged smoke test [${label}] ===`);
  console.log(`Exe: ${exePath}`);
  console.log(`Args: ${args.join(" ")}`);

  try {
    const exitResult = await new Promise((resolve, reject) => {
      const child = spawn(exePath, args, {
        windowsHide: false,
        stdio: ["ignore", "pipe", "pipe"],
      });
      let stdout = "";
      let stderr = "";
      child.stdout.on("data", (d) => {
        stdout += d.toString("utf8").slice(-2000);
      });
      child.stderr.on("data", (d) => {
        stderr += d.toString("utf8").slice(-2000);
      });
      const timer = setTimeout(() => {
        try {
          child.kill("SIGKILL");
        } catch {
          // ignore
        }
        reject(new Error(`Smoke test [${label}] timed out after 45s`));
      }, 45000);

      child.on("error", (err) => {
        clearTimeout(timer);
        reject(err);
      });
      child.on("close", (code) => {
        clearTimeout(timer);
        resolve({ code, stdout, stderr });
      });
    });

    if (!fs.existsSync(reportPath)) {
      throw new Error(
        `Missing smoke report at ${reportPath} (exit=${exitResult.code}). stderr=${exitResult.stderr}`
      );
    }

    const report = JSON.parse(fs.readFileSync(reportPath, "utf8"));
    console.log(`Report [${label}]:`, JSON.stringify(report, null, 2));

    assert.equal(exitResult.code, 0, `Expected exit code 0 for [${label}], got ${exitResult.code}`);
    assert.equal(report.ok, true, `Smoke report ok!==true for [${label}]`);
    assert.equal(report.visible, true, `Window not visible in [${label}]`);
    assert.ok(report.contentSize[0] >= 780 && report.contentSize[1] >= 540, "Window size too small");
    assert.equal(report.domCheck.hasPreloadApi, true, "window.pineplay missing");
    assert.ok(report.ytBounds.x >= 52 && report.ytBounds.y >= 48, "Platform view overlapped top/sidebar");
    assert.equal(report.shellDiagnostics.didFailLoadErrors.length, 0, "Shell did-fail-load non-empty");
    assert.equal(report.shellDiagnostics.renderProcessGone.length, 0, "Shell render-process-gone non-empty");
    assert.equal(report.shellDiagnostics.consoleErrors.length, 0, "Shell consoleErrors non-empty");
    assert.equal(report.startupLogExists, true, "startup.log was not created");
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

async function main() {
  const exePath = process.argv[2] ? path.resolve(process.argv[2]) : DEFAULT_EXE;
  if (!fs.existsSync(exePath)) {
    throw new Error(`Packaged executable not found at: ${exePath}`);
  }
  await runSingleSmokePass(exePath, [], "normal");
  await runSingleSmokePass(exePath, ["--disable-gpu"], "gpu-compat");
  console.log("\nALL PACKAGED SMOKE TESTS PASSED!");
}

main().catch((err) => {
  console.error(`::error::${err && err.stack ? err.stack : err}`);
  process.exit(1);
});
