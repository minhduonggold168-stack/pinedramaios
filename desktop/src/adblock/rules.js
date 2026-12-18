// Essential platform and auth domains MUST NEVER be domain-blocked.
const ESSENTIAL_ALLOW_DOMAINS = [
  "tiktok.com",
  "tiktokv.com",
  "tiktokcdn.com",
  "byteoversea.com",
  "ibytedtos.com",
  "ttwstatic.com",
  "musical.ly",
  "facebook.com",
  "fbcdn.net",
  "fbsbx.com",
  "messenger.com",
  "m.me",
  "discord.com",
  "discordapp.com",
  "discordapp.net",
  "discord.gg",
  "discord.media",
  "youtube.com",
  "youtu.be",
  "googlevideo.com",
  "ytimg.com",
  "ggpht.com",
  "accounts.google.com",
  "oauth2.googleapis.com",
  "apis.google.com",
  "gstatic.com",
  "googleusercontent.com",
  "gemini.google.com",
];

const AD_BLOCK_DOMAINS = [
  "doubleclick.net",
  "googlesyndication.com",
  "googleadservices.com",
  "adservice.google.com",
  "pagead2.googlesyndication.com",
  "tpc.googlesyndication.com",
  "taboola.com",
  "outbrain.com",
  "criteo.com",
  "criteo.net",
  "adnxs.com",
  "scorecardresearch.com",
  "moatads.com",
  "amazon-adsystem.com",
  "pubmatic.com",
  "rubiconproject.com",
  "openx.net",
  "advertising.com",
  "quantserve.com",
  "casalemedia.com",
  "adsrvr.org",
  "demdex.net",
  "omtrdc.net",
  "krxd.net",
  "bluekai.com",
  "chartbeat.net",
  "hotjar.com",
  "branch.io",
  "app-measurement.com",
];

const FACEBOOK_SPONSORED_LABELS = [
  "Được tài trợ",
  "Sponsored",
];

const FACEBOOK_SPONSORED_SELECTORS = [
  'a[href*="/ads/about"]',
  'a[aria-label*="Được tài trợ"]',
  'a[aria-label*="Sponsored"]',
  'div[data-pagelet^="FeedUnit_"] a[href*="ads/about"]',
];

function hostMatchesList(hostname, domainList) {
  const host = String(hostname || "").trim().toLowerCase().replace(/\.+$/, "");
  if (!host) return "";
  for (const domain of domainList) {
    if (host === domain || host.endsWith(`.${domain}`)) {
      return domain;
    }
  }
  return "";
}

function shouldBlockRequest(rawUrl, options = {}) {
  const enabled = options.adblockEnabled !== false;
  if (!enabled) {
    return { block: false, reason: "adblock-disabled" };
  }

  let parsed;
  try {
    parsed = new URL(String(rawUrl || ""));
  } catch {
    return { block: false, reason: "invalid-url" };
  }

  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    return { block: false, reason: "non-network-protocol" };
  }

  const host = parsed.hostname.toLowerCase();
  const pathAndQuery = `${parsed.pathname}${parsed.search}`.toLowerCase();

  // Check Discord telemetry endpoints when cleanDiscordPromo is active
  if (
    options.cleanDiscordPromo !== false &&
    (host === "discord.com" || host.endsWith(".discord.com")) &&
    /^\/api\/v\d+\/science(?:\/|$)/.test(parsed.pathname.toLowerCase())
  ) {
    return { block: true, reason: "discord-science-telemetry" };
  }

  // Check YouTube-specific ad-serving subpaths without blocking video playback
  if (
    (host === "www.youtube.com" || host === "youtube.com" || host === "m.youtube.com") &&
    (pathAndQuery.includes("/pagead/") ||
      pathAndQuery.includes("/api/stats/ads") ||
      pathAndQuery.includes("/ptracking") ||
      pathAndQuery.includes("ad_break"))
  ) {
    return { block: true, reason: "youtube-ad-endpoint" };
  }

  // Strict essential platform protection before checking general ad domains
  const allowMatch = hostMatchesList(host, ESSENTIAL_ALLOW_DOMAINS);
  if (allowMatch) {
    return { block: false, reason: `essential-allow:${allowMatch}` };
  }

  const blockMatch = hostMatchesList(host, AD_BLOCK_DOMAINS);
  if (blockMatch) {
    return { block: true, reason: `ad-domain:${blockMatch}` };
  }

  return { block: false, reason: "clean" };
}

function buildPlatformCosmeticCss(platformId, options = {}) {
  if (options.adblockEnabled === false) {
    return "";
  }
  const key = String(platformId || "").toLowerCase();

  if (key === "youtube") {
    return `
      ytd-ad-slot-renderer,
      ytd-in-feed-ad-layout-renderer,
      ytd-banner-promo-renderer,
      ytd-statement-banner-renderer,
      ytd-display-ad-renderer,
      ytd-companion-slot-renderer,
      ytd-player-legacy-desktop-watch-ads-renderer,
      #masthead-ad,
      #player-ads,
      .ytp-ad-overlay-container,
      .ytp-ad-text-overlay {
        display: none !important;
      }
    `;
  }

  if (key === "tiktok") {
    return `
      [data-e2e="bottom-get-app-banner"],
      [class*="DivPromotionBanner"],
      [class*="DivAppBanner"],
      [class*="StyledGetAppButton"],
      [data-e2e="feed-ad-tag"] {
        display: none !important;
      }
    `;
  }

  if (key === "facebook") {
    return `
      div[aria-label="Quảng cáo"],
      div[aria-label="Sponsored"],
      [data-pineplay-sponsored-hidden="1"] {
        display: none !important;
      }
    `;
  }

  if (key === "discord" && options.cleanDiscordPromo !== false) {
    return `
      a[href="/store"],
      a[href="/quest-home"],
      div[class*="notice_"] [class*="nitro"],
      [class*="premiumUpsell"],
      [data-list-item-id*="___nitro"],
      [data-list-item-id*="___shop"] {
        display: none !important;
      }
    `;
  }

  return "";
}

module.exports = {
  ESSENTIAL_ALLOW_DOMAINS,
  AD_BLOCK_DOMAINS,
  FACEBOOK_SPONSORED_LABELS,
  FACEBOOK_SPONSORED_SELECTORS,
  hostMatchesList,
  shouldBlockRequest,
  buildPlatformCosmeticCss,
};
