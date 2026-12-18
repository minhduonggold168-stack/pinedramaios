(function () {
  "use strict";

  const GITHUB_RELEASES_API =
    "https://api.github.com/repos/minhduonggold168-stack/pinedramaios/releases/latest";
  const GITHUB_RELEASES_PAGE =
    "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest";

  // URL endpoint `/config` của Cloudflare Worker `pineplay-bridge`.
  const BRIDGE_CONFIG_URL = "https://pineplay-bridge.minhduonggold168.workers.dev/config";

  const STATE = {
    allowlist: new Set(),
    standard: new Set(),
    strict: new Set(),
    loaded: false,
  };

  function normalizeDomain(raw) {
    if (typeof raw !== "string") return "";
    return raw.trim().toLowerCase().replace(/\.+$/, "");
  }

  function matchDomain(domain, mode) {
    const normalized = normalizeDomain(domain);
    if (!normalized) {
      return { domain: "", action: "allow", matchedRule: null };
    }
    const labels = normalized.split(".");
    const isStrict = mode === "strict";

    for (let i = 0; i < labels.length; i += 1) {
      const suffix = labels.slice(i).join(".");
      if (!suffix) continue;
      if (STATE.allowlist.has(suffix)) {
        return { domain: normalized, action: "allow", matchedRule: suffix };
      }
      if (STATE.standard.has(suffix)) {
        return { domain: normalized, action: "block", matchedRule: suffix };
      }
      if (isStrict && STATE.strict.has(suffix)) {
        return { domain: normalized, action: "block", matchedRule: suffix };
      }
    }

    return { domain: normalized, action: "allow", matchedRule: null };
  }

  function detectNonSafariOnIOS() {
    const ua = navigator.userAgent || "";
    const isIOS =
      /iPhone|iPad|iPod/i.test(ua) ||
      (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
    const nonSafariPattern =
      /Zalo|FBAN|FBAV|Messenger|Line|BytedanceWebview|musical_ly|TikTok|CriOS|FxiOS|EdgiOS|OPiOS/i;
    return isIOS && nonSafariPattern.test(ua);
  }

  function setupSafariBanner() {
    const banner = document.getElementById("safariBanner");
    const copyBtn = document.getElementById("copyPageUrlBtn");
    if (!banner || !copyBtn) return;

    if (detectNonSafariOnIOS()) {
      banner.classList.remove("hidden");
    }

    copyBtn.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(window.location.href);
        copyBtn.textContent = "Đã sao chép! Hãy dán vào Safari";
      } catch {
        copyBtn.textContent = window.location.href;
      }
    });
  }

  async function fetchWithTimeout(url, options, timeoutMs) {
    const controller = typeof AbortController === "function" ? new AbortController() : null;
    const timer = controller ? setTimeout(() => controller.abort(), timeoutMs) : null;
    try {
      const opts = controller ? { ...options, signal: controller.signal } : options;
      return await fetch(url, opts);
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  function sanitizeHttpsUrl(rawUrl) {
    if (typeof rawUrl !== "string" || !rawUrl.trim()) return "";
    try {
      const parsed = new URL(rawUrl.trim());
      if (parsed.protocol !== "https:" || !parsed.hostname) return "";
      return parsed.toString().replace(/\/+$/, "");
    } catch {
      return "";
    }
  }

  function formatViDateTime(isoText) {
    if (!isoText) return "";
    const parsed = new Date(isoText);
    if (Number.isNaN(parsed.getTime())) return "";
    return parsed.toLocaleString("vi-VN");
  }

  function setupVaultStatusChecker() {
    const badgeEl = document.getElementById("vaultStatusBadge");
    const dotEl = document.getElementById("vaultStatusDot");
    const textEl = document.getElementById("vaultStatusText");
    const metaEl = document.getElementById("vaultStatusMeta");
    const refreshBtn = document.getElementById("refreshVaultStatusBtn");

    if (!badgeEl || !dotEl || !textEl || !metaEl) return;

    const OFFLINE_MESSAGE =
      "Kho Video tạm nghỉ (PC đang tắt) — YouTube và DNS vẫn dùng bình thường";

    function renderState(mode, badgeText, mainText, metaText) {
      badgeEl.className = "pill " + mode;
      badgeEl.textContent = badgeText;
      dotEl.className =
        "status-dot" + (mode === "pill-green" ? " online" : mode === "pill-warn" ? " offline" : "");
      textEl.textContent = mainText;
      metaEl.textContent = metaText || "";
    }

    async function checkStatus() {
      const bridgeEndpoint = sanitizeHttpsUrl(BRIDGE_CONFIG_URL);
      if (!bridgeEndpoint) {
        renderState(
          "pill-muted",
          "Chưa gắn Bridge",
          "Chưa cấu hình trạm điều phối PinePlay Bridge trên trang web.",
          "Khi cần bật máy chủ kho video từ PC Windows, hãy deploy bridge/ và dán BRIDGE_CONFIG_URL vào docs/app.js. YouTube và DNS vẫn dùng bình thường."
        );
        return;
      }

      renderState("pill-muted", "Đang kiểm tra...", "Đang đọc địa chỉ máy chủ từ Bridge...", "");

      let configData;
      try {
        const res = await fetchWithTimeout(bridgeEndpoint, { cache: "no-store" }, 5000);
        if (!res.ok) throw new Error("Bridge HTTP " + res.status);
        configData = await res.json();
      } catch {
        renderState(
          "pill-warn",
          "Không liên hệ được Bridge",
          "Chưa kiểm tra được trạng thái PineVault — YouTube và DNS vẫn dùng bình thường.",
          "Kiểm tra lại kết nối mạng hoặc URL trạm điều phối Cloudflare Workers."
        );
        return;
      }

      const vaultUrl = sanitizeHttpsUrl(configData && configData.vault_url);
      const updatedLabel = formatViDateTime(configData && configData.updated_at);
      if (!vaultUrl) {
        renderState(
          "pill-warn",
          "Đang nghỉ",
          OFFLINE_MESSAGE,
          updatedLabel ? "Cập nhật lần cuối: " + updatedLabel : "PC chưa mở Quick Tunnel."
        );
        return;
      }

      try {
        const healthRes = await fetchWithTimeout(vaultUrl + "/api/health", { cache: "no-store" }, 5000);
        if (!healthRes.ok) throw new Error("HTTP " + healthRes.status);
        const healthJson = await healthRes.json();
        if (healthJson && healthJson.ok) {
          renderState(
            "pill-green",
            "PC đang Online",
            "Kho Video PineVault trên PC đang trực tuyến (10 GB Free/Gmail).",
            updatedLabel ? "Tunnel cập nhật lúc: " + updatedLabel : ""
          );
          return;
        }
        throw new Error("Unexpected health payload");
      } catch {
        renderState(
          "pill-warn",
          "PC đang tắt",
          OFFLINE_MESSAGE,
          updatedLabel ? "Lần bật gần nhất: " + updatedLabel : ""
        );
      }
    }

    if (refreshBtn) {
      refreshBtn.addEventListener("click", checkStatus);
    }
    checkStatus();
  }

  function setupWorkerConnector() {
    const input = document.getElementById("workerUrlInput");
    const btn = document.getElementById("connectWorkerBtn");
    const errEl = document.getElementById("workerError");
    const linksBox = document.getElementById("workerLinks");
    const stdLink = document.getElementById("workerStandardLink");
    const strictLink = document.getElementById("workerStrictLink");

    if (!input || !btn || !errEl || !linksBox || !stdLink || !strictLink) return;

    const saved = window.localStorage ? localStorage.getItem("pineshield_worker_url") : "";
    if (saved) {
      input.value = saved;
    }

    function applyWorkerUrl(rawValue) {
      errEl.classList.add("hidden");
      linksBox.classList.add("hidden");
      const trimmed = rawValue.trim();
      if (!trimmed) {
        errEl.textContent =
          "Vui lòng nhập URL Worker (ví dụ: https://pineshield-doh.ten-ban.workers.dev).";
        errEl.classList.remove("hidden");
        return;
      }
      let parsed;
      try {
        parsed = new URL(trimmed);
      } catch {
        errEl.textContent = "URL không hợp lệ. Vui lòng nhập đầy đủ bắt đầu bằng https://";
        errEl.classList.remove("hidden");
        return;
      }
      if (parsed.protocol !== "https:") {
        errEl.textContent = "iOS bắt buộc hồ sơ Encrypted DNS phải sử dụng giao thức HTTPS.";
        errEl.classList.remove("hidden");
        return;
      }
      const origin = parsed.origin;
      if (window.localStorage) {
        localStorage.setItem("pineshield_worker_url", origin);
      }
      stdLink.href = origin + "/profile/standard.mobileconfig";
      strictLink.href = origin + "/profile/strict.mobileconfig";
      linksBox.classList.remove("hidden");
    }

    btn.addEventListener("click", () => applyWorkerUrl(input.value));
    if (saved) {
      applyWorkerUrl(saved);
    }
  }

  async function loadRules() {
    const badge = document.getElementById("rulesVersionBadge");
    try {
      const res = await fetch("./rules.json", { cache: "no-cache" });
      if (!res.ok) throw new Error("HTTP " + res.status);
      const data = await res.json();
      STATE.allowlist = new Set(data.allowlist || []);
      STATE.standard = new Set(data.standard || []);
      STATE.strict = new Set(data.strict || []);
      STATE.loaded = true;
      if (badge && data.counts) {
        badge.textContent =
          "Rule v" +
          data.version +
          " (" +
          data.counts.standard +
          "+" +
          data.counts.strict +
          " chặn)";
      }
    } catch {
      if (badge) {
        badge.textContent = "Không tải được rules.json";
      }
    }
  }

  function setupDomainChecker() {
    const input = document.getElementById("domainInput");
    const modeSelect = document.getElementById("modeSelect");
    const checkBtn = document.getElementById("checkDomainBtn");
    const output = document.getElementById("checkOutput");
    const chips = document.querySelectorAll(".chip[data-domain]");

    if (!input || !modeSelect || !checkBtn || !output) return;

    function renderCheck() {
      const domain = input.value;
      const mode = modeSelect.value;
      if (!STATE.loaded) {
        output.textContent = "Đang tải danh sách rule, vui lòng thử lại sau giây lát...";
        output.classList.remove("hidden");
        return;
      }
      const result = matchDomain(domain, mode);
      output.classList.remove("hidden");
      output.innerHTML = "";
      if (!result.domain) {
        output.textContent = "Vui lòng nhập một tên miền hợp lệ.";
        return;
      }

      const statusSpan = document.createElement("span");
      const textNode = document.createTextNode(" — " + result.domain + " ");
      const detail = document.createElement("code");

      if (result.action === "block") {
        statusSpan.className = "status-block";
        statusSpan.textContent = "CHẶN";
        detail.textContent = "rule: " + result.matchedRule;
        output.appendChild(statusSpan);
        output.appendChild(textNode);
        output.appendChild(detail);
      } else {
        statusSpan.className = "status-allow";
        statusSpan.textContent = "CHO PHÉP";
        output.appendChild(statusSpan);
        output.appendChild(textNode);
        if (result.matchedRule) {
          detail.textContent = "allowlist: " + result.matchedRule;
          output.appendChild(detail);
        }
      }
    }

    checkBtn.addEventListener("click", renderCheck);
    modeSelect.addEventListener("change", () => {
      if (!output.classList.contains("hidden")) {
        renderCheck();
      }
    });
    chips.forEach((chip) => {
      chip.addEventListener("click", () => {
        input.value = chip.getAttribute("data-domain") || "";
        renderCheck();
      });
    });
  }

  function formatMegabytes(bytes) {
    if (typeof bytes !== "number" || bytes <= 0) return "";
    return (bytes / (1024 * 1024)).toFixed(2) + " MB";
  }

  function formatViDate(isoText) {
    if (!isoText) return "";
    const parsed = new Date(isoText);
    if (Number.isNaN(parsed.getTime())) return "";
    return parsed.toLocaleDateString("vi-VN");
  }

  async function checkLocalOtaManifest() {
    try {
      const manifestUrl = new URL("./ota/manifest.plist", window.location.href);
      if (manifestUrl.protocol !== "https:") return null;
      const res = await fetch(manifestUrl.href, { cache: "no-store" });
      if (!res.ok) return null;
      const body = await res.text();
      if (!body.includes("<plist") || body.includes("__IPA_URL__")) {
        return null;
      }
      return manifestUrl.href;
    } catch {
      return null;
    }
  }

  function applyIpaButton(linkEl, labelEl, subEl, asset, signedText, unsignedText, dateStr) {
    if (!linkEl || !labelEl || !subEl || !asset) return false;
    const sizeStr = formatMegabytes(asset.size);
    const isSigned = !asset.name.includes("unsigned");
    linkEl.href = asset.browser_download_url;
    linkEl.removeAttribute("target");
    labelEl.textContent = isSigned ? signedText : unsignedText;
    subEl.textContent =
      [sizeStr, dateStr ? "Build " + dateStr : ""].filter(Boolean).join(" · ") ||
      "File biên dịch tự động từ GitHub Actions";
    return true;
  }

  async function setupReleaseStorefront() {
    const metaBadge = document.getElementById("ipaMetaBadge");
    const signedBox = document.getElementById("ipaSignedOtaBox");
    const otaLink = document.getElementById("otaInstallLink");
    const liteLink = document.getElementById("liteDownloadLink");
    const liteLabel = document.getElementById("liteDownloadLabel");
    const liteSub = document.getElementById("liteDownloadSub");
    const ipaLink = document.getElementById("ipaDownloadLink");
    const ipaLabel = document.getElementById("ipaDownloadLabel");
    const ipaSub = document.getElementById("ipaDownloadSub");
    const pcMetaBadge = document.getElementById("pcMetaBadge");
    const pcSetupLink = document.getElementById("pcSetupDownloadLink");
    const pcSetupLabel = document.getElementById("pcSetupLabel");
    const pcSetupSub = document.getElementById("pcSetupSub");
    const pcPortableLink = document.getElementById("pcPortableDownloadLink");
    const pcPortableLabel = document.getElementById("pcPortableLabel");
    const pcPortableSub = document.getElementById("pcPortableSub");

    if (!metaBadge || !ipaLink || !ipaLabel || !ipaSub) return;

    const localManifestUrl = await checkLocalOtaManifest();
    if (localManifestUrl && signedBox && otaLink) {
      otaLink.href =
        "itms-services://?action=download-manifest&url=" +
        encodeURIComponent(localManifestUrl);
      signedBox.classList.remove("hidden");
    }

    try {
      const res = await fetch(GITHUB_RELEASES_API, {
        headers: { Accept: "application/vnd.github+json" },
        cache: "no-store",
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
      const release = await res.json();
      const assets = Array.isArray(release.assets) ? release.assets : [];

      const pcSetup = assets.find((a) => a.name === "PinePlay-PC-Setup.exe");
      const pcPortable = assets.find((a) => a.name === "PinePlay-PC-Portable.exe");
      const signedLite = assets.find((a) => a.name === "PinePlay-Lite.ipa");
      const unsignedLite = assets.find((a) => a.name === "PinePlay-Lite-unsigned.ipa");
      const signedIpa = assets.find((a) => a.name === "PineShield.ipa");
      const unsignedIpa = assets.find((a) => a.name === "PineShield-unsigned.ipa");
      const releaseManifest = assets.find((a) => a.name === "manifest.plist");
      const dateStr = formatViDate(release.published_at || release.created_at);

      if (pcSetup) {
        applyIpaButton(
          pcSetupLink,
          pcSetupLabel,
          pcSetupSub,
          pcSetup,
          "Tải PinePlay-PC-Setup.exe (Khuyên dùng)",
          "Tải PinePlay-PC-Setup.exe (Khuyên dùng)",
          formatViDate(pcSetup.updated_at || dateStr)
        );
        if (pcMetaBadge) {
          const pcSize = formatMegabytes(pcSetup.size);
          pcMetaBadge.textContent = "Bản mới nhất" + (pcSize ? " · " + pcSize : "");
        }
      }
      if (pcPortable) {
        applyIpaButton(
          pcPortableLink,
          pcPortableLabel,
          pcPortableSub,
          pcPortable,
          "Tải PinePlay-PC-Portable.exe (Chạy ngay không cần cài)",
          "Tải PinePlay-PC-Portable.exe (Chạy ngay không cần cài)",
          formatViDate(pcPortable.updated_at || dateStr)
        );
      }

      const activeLite = signedLite || unsignedLite;
      const activeFull = signedIpa || unsignedIpa;

      applyIpaButton(
        liteLink,
        liteLabel,
        liteSub,
        activeLite,
        "Tải PinePlay-Lite.ipa (Đã ký)",
        "Tải PinePlay-Lite-unsigned.ipa (Khuyên dùng)",
        dateStr
      );

      applyIpaButton(
        ipaLink,
        ipaLabel,
        ipaSub,
        activeFull,
        "Tải PineShield.ipa (Full + DNS Đã ký)",
        "Tải PineShield-unsigned.ipa (Full + DNS Extension)",
        dateStr
      );

      if (signedIpa || signedLite) {
        const refSize = formatMegabytes((signedLite || signedIpa).size);
        metaBadge.className = "pill pill-green";
        metaBadge.textContent = "Đã ký" + (refSize ? " · " + refSize : "");
        if (signedBox && otaLink && !localManifestUrl && releaseManifest && signedIpa) {
          otaLink.href =
            "itms-services://?action=download-manifest&url=" +
            encodeURIComponent(releaseManifest.browser_download_url);
          signedBox.classList.remove("hidden");
        }
        return;
      }

      if (activeLite || activeFull) {
        const refSize = formatMegabytes((activeLite || activeFull).size);
        metaBadge.className = "pill pill-warn";
        metaBadge.textContent = "Bản mới nhất" + (refSize ? " · " + refSize : "");
        return;
      }

      metaBadge.textContent = "GitHub Releases";
      ipaLink.href = GITHUB_RELEASES_PAGE;
      if (liteLink) liteLink.href = GITHUB_RELEASES_PAGE;
    } catch {
      metaBadge.textContent = "GitHub Releases";
      ipaLink.href = GITHUB_RELEASES_PAGE;
      if (liteLink) liteLink.href = GITHUB_RELEASES_PAGE;
    }
  }

  document.addEventListener("DOMContentLoaded", () => {
    setupSafariBanner();
    setupVaultStatusChecker();
    setupWorkerConnector();
    setupDomainChecker();
    loadRules();
    setupReleaseStorefront();
  });
})();
