const { parseLocalCommand, SAFE_AUTO_TOOLS } = require("./command-parser");
const { buildExtractionPrompt, getGeminiToolsDeclaration } = require("./gemini-client");

async function searchYouTubePublic(query) {
  const cleanQ = String(query || "").trim();
  if (!cleanQ) return [];
  const res = await fetch("https://www.youtube.com/youtubei/v1/search", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      query: cleanQ,
      context: {
        client: {
          clientName: "WEB",
          clientVersion: "2.20250101.00.00",
          hl: "vi",
          gl: "VN",
        },
      },
    }),
  });
  if (!res.ok) return [];
  const json = await res.json();
  const sections =
    json?.contents?.twoColumnSearchResultsRenderer?.primaryContents?.sectionListRenderer?.contents || [];
  const hits = [];
  for (const sec of sections) {
    const items = sec?.itemSectionRenderer?.contents || [];
    for (const item of items) {
      const vr = item.videoRenderer;
      if (!vr || !vr.videoId) continue;
      const title = vr.title?.runs?.map((r) => r.text).join("") || "Video YouTube";
      const channel = vr.ownerText?.runs?.map((r) => r.text).join("") || "";
      const lengthText = vr.lengthText?.simpleText || "";
      hits.push({
        platform: "youtube",
        badge: "YouTube",
        title,
        subtitle: [channel, lengthText].filter(Boolean).join(" · "),
        url: `https://www.youtube.com/watch?v=${vr.videoId}`,
      });
      if (hits.length >= 6) return hits;
    }
  }
  return hits;
}

class ToolsRouter {
  constructor(deps) {
    this.accountStore = deps.accountStore;
    this.geminiClient = deps.geminiClient;
    this.scanner = deps.scanner;
    this.actions = deps.actions;
  }

  async runMultiSearch(query, platforms = ["youtube", "tiktok", "facebook", "discord", "local"]) {
    const cleanQ = String(query || "").trim();
    if (!cleanQ) return [];
    const results = [];

    // Save search query per Google account
    const active = this.accountStore.getActiveAccount();
    this.accountStore.putLocalSyncItem(
      "search_history",
      `q_${Date.now()}`,
      { query: cleanQ },
      { queueOutbox: Boolean(active) }
    );

    const tasks = [];
    if (platforms.includes("youtube")) {
      tasks.push(
        searchYouTubePublic(cleanQ)
          .then((list) => results.push(...list))
          .catch(() => {
            results.push({
              platform: "youtube",
              badge: "YouTube",
              title: `Tìm "${cleanQ}" trên YouTube`,
              subtitle: "Mở kết quả tìm kiếm trực tiếp",
              url: `https://www.youtube.com/results?search_query=${encodeURIComponent(cleanQ)}`,
            });
          })
      );
    }

    await Promise.all(tasks);

    if (platforms.includes("tiktok")) {
      results.push({
        platform: "tiktok",
        badge: "TikTok",
        title: `Tìm "${cleanQ}" trên TikTok`,
        subtitle: "Mở danh sách video TikTok khớp từ khóa",
        url: `https://www.tiktok.com/search?q=${encodeURIComponent(cleanQ)}`,
      });
    }
    if (platforms.includes("facebook")) {
      results.push({
        platform: "facebook",
        badge: "Facebook",
        title: `Tìm "${cleanQ}" trên Facebook`,
        subtitle: "Mở tìm kiếm bài viết và video Facebook",
        url: `https://www.facebook.com/search/top?q=${encodeURIComponent(cleanQ)}`,
      });
    }
    if (platforms.includes("discord")) {
      results.push({
        platform: "discord",
        badge: "Discord",
        title: `Mở Discord để tra cứu "${cleanQ}"`,
        subtitle: "Chuyển sang máy chủ và hội thoại Discord",
        actionPlatform: "discord",
      });
    }

    if (platforms.includes("local")) {
      const qLower = cleanQ.toLowerCase();
      for (const col of ["ideas", "projects", "snippets"]) {
        for (const item of this.accountStore.getCollectionItems(col)) {
          const textBlob = JSON.stringify(item.payload || {}).toLowerCase();
          if (textBlob.includes(qLower)) {
            results.push({
              platform: "local",
              badge: col === "ideas" ? "Ý tưởng" : col === "projects" ? "Kịch bản" : "Mẫu dán",
              title: item.payload.title || item.payload.note || item.item_id,
              subtitle: "Dữ liệu đã lưu trong tài khoản của bạn",
              toolRoute: col === "ideas" ? "calendar" : "scripts",
            });
          }
        }
      }
    }

    return results;
  }

