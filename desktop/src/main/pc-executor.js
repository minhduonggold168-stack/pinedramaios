const { execFile } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { resolveMediaFolders } = require("../config/app-config");
const { probeHardware } = require("./hardware-profile");

const GREEN_ACTIONS = new Set([
  "fs_read_file",
  "fs_list_dir",
  "fs_search_code",
  "term_run_safe",
  "sys_health",
  "sys_list_processes",
  "clipboard_read",
  "code_plan",
  "delegate_cloud",
  "clarify",
  "unsupported",
]);

const YELLOW_ACTIONS = new Set([
  "fs_write_file",
  "fs_patch_file",
  "fs_move_items",
  "term_run_python",
  "term_run_powershell",
  "term_git_action",
  "app_launch",
  "app_close_process",
  "clipboard_write",
]);

const ALL_NEW_ACTIONS = new Set([...GREEN_ACTIONS, ...YELLOW_ACTIONS]);

const SAFE_CMD_MAP = Object.freeze({
  git_status: { bin: "git", args: ["status", "--short"] },
  git_diff: { bin: "git", args: ["diff", "--stat"] },
  npm_test: { bin: process.platform === "win32" ? "npm.cmd" : "npm", args: ["test"] },
  ollama_ps: { bin: "ollama", args: ["ps"] },
  gpu_status: {
    bin: "nvidia-smi",
    args: ["--query-gpu=name,memory.total,memory.free,utilization.gpu", "--format=csv,noheader,nounits"],
  },
  ram_status: { kind: "ram" },
  python_check: { bin: "python", args: ["--version"] },
});

const GIT_OPS = new Set(["add", "commit", "checkout", "restore"]);
const ALLOWED_APPS = new Set(["vscode", "explorer", "terminal", "unity", "notepad"]);
const CLOUD_TARGETS = new Set(["gemini_web", "claude_code"]);
const PROTECTED_PROCESSES = new Set([
  "csrss", "csrss.exe",
  "lsass", "lsass.exe",
  "wininit", "wininit.exe",
  "winlogon", "winlogon.exe",
  "smss", "smss.exe",
  "services", "services.exe",
  "svchost", "svchost.exe",
  "system", "idle",
  "explorer", "explorer.exe",
]);

