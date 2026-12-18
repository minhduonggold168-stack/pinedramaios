const crypto = require("node:crypto");

function classifyContentKind(platformId, text, url = "") {
  const lowerUrl = String(url || "").toLowerCase();
  const lowerText = String(text || "").toLowerCase();

  if (
    platformId === "youtube" ||
    platformId === "tiktok" ||
    /\/watch|\/shorts\/|\/video\/|\/reel/.test(lowerUrl)
  ) {
    return "video";
  }
  if (
    lowerText.length > 900 ||
    /(?:chương\s+\d+|hồi\s+\d+|nhân vật|tiểu thuyết|truyện|ngoại hình|bối cảnh)/.test(lowerText)
  ) {
    return "story";
  }
  return "discussion";
}

function buildPlatformExtractionScript(platformId) {
  const key = String(platformId || "web").toLowerCase();
  return `(() => {
    const clean = (s) => String(s || "").replace(/\\s+/g, " ").trim();
    const out = {
      platform: ${JSON.stringify(key)},
      url: location.href,
      title: document.title || "",
      text: "",
      comments: [],
      unreadChats: [],
      mediaUrl: location.href
    };

    if (out.platform === "youtube") {
      const h1 = document.querySelector("h1.ytd-watch-metadata, yt-formatted-string.ytd-watch-metadata");
      const channel = document.querySelector("#channel-name a, ytd-channel-name a");
      const desc = document.querySelector("#description-inline-expander, ytd-text-inline-expander");
      const comments = Array.from(document.querySelectorAll("ytd-comment-thread-renderer #content-text"))
        .slice(0, 6)
        .map((el) => clean(el.textContent));
      out.comments = comments.filter(Boolean);
      out.text = [
        h1 ? "Tiêu đề video: " + clean(h1.textContent) : "",
        channel ? "Kênh: " + clean(channel.textContent) : "",
        desc ? "Mô tả: " + clean(desc.textContent).slice(0, 1800) : ""
      ].filter(Boolean).join("\\n");
    } else if (out.platform === "tiktok") {
      const desc = document.querySelector('[data-e2e="browse-video-desc"], [data-e2e="video-desc"]');
      const author = document.querySelector('[data-e2e="browse-username"], [data-e2e="video-author-uniqueid"]');
      const comments = Array.from(document.querySelectorAll('[data-e2e="comment-level-1"]'))
        .slice(0, 6)
        .map((el) => clean(el.textContent));
      out.comments = comments.filter(Boolean);
      out.text = [
        author ? "Tác giả: " + clean(author.textContent) : "",
        desc ? "Nội dung: " + clean(desc.textContent) : ""
      ].filter(Boolean).join("\\n");
    } else if (out.platform === "facebook") {
      const posts = Array.from(document.querySelectorAll('div[role="article"] [data-ad-preview="message"], div[role="article"] div[dir="auto"]'));
      const seen = new Set();
      const chunks = [];
      for (const el of posts) {
        if (el.closest('[data-pineplay-sponsored-hidden="1"]')) continue;
        const rect = el.getBoundingClientRect();
        if (rect.height === 0 || rect.bottom < 0 || rect.top > window.innerHeight * 1.4) continue;
        const txt = clean(el.textContent);
        if (txt.length >= 16 && !seen.has(txt)) {
          seen.add(txt);
          chunks.push(txt);
          if (chunks.join(" ").length > 5000) break;
        }
      }
      out.text = chunks.join("\\n");
    } else if (out.platform === "discord") {
      const msgs = Array.from(document.querySelectorAll('[id^="message-content-"]'))
        .slice(-24)
        .map((el) => clean(el.textContent))
        .filter(Boolean);
      out.text = msgs.join("\\n").slice(0, 7000);
    } else if (out.platform === "messenger") {
      const threads = Array.from(document.querySelectorAll('div[role="row"], a[href*="/t/"]'))
        .slice(0, 8)
        .map((el) => clean(el.innerText))
        .filter((t) => t.length > 2 && t.length < 220);
      out.unreadChats = threads;
      const activeMsgs = Array.from(document.querySelectorAll('div[role="gridcell"] div[dir="auto"], div[data-scope="messages_table"] div[dir="auto"]'))
        .slice(-16)
        .map((el) => clean(el.textContent))
        .filter(Boolean);
      out.text = [
        threads.length ? "Hội thoại gần đây: " + threads.join(" | ") : "",
        activeMsgs.length ? "Tin nhắn đang mở: " + activeMsgs.join("\\n") : ""
      ].filter(Boolean).join("\\n");
    }

    if (!out.text || out.text.length < 40) {
      out.text = clean(document.body ? document.body.innerText : "").slice(0, 7500);
    } else {
      out.text = out.text.slice(0, 8000);
    }
    return out;
  })();`;
}

function hashExtractionKey(url, text) {
  return crypto
    .createHash("sha256")
    .update(`${String(url || "")}::${String(text || "").slice(0, 1200)}`)
    .digest("hex")
    .slice(0, 24);
}

class ContentScanner {
  constructor(accountStore, geminiClient) {
    this.accountStore = accountStore;
    this.geminiClient = geminiClient;
  }

  async extractFromView(webView, platformId) {
    if (!webView || !webView.webContents || webView.webContents.isDestroyed()) {
      throw new Error("Hiện chưa mở trang nào để bóc tách.");
    }
    const meta = await webView.webContents.executeJavaScript(
      buildPlatformExtractionScript(platformId),
      true
    );
    const kind = classifyContentKind(platformId, meta.text, meta.url);
    const images = [];

    // Tier 2 multimodal screenshot capture if text is short or missing
    if (!meta.text || meta.text.trim().length < 90) {
      const nativeImg = await webView.webContents.capturePage();
      if (nativeImg && !nativeImg.isEmpty()) {
        images.push({
          mimeType: "image/png",
          data: nativeImg.toPNG().toString("base64"),
        });
      }
    }
    const cacheKey = hashExtractionKey(meta.url, meta.text);
    return {
      ...meta,
      kind,
      images,
      cacheKey,
    };
  }

  getCachedResult(cacheKey) {
    const active = this.accountStore.getActiveAccount();
    const bucket = this.accountStore.ensureBucket(active ? active.id : "guest");
    return bucket.aiCache[cacheKey] || null;
  }

  saveCachedResult(cacheKey, value) {
    const active = this.accountStore.getActiveAccount();
    const bucket = this.accountStore.ensureBucket(active ? active.id : "guest");
    bucket.aiCache[cacheKey] = {
      text: value,
      cachedAt: new Date().toISOString(),
    };
    const keys = Object.keys(bucket.aiCache);
    if (keys.length > 40) {
      delete bucket.aiCache[keys[0]];
    }
    this.accountStore.save();
  }
}

module.exports = {
  ContentScanner,
  classifyContentKind,
  buildPlatformExtractionScript,
  hashExtractionKey,
};