  async handleInput({ text = "", audio = null, activePlatform = "youtube", triggerSource = "keyboard", mode = "fast", onDelta = null }) {
    // 1. Voice audio -> Gemini multimodal audio transcription + intent
    if (audio && audio.data) {
      if (!this.geminiClient.hasAnyAiCredential()) {
        return {
          ok: false,
          speakResponse: triggerSource === "voice",
          text: "Chưa gắn khóa trợ lý hoặc đăng nhập Google để xử lý giọng nói. Bạn có thể gõ trực tiếp lệnh vào ô phía trên.",
        };
      }
      const audioRes = await this.geminiClient.generate({
        mode: "fast",
        audio,
        prompt:
          "Nghe đoạn giọng nói tiếng Việt/Anh của người dùng, suy ra ý định và gọi hàm phù hợp nhất hoặc trả lời ngắn gọn bằng tiếng Việt.",
        tools: getGeminiToolsDeclaration(),
      });
      if (audioRes.functionCall && SAFE_AUTO_TOOLS.includes(audioRes.functionCall.name)) {
        return this.executeToolCall(audioRes.functionCall, { triggerSource, activePlatform, mode, onDelta });
      }
      const parsedSpoken = parseLocalCommand(audioRes.text || "", activePlatform);
      if (parsedSpoken) {
        return this.executeLocalResult(parsedSpoken, { triggerSource, activePlatform, mode, onDelta });
      }
      return {
        ok: true,
        openDrawer: true,
        speakResponse: triggerSource === "voice",
        text: audioRes.text || "Mình chưa nghe rõ lệnh, bạn thử nói lại hoặc gõ trực tiếp nhé.",
      };
    }

    // 2. Tier-1 0ms deterministic local command router
    const local = parseLocalCommand(text, activePlatform);
    if (local) {
      return this.executeLocalResult(local, { triggerSource, activePlatform, mode, onDelta, originalText: text });
    }

    // 3. Fallback: if looks like a question/command sentence and Gemini available, use Function Calling
    if (this.geminiClient.hasAnyAiCredential() && text.trim().split(/\s+/).length >= 4) {
      const aiRes = await this.geminiClient.generate({
        mode,
        prompt: text,
        systemInstruction:
          "Bạn là trợ lý gọn nhẹ trong PinePlay PC. Trả lời bằng tiếng Việt đời thường, không dùng thuật ngữ kỹ thuật.",
        tools: getGeminiToolsDeclaration(),
        onDelta,
      });
      if (aiRes.functionCall && SAFE_AUTO_TOOLS.includes(aiRes.functionCall.name)) {
        return this.executeToolCall(aiRes.functionCall, { triggerSource, activePlatform, mode, onDelta });
      }
      return {
        ok: true,
        openDrawer: true,
        speakResponse: triggerSource === "voice",
        text: aiRes.text || "",
      };
    }

    // 4. Short plain text defaults to Spotlight multi-search
    const hits = await this.runMultiSearch(text);
    return {
      ok: true,
      spotlightResults: hits,
      speakResponse: false,
    };
  }

  async executeLocalResult(parsed, ctx) {
    if (parsed.blockedBySafety) {
      return {
        ok: false,
        openDrawer: true,
        speakResponse: ctx.triggerSource === "voice",
        text: parsed.message,
      };
    }
    return this.executeToolCall({ name: parsed.tool, args: parsed.args || {} }, ctx);
  }

  async executeToolCall(call, ctx) {
    const name = call.name;
    const args = call.args || {};
    const speakResponse = ctx.triggerSource === "voice";

    if (name === "openPlatform") {
      const platform = String(args.platform || "youtube").toLowerCase();
      await this.actions.switchToPlatform(platform);
      if ((platform === "messenger" || platform === "discord") && args.readUnread) {
        const summary = await this.actions.readUnreadMessagesSummary(platform);
        return {
          ok: true,
          openDrawer: true,
          speakResponse,
          text: summary,
        };
      }
      return {
        ok: true,
        openDrawer: false,
        speakResponse,
        text: `Đã chuyển sang ${platform}.`,
      };
    }

    if (name === "multiSearch") {
      const hits = await this.runMultiSearch(args.query || "", args.platforms);
      return {
        ok: true,
        spotlightResults: hits,
        speakResponse,
        text: `Đã tìm thấy ${hits.length} kết quả cho "${args.query}".`,
      };
    }

    if (name === "summarizeActiveContent") {
      const result = await this.actions.summarizeCurrentView({
        targetPlatform: args.targetPlatform || ctx.activePlatform,
        mode: ctx.mode || "fast",
        onDelta: ctx.onDelta,
      });
      return {
        ...result,
        openDrawer: true,
        speakResponse,
      };
    }

    if (name === "downloadCurrentVideo") {
      const url = await this.actions.getCurrentPlatformUrl();
      if (!url) {
        return { ok: false, openDrawer: true, speakResponse, text: "Chưa mở video nào để tải." };
      }
      const dl = await this.actions.startDownloadUrl(url);
      return {
        ok: true,
        openDrawer: false,
        speakResponse,
        text: `Đang tải video không logo: ${dl.title || url}`,
      };
    }

    if (name === "sendClipToStudio") {
      await this.actions.openToolView("studio");
      return { ok: true, openDrawer: false, speakResponse, text: "Đã mở PinePlay Studio." };
    }

    if (name === "quickCapture") {
      const saved = await this.actions.saveQuickIdea(args.note || "");
      return {
        ok: true,
        openDrawer: false,
        speakResponse,
        text: `Đã lưu nhanh ý tưởng: ${saved.note}`,
      };
    }

    if (name === "switchGoogleAccount") {
      const acc = await this.actions.switchAccount(args.target || "");
      return {
        ok: Boolean(acc),
        openDrawer: false,
        speakResponse,
        text: acc ? `Đã chuyển sang tài khoản ${acc.name || acc.email}.` : "Không tìm thấy tài khoản khớp.",
      };
    }

    if (name === "togglePiP") {
      await this.actions.togglePiP();
      return { ok: true, openDrawer: false, speakResponse, text: "Đã bật tắt cửa sổ nổi." };
    }

    if (name === "toggleLightMode") {
      const next = await this.actions.toggleLightMode();
      return {
        ok: true,
        openDrawer: false,
        speakResponse,
        text: next ? "Đã bật chế độ nhẹ." : "Đã tắt chế độ nhẹ.",
      };
    }

    if (name === "mediaControl") {
      await this.actions.controlMedia(args.action || "toggle");
      return { ok: true, openDrawer: false, speakResponse, text: "Đã thực hiện điều khiển phát." };
    }

    return { ok: false, openDrawer: false, speakResponse, text: "" };
  }
}

module.exports = {
  ToolsRouter,
  searchYouTubePublic,
  buildExtractionPrompt,
};
