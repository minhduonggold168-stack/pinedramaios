(function () {
  "use strict";

  const GITHUB_RELEASES_API =
    "https://api.github.com/repos/minhduonggold168-stack/pinedramaios/releases/latest";
  const GITHUB_RELEASES_PAGE =
    "https://github.com/minhduonggold168-stack/pinedramaios/releases/latest";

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
      // Always link directly to real HTTPS endpoints (never blob: or data: URLs).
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

  async function setupReleaseStorefront() {
    const metaBadge = document.getElementById("ipaMetaBadge");
    const signedBox = document.getElementById("ipaSignedOtaBox");
    const otaLink = document.getElementById("otaInstallLink");
    const ipaLink = document.getElementById("ipaDownloadLink");
    const ipaLabel = document.getElementById("ipaDownloadLabel");
    const ipaSub = document.getElementById("ipaDownloadSub");
    const noticeText = document.getElementById("ipaNoticeText");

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

      const signedIpa = assets.find((a) => a.name === "PineShield.ipa");
      const unsignedIpa = assets.find((a) => a.name === "PineShield-unsigned.ipa");
      const releaseManifest = assets.find((a) => a.name === "manifest.plist");
      const dateStr = formatViDate(release.published_at || release.created_at);

      if (signedIpa) {
        const sizeStr = formatMegabytes(signedIpa.size);
        metaBadge.className = "pill pill-green";
        metaBadge.textContent = "Đã ký" + (sizeStr ? " · " + sizeStr : "");

        ipaLink.href = signedIpa.browser_download_url;
        ipaLink.removeAttribute("target");
        ipaLabel.textContent = "Tải file App PineShield.ipa (Đã ký)";
        ipaSub.textContent =
          [sizeStr, dateStr ? "Build " + dateStr : ""].filter(Boolean).join(" · ") ||
          "Sẵn sàng cài đặt";

        if (signedBox && otaLink && !localManifestUrl && releaseManifest) {
          otaLink.href =
            "itms-services://?action=download-manifest&url=" +
            encodeURIComponent(releaseManifest.browser_download_url);
          signedBox.classList.remove("hidden");
        }
        return;
      }

      if (unsignedIpa) {
        const sizeStr = formatMegabytes(unsignedIpa.size);
        metaBadge.className = "pill pill-warn";
        metaBadge.textContent = "Chưa ký" + (sizeStr ? " · " + sizeStr : "");

        ipaLink.href = unsignedIpa.browser_download_url;
        ipaLink.removeAttribute("target");
        ipaLabel.textContent = "Tải App PineShield-unsigned.ipa";
        ipaSub.textContent =
          [sizeStr, dateStr ? "Build " + dateStr : ""].filter(Boolean).join(" · ") ||
          "File biên dịch tự động từ GitHub Actions";

        if (noticeText) {
          noticeText.innerHTML =
            "Bản build <code>PineShield-unsigned.ipa</code> đã được đẩy lên GitHub Releases. " +
            "Do file chưa có chữ ký Apple Developer nên không thể bấm cài trực tiếp trên Safari mà cần ký/sideload thủ công; " +
            "để cài ngay với <strong>1 chạm</strong> không cần chứng chỉ, hãy dùng <strong>mục 1 ở trên</strong>.";
        }
        return;
      }

      metaBadge.textContent = "GitHub Releases";
      ipaLink.href = GITHUB_RELEASES_PAGE;
    } catch {
      metaBadge.textContent = "GitHub Releases";
      ipaLink.href = GITHUB_RELEASES_PAGE;
    }
  }

  document.addEventListener("DOMContentLoaded", () => {
    setupSafariBanner();
    setupWorkerConnector();
    setupDomainChecker();
    loadRules();
    setupReleaseStorefront();
  });
})();