const RED_PATTERNS = [
  /\b(?:format|diskpart|regedit|bcdedit|sfc)\b/i,
  /\bsystem32\b/i,
  /\b(?:shut\s?down|restart-computer)\b/i,
  /\b(?:invoke-expression|iex)\s*\(/i,
  /remove-item\b[^\n]*-recurse[^\n]*(?:[a-z]:\\(?:\s|$|"|')|windows)/i,
  /\brm\s+-rf\s+\/(?:\s|$|\*)/i,
  /(?:^|[\\/\s])\.env\b|\bid_rsa\b/i,
];

function hasRedPattern(text) {
  const s = String(text || "");
  if (!s) return false;
  return RED_PATTERNS.some((re) => re.test(s));
}

function getPathModule(platform = process.platform) {
  return platform === "win32" ? path.win32 : path.posix;
}

function resolveAllowedRoots(settings = {}, env = process.env) {
  const baseMedia = resolveMediaFolders(settings.mediaBaseDir || settings.mediaDir || "").base;
  const extraFromSettings = Array.isArray(settings.allowedWorkspaces) ? settings.allowedWorkspaces : [];
  const rawExtraEnv = String(env.PINEPLAY_EXTRA_ROOTS || "");
  const extraFromEnv = rawExtraEnv
    ? rawExtraEnv.split(path.delimiter).map((s) => s.trim()).filter(Boolean)
    : [];

  const seen = new Set();
  const roots = [];
  for (const candidate of [baseMedia, ...extraFromSettings, ...extraFromEnv]) {
    const clean = String(candidate || "").trim();
    if (!clean) continue;
    const norm = path.resolve(clean);
    const key = process.platform === "win32" ? norm.toLowerCase() : norm;
    if (!seen.has(key)) {
      seen.add(key);
      roots.push(norm);
    }
  }
  return roots;
}

function isUnderRoot(candidatePath, rootPath, platform = process.platform) {
  const pMod = getPathModule(platform);
  const cmp = (s) => (platform === "win32" ? s.toLowerCase() : s);
  const resolvedCandidate = cmp(pMod.resolve(candidatePath));
  const resolvedRoot = cmp(pMod.resolve(rootPath));
  const sep = pMod.sep;
  const cleanRoot = resolvedRoot.endsWith(sep) && resolvedRoot.length > 1 ? resolvedRoot.slice(0, -1) : resolvedRoot;
  if (resolvedCandidate === cleanRoot) return true;
  if (cleanRoot === sep) return resolvedCandidate.startsWith(sep);
  return resolvedCandidate.startsWith(cleanRoot + sep);
}

function resolveNearestExistingRealPath(targetPath, pMod) {
  let cursor = pMod.resolve(targetPath);
  const trailing = [];
  while (true) {
    if (fs.existsSync(cursor)) {
      const real = fs.realpathSync(cursor);
      return trailing.length > 0 ? pMod.join(real, ...trailing.reverse()) : real;
    }
    const parent = pMod.dirname(cursor);
    if (parent === cursor) return pMod.resolve(targetPath);
    trailing.push(pMod.basename(cursor));
    cursor = parent;
  }
}

function isSafeWorkspacePath(rawPath, roots, platform = process.platform) {
  if (typeof rawPath !== "string" || !rawPath.trim()) return false;
  if (hasRedPattern(rawPath)) return false;
  if (!Array.isArray(roots) || roots.length === 0) return false;

  const pMod = getPathModule(platform);
  const trimmed = rawPath.trim();
  const sepNormalized = platform === "win32" ? trimmed.replace(/\//g, "\\") : trimmed.replace(/\\/g, "/");
  const segments = sepNormalized.split(pMod.sep).filter(Boolean);
  if (segments.includes("..")) return false;

  const matchesLexical = roots.some((root) => isUnderRoot(sepNormalized, root, platform));
  if (!matchesLexical) return false;

  // Enforce symlink escape protection when running on matching OS filesystem
  if (platform === process.platform) {
    try {
      const realCandidate = resolveNearestExistingRealPath(sepNormalized, pMod);
      const matchesReal = roots.some((root) => {
        const realRoot = fs.existsSync(root) ? fs.realpathSync(root) : pMod.resolve(root);
        return isUnderRoot(realCandidate, realRoot, platform);
      });
      if (!matchesReal) return false;
    } catch {
      return false;
    }
  }
  return true;
}

function truncateText(text, maxChars = 6000) {
  const s = String(text || "");
  if (s.length <= maxChars) return s;
  return `${s.slice(0, maxChars)}\n... [đã rút gọn ${s.length - maxChars} ký tự]`;
}

function formatYellowConfirmDetails(action, args = {}, sourceDevice = "pc") {
  const sourceTag = sourceDevice === "mobile" ? "[Từ điện thoại]" : "[Từ máy tính]";
  const lines = [`${sourceTag} Thao tác cần xác nhận:`];

  if (action === "fs_write_file") {
    lines.push("• Ghi tệp mới / ghi đè tệp");
    lines.push(`• Đường dẫn: ${args.path || ""}`);
    lines.push(`• Nội dung (${String(args.content || "").length} ký tự):`);
    lines.push(truncateText(args.content || "", 500));
  } else if (action === "fs_patch_file") {
    lines.push("• Chỉnh sửa tệp (tự sao lưu .bak_8b trước khi ghi)");
    lines.push(`• Đường dẫn: ${args.path || ""}`);
    lines.push(`• Cũ:\n${truncateText(args.old_text || "", 320)}`);
    lines.push(`• Mới:\n${truncateText(args.new_text || "", 320)}`);
  } else if (action === "fs_move_items") {
    lines.push("• Di chuyển tệp/thư mục");
    const sources = Array.isArray(args.sources) ? args.sources : [];
    lines.push(`• Nguồn (${sources.length}):\n  - ${sources.join("\n  - ")}`);
    lines.push(`• Đích: ${args.dest_dir || ""}`);
  } else if (action === "term_run_python") {
    lines.push("• Chạy kịch bản Python");
    lines.push(`• Lý do: ${args.reason || "(chưa ghi rõ)"}`);
    if (args.script_path) lines.push(`• Tệp: ${args.script_path}`);
    if (args.code) lines.push(`• Mã:\n${truncateText(args.code, 400)}`);
    if (args.cwd) lines.push(`• Thư mục chạy: ${args.cwd}`);
  } else if (action === "term_run_powershell") {
    lines.push("• Chạy câu lệnh PowerShell");
    lines.push(`• Lý do: ${args.reason || "(chưa ghi rõ)"}`);
    lines.push(`• Lệnh: ${args.command || ""}`);
    if (args.cwd) lines.push(`• Thư mục chạy: ${args.cwd}`);
  } else if (action === "term_git_action") {
    lines.push(`• Thao tác Git: ${args.op || ""}`);
    if (args.args) lines.push(`• Tham số: ${args.args}`);
  } else if (action === "app_launch") {
    lines.push(`• Mở ứng dụng: ${args.app_id || ""}`);
    if (args.target) lines.push(`• Đường dẫn: ${args.target}`);
  } else if (action === "app_close_process") {
    lines.push(`• Đóng ứng dụng/tiến trình: ${args.name || ""}${args.pid ? ` (PID ${args.pid})` : ""}`);
    if (args.reason) lines.push(`• Lý do: ${args.reason}`);
  } else if (action === "clipboard_write") {
    lines.push("• Ghi nội dung vào khay nhớ tạm");
    lines.push(truncateText(args.text || "", 400));
  } else if (action === "clear_cache") {
    lines.push("• Dọn bộ nhớ đệm của PinePlay (giữ nguyên đăng nhập)");
  } else if (action === "download_current") {
    lines.push("• Tải video đang mở về thư mục TaiVe");
  } else if (action === "close_current_tab") {
    lines.push("• Đóng tab hiện tại");
  } else {
    lines.push(`• Hành động: ${action}`);
  }
  return lines.join("\n");
}

function splitArgsRespectingQuotes(rawArgs) {
  const s = String(rawArgs || "").trim();
  if (!s) return [];
  const tokens = [];
  let cur = "";
  let quote = null;
  for (let i = 0; i < s.length; i += 1) {
    const ch = s[i];
    if (quote) {
      if (ch === "\\" && i + 1 < s.length) {
        cur += s[i + 1];
        i += 1;
      } else if (ch === quote) {
        quote = null;
      } else {
        cur += ch;
      }
    } else if (ch === '"' || ch === "'") {
      quote = ch;
    } else if (/\s/.test(ch)) {
      if (cur) {
        tokens.push(cur);
        cur = "";
      }
    } else {
      cur += ch;
    }
  }
  if (cur) tokens.push(cur);
  return tokens;
}

class PcExecutor {
  constructor(opts = {}) {
    this.getSettings = opts.getSettings || (() => ({}));
    this.env = opts.env || process.env;
    this.platform = opts.platform || process.platform;
    this.execFileImpl = opts.execFileImpl || execFile;
    this.clipboard = opts.clipboard || { readText: () => "", writeText: () => {} };
    this.timeoutMs = Number(opts.timeoutMs || 15000);
  }

  getAllowedRoots() {
    return resolveAllowedRoots(this.getSettings(), this.env);
  }

  isSafePath(rawPath) {
    return isSafeWorkspacePath(rawPath, this.getAllowedRoots(), this.platform);
  }

  _runProcess(bin, args = [], opts = {}) {
    const timeoutMs = Number(opts.timeoutMs || this.timeoutMs);
    return new Promise((resolve) => {
      try {
        this.execFileImpl(
          bin,
          args,
          {
            cwd: opts.cwd || undefined,
            timeout: timeoutMs,
            windowsHide: true,
            maxBuffer: 2 * 1024 * 1024,
          },
          (err, stdout, stderr) => {
            const out = truncateText(stdout || "");
            const errOut = truncateText(stderr || "");
            if (err) {
              if (err.code === "ENOENT") {
                resolve({ ok: false, missingBinary: true, error: `Chưa cài đặt công cụ "${bin}" trên máy.`, stdout: out, stderr: errOut });
                return;
              }
              resolve({
                ok: false,
                error: err.killed ? "Lệnh quá thời gian chờ nên đã tự dừng." : (errOut || err.message || "Thực thi thất bại."),
                stdout: out,
                stderr: errOut,
              });
              return;
            }
            resolve({ ok: true, stdout: out, stderr: errOut });
          }
        );
      } catch (err) {
        resolve({ ok: false, error: err.message || "Không thể khởi chạy lệnh." });
      }
    });
  }

  async execute(action, rawArgs = {}, { confirmed = false, sourceDevice = "pc" } = {}) {
    const args = rawArgs && typeof rawArgs === "object" ? rawArgs : {};

    if (!ALL_NEW_ACTIONS.has(action)) {
      return { ok: false, error: `Hành động chưa được hỗ trợ: ${action}` };
    }

    // Hard red-tier check across serialized args before anything runs
    for (const [k, v] of Object.entries(args)) {
      if (typeof v === "string" && hasRedPattern(v)) {
        return {
          ok: false,
          blocked: true,
          riskTier: "red",
          text: `Đã chặn cứng vì phát hiện nội dung hệ thống/bí mật nhạy cảm ở tham số "${k}".`,
        };
      }
      if (Array.isArray(v) && v.some((item) => typeof item === "string" && hasRedPattern(item))) {
        return {
          ok: false,
          blocked: true,
          riskTier: "red",
          text: `Đã chặn cứng vì phát hiện đường dẫn nhạy cảm trong "${k}".`,
        };
      }
    }

    // Enforce explicit confirmation for ALL yellow actions (especially remote mobile)
    if (YELLOW_ACTIONS.has(action) && !confirmed) {
      return {
        ok: true,
        requiresConfirm: true,
        riskTier: "yellow",
        sourceDevice,
        pendingAction: { action, args, requires_confirm: true, source_device: sourceDevice },
        text: formatYellowConfirmDetails(action, args, sourceDevice),
      };
    }

    // --- 11 GREEN ACTIONS ---
    if (action === "unsupported") {
      return { ok: false, blocked: true, riskTier: "red", text: args.reason || "Yêu cầu bị chặn vì lý do an toàn." };
    }
    if (action === "clarify") {
      return { ok: false, riskTier: "green", text: args.question || "Bạn có thể nói rõ hơn yêu cầu nhé?" };
    }
    if (action === "code_plan") {
      const steps = Array.isArray(args.steps) ? args.steps : [];
      const files = Array.isArray(args.files) ? args.files : [];
      const lines = [`Kế hoạch: ${args.goal || ""}`];
      steps.forEach((s, i) => lines.push(`${i + 1}. ${s}`));
      if (files.length > 0) lines.push(`Tệp liên quan: ${files.join(", ")}`);
      return { ok: true, riskTier: "green", text: lines.join("\n") };
    }
    if (action === "delegate_cloud") {
      const target = CLOUD_TARGETS.has(args.target) ? args.target : "gemini_web";
      return {
        ok: true,
        riskTier: "green",
        delegateTarget: target,
        preparedPrompt: String(args.prepared_prompt || ""),
        needsSetup: target === "gemini_web",
        text: `Đề xuất chuyển sang ${target === "claude_code" ? "Claude Code" : "Gemini Web"}: ${args.reason || ""}\n\nNội dung gợi ý:\n${args.prepared_prompt || ""}`,
      };
    }
    if (action === "clipboard_read") {
      const text = String(this.clipboard.readText ? this.clipboard.readText() : "");
      return { ok: true, riskTier: "green", text: text ? `Nội dung khay nhớ tạm:\n${truncateText(text, 2000)}` : "Khay nhớ tạm đang trống." };
    }
    if (action === "sys_health") {
      const hw = await probeHardware();
      return {
        ok: true,
        riskTier: "green",
        data: hw,
        text: [
          `Hệ điều hành: ${hw.platform} (${hw.logicalCores} luồng CPU)`,
          `RAM: ${hw.freeRamMb} MB trống / ${hw.totalRamMb} MB`,
          hw.gpuName ? `GPU: ${hw.gpuName} (${hw.vramFreeMb}/${hw.vramTotalMb} MB VRAM)` : "GPU rời: Không phát hiện",
        ].join("\n"),
      };
    }
    if (action === "sys_list_processes") {
      const filter = String(args.filter || "").trim().toLowerCase();
      const res =
        this.platform === "win32"
          ? await this._runProcess("tasklist", ["/FO", "CSV", "/NH"])
          : await this._runProcess("ps", ["-eo", "pid,comm,rss"]);
      if (!res.ok) return { ok: false, riskTier: "green", text: res.error };
      const lines = res.stdout.split(/\r?\n/).filter((l) => l.trim() && (!filter || l.toLowerCase().includes(filter)));
      return {
        ok: true,
        riskTier: "green",
        text: lines.length > 0 ? truncateText(lines.slice(0, 40).join("\n"), 3000) : "Không thấy tiến trình khớp bộ lọc.",
      };
    }
    if (action === "fs_read_file") {
      const target = String(args.path || "");
      if (!this.isSafePath(target)) {
        return { ok: false, blocked: true, riskTier: "red", text: "Đường dẫn nằm ngoài thư mục cho phép hoặc bị chặn." };
      }
      if (!fs.existsSync(target) || !fs.statSync(target).isFile()) {
        return { ok: false, text: "Không tìm thấy tệp cần đọc." };
      }
      const allLines = fs.readFileSync(target, "utf8").split(/\r?\n/);
      const start = Math.max(1, Number(args.start_line || 1));
      const end = Math.min(allLines.length, Number(args.end_line || Math.min(allLines.length, start + 199)));
      const slice = allLines.slice(start - 1, end).map((line, idx) => `${start + idx}: ${line}`).join("\n");
      return { ok: true, riskTier: "green", text: truncateText(slice, 6000) };
    }
    if (action === "fs_list_dir") {
      const target = String(args.path || "");
      if (!this.isSafePath(target)) {
        return { ok: false, blocked: true, riskTier: "red", text: "Đường dẫn thư mục nằm ngoài vùng cho phép." };
      }
      if (!fs.existsSync(target) || !fs.statSync(target).isDirectory()) {
        return { ok: false, text: "Không tìm thấy thư mục." };
      }
      const globPat = String(args.glob || "").trim().toLowerCase();
      const entries = fs.readdirSync(target, { withFileTypes: true }).filter((d) => {
        if (!globPat) return true;
        if (globPat.startsWith("*.")) return d.name.toLowerCase().endsWith(globPat.slice(1));
        return d.name.toLowerCase().includes(globPat.replace(/\*/g, ""));
      });
      const listing = entries.slice(0, 120).map((d) => `${d.isDirectory() ? "[DIR]" : "[FILE]"} ${d.name}`).join("\n");
      return { ok: true, riskTier: "green", text: listing || "Thư mục trống." };
    }
    if (action === "fs_search_code") {
      const root = String(args.root || "");
      const pattern = String(args.pattern || "");
      const ext = String(args.ext || "").toLowerCase();
      if (!this.isSafePath(root) || !pattern) {
        return { ok: false, blocked: true, text: "Thư mục tìm kiếm không hợp lệ hoặc thiếu từ khóa." };
      }
      if (!fs.existsSync(root) || !fs.statSync(root).isDirectory()) {
        return { ok: false, text: "Không tìm thấy thư mục tìm kiếm." };
      }
      const hits = [];
      const needle = pattern.toLowerCase();
      const walk = (dir) => {
        if (hits.length >= 60) return;
        for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
          if (hits.length >= 60) return;
          if (ent.name === "node_modules" || ent.name === ".git" || ent.name.startsWith(".env")) continue;
          const full = path.join(dir, ent.name);
          if (ent.isDirectory()) {
            walk(full);
          } else if (ent.isFile() && !hasRedPattern(full)) {
            if (ext && !ent.name.toLowerCase().endsWith(ext)) continue;
            try {
              const st = fs.statSync(full);
              if (st.size > 512 * 1024) continue;
              const lines = fs.readFileSync(full, "utf8").split(/\r?\n/);
              for (let i = 0; i < lines.length; i += 1) {
                if (lines[i].toLowerCase().includes(needle)) {
                  hits.push(`${path.relative(root, full)}:${i + 1}: ${lines[i].trim().slice(0, 140)}`);
                  if (hits.length >= 60) return;
                }
              }
            } catch {
              // ignore unreadable binary
            }
          }
        }
      };
      walk(root);
      return { ok: true, riskTier: "green", text: hits.length > 0 ? hits.join("\n") : "Không tìm thấy kết quả khớp." };
    }
    if (action === "term_run_safe") {
      const cmdId = String(args.cmd_id || "");
      const spec = SAFE_CMD_MAP[cmdId];
      if (!spec) {
        return { ok: false, text: `Lệnh an toàn không hợp lệ: ${cmdId}` };
      }
      if (spec.kind === "ram") {
        const hw = await probeHardware({ skipGpuProbe: true });
        return { ok: true, riskTier: "green", text: `RAM trống: ${hw.freeRamMb} MB / ${hw.totalRamMb} MB.` };
      }
      const cwd = args.target ? String(args.target) : "";
      if (cwd && !this.isSafePath(cwd)) {
        return { ok: false, blocked: true, text: "Thư mục đích nằm ngoài vùng cho phép." };
      }
      const res = await this._runProcess(spec.bin, spec.args, { cwd: cwd || undefined });
      return { ok: res.ok, riskTier: "green", text: res.ok ? (res.stdout || "Hoàn tất (không có đầu ra).") : res.error };
    }

    // --- 9 YELLOW ACTIONS (confirmed === true verified above) ---
    if (action === "fs_write_file") {
      const target = String(args.path || "");
      if (!this.isSafePath(target)) {
        return { ok: false, blocked: true, text: "Đường dẫn ghi tệp nằm ngoài vùng cho phép." };
      }
      fs.mkdirSync(path.dirname(target), { recursive: true });
      if (fs.existsSync(target) && args.backup !== false) {
        fs.copyFileSync(target, `${target}.bak_8b`);
      }
      fs.writeFileSync(target, String(args.content ?? ""), "utf8");
      return { ok: true, riskTier: "yellow", text: `Đã ghi tệp: ${target}` };
    }
    if (action === "fs_patch_file") {
      const target = String(args.path || "");
      if (!this.isSafePath(target)) {
        return { ok: false, blocked: true, text: "Đường dẫn sửa tệp nằm ngoài vùng cho phép." };
      }
      if (!fs.existsSync(target) || !fs.statSync(target).isFile()) {
        return { ok: false, text: "Không tìm thấy tệp cần sửa." };
      }
      const original = fs.readFileSync(target, "utf8");
      const oldText = String(args.old_text ?? "");
      if (!oldText || !original.includes(oldText)) {
        return { ok: false, text: "Không tìm thấy đoạn văn bản cũ trong tệp." };
      }
      // Always create .bak_8b before patching
      const backupPath = `${target}.bak_8b`;
      fs.copyFileSync(target, backupPath);
      const updated = original.replace(oldText, String(args.new_text ?? ""));
      fs.writeFileSync(target, updated, "utf8");
      return { ok: true, riskTier: "yellow", backupPath, text: `Đã sửa tệp và sao lưu tại ${backupPath}` };
    }
    if (action === "fs_move_items") {
      const sources = Array.isArray(args.sources) ? args.sources : [];
      const destDir = String(args.dest_dir || "");
      if (sources.length === 0 || !this.isSafePath(destDir)) {
        return { ok: false, blocked: true, text: "Danh sách nguồn hoặc thư mục đích không hợp lệ." };
      }
      for (const src of sources) {
        if (!this.isSafePath(String(src))) {
          return { ok: false, blocked: true, text: `Nguồn không hợp lệ: ${src}` };
        }
      }
      fs.mkdirSync(destDir, { recursive: true });
      const moved = [];
      for (const src of sources) {
        if (!fs.existsSync(src)) continue;
        const dst = path.join(destDir, path.basename(src));
        fs.renameSync(src, dst);
        moved.push(dst);
      }
      return { ok: true, riskTier: "yellow", text: `Đã di chuyển ${moved.length} mục sang ${destDir}.` };
    }
    if (action === "term_run_python") {
      const cwd = args.cwd ? String(args.cwd) : "";
      if (cwd && !this.isSafePath(cwd)) {
        return { ok: false, blocked: true, text: "Thư mục chạy Python nằm ngoài vùng cho phép." };
      }
      let pyArgs;
      if (args.script_path) {
        if (!this.isSafePath(String(args.script_path))) {
          return { ok: false, blocked: true, text: "Đường dẫn kịch bản Python nằm ngoài vùng cho phép." };
        }
        pyArgs = [String(args.script_path)];
      } else if (args.code) {
        pyArgs = ["-c", String(args.code)];
      } else {
        return { ok: false, text: "Thiếu nội dung mã hoặc tệp kịch bản Python." };
      }
      const res = await this._runProcess("python", pyArgs, { cwd: cwd || undefined });
      return { ok: res.ok, riskTier: "yellow", text: res.ok ? (res.stdout || "Đã chạy xong Python.") : res.error };
    }
    if (action === "term_run_powershell") {
      const command = String(args.command || "").trim();
      const cwd = args.cwd ? String(args.cwd) : "";
      if (!command) return { ok: false, text: "Thiếu câu lệnh PowerShell." };
      if (cwd && !this.isSafePath(cwd)) {
        return { ok: false, blocked: true, text: "Thư mục chạy nằm ngoài vùng cho phép." };
      }
      const psBin = this.platform === "win32" ? "powershell.exe" : "pwsh";
      const res = await this._runProcess(psBin, ["-NoProfile", "-NonInteractive", "-Command", command], {
        cwd: cwd || undefined,
      });
      return { ok: res.ok, riskTier: "yellow", text: res.ok ? (res.stdout || "Đã chạy xong PowerShell.") : res.error };
    }
    if (action === "term_git_action") {
      const op = String(args.op || "");
      if (!GIT_OPS.has(op)) return { ok: false, text: `Thao tác Git không được phép: ${op}` };
      const cwd = args.cwd ? String(args.cwd) : "";
      if (cwd && !this.isSafePath(cwd)) {
        return { ok: false, blocked: true, text: "Thư mục kho mã nằm ngoài vùng cho phép." };
      }
      const extraArgs = splitArgsRespectingQuotes(args.args || "");
      const res = await this._runProcess("git", [op, ...extraArgs], { cwd: cwd || undefined });
      return { ok: res.ok, riskTier: "yellow", text: res.ok ? (res.stdout || `Đã chạy git ${op}.`) : res.error };
    }
    if (action === "app_launch") {
      const appId = String(args.app_id || "").toLowerCase();
      if (!ALLOWED_APPS.has(appId)) return { ok: false, text: `Ứng dụng không nằm trong danh sách hỗ trợ: ${appId}` };
      const target = args.target ? String(args.target) : "";
      if (target && !this.isSafePath(target)) {
        return { ok: false, blocked: true, text: "Đường dẫn mở kèm nằm ngoài vùng cho phép." };
      }
      const binMap = {
        vscode: "code",
        explorer: this.platform === "win32" ? "explorer.exe" : this.platform === "darwin" ? "open" : "xdg-open",
        terminal: this.platform === "win32" ? "wt.exe" : "x-terminal-emulator",
        unity: "unity",
        notepad: this.platform === "win32" ? "notepad.exe" : "nano",
      };
      const bin = binMap[appId];
      const launchArgs = target ? [target] : [];
      const res = await this._runProcess(bin, launchArgs, { timeoutMs: 4000 });
      return {
        ok: res.ok || !res.missingBinary,
        riskTier: "yellow",
        text: res.missingBinary ? res.error : `Đã gửi yêu cầu mở ${appId}.`,
      };
    }
    if (action === "app_close_process") {
      const name = String(args.name || "").trim();
      const lower = name.toLowerCase();
      if (!name || PROTECTED_PROCESSES.has(lower)) {
        return { ok: false, blocked: true, text: "Không được phép tắt tiến trình hệ thống quan trọng." };
      }
      const res =
        this.platform === "win32"
          ? await this._runProcess("taskkill", args.pid ? ["/PID", String(Number(args.pid)), "/F"] : ["/IM", name, "/F"])
          : await this._runProcess("pkill", ["-f", name]);
      return { ok: res.ok, riskTier: "yellow", text: res.ok ? `Đã đóng ${name}.` : res.error };
    }
    if (action === "clipboard_write") {
      const text = String(args.text ?? "");
      if (this.clipboard && typeof this.clipboard.writeText === "function") {
        this.clipboard.writeText(text);
      }
      return { ok: true, riskTier: "yellow", text: "Đã sao chép nội dung vào khay nhớ tạm." };
    }

    return { ok: false, text: "Không thực thi được hành động." };
  }
}

module.exports = {
  GREEN_ACTIONS,
  YELLOW_ACTIONS,
  ALL_NEW_ACTIONS,
  SAFE_CMD_MAP,
  GIT_OPS,
  ALLOWED_APPS,
  CLOUD_TARGETS,
  RED_PATTERNS,
  hasRedPattern,
  resolveAllowedRoots,
  isSafeWorkspacePath,
  formatYellowConfirmDetails,
  PcExecutor,
};
