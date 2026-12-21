const { parseLocalCommand, SAFE_AUTO_TOOLS } = require("./command-parser");
const { buildExtractionPrompt, getGeminiToolsDeclaration } = require("./gemini-client");
const {
  LocalRouter,
  stripAccents,
  isContrastive,
  isCodeOrMathPrompt,
  isPureMathOrBitrateQuery,
  isExplicitMediaSearchQuery,
  looksLikePcActionRequest,
  trySafeMathOrBitrateCalc,
} = require("./local-router");
const { ALL_NEW_ACTIONS, YELLOW_ACTIONS, formatYellowConfirmDetails } = require("../main/pc-executor");

const IMAGE_GEN_REQUEST_RE =
  /\b(?:tao|ve|thiet ke|sinh|dung|generate|create|draw)\s+(?:\d+\s+|mot\s+)?(?:anh|hinh(?:\s+anh)?|logo|thumbnail|banner|poster|avatar|image|picture)\b/;

function isImageGenerationRequest(userText) {
  const noAcc = stripAccents(userText);
  if (!noAcc) return false;
  return IMAGE_GEN_REQUEST_RE.test(noAcc);
}

function cleanImagePrompt(userText) {
  return String(userText || "")
    .trim()
    .replace(/\s*(?:trên|tren|bằng|bang|qua)\s+gemini(?:\s+web)?(?:\s*(?:rồi|roi|xong)\s*(?:gửi|gui)(?:\s+cho)?\s*(?:tôi|toi|mình|minh))?\s*[.!?]*$/i, "")
    .replace(/\s*(?:rồi|roi|xong)\s*(?:gửi|gui)(?:\s+cho)?\s*(?:tôi|toi|mình|minh)\s*[.!?]*$/i, "")
    .trim();
}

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
    this.localRouter = deps.localRouter || new LocalRouter();
  }

  async runMultiSearch(query, platforms = ["youtube", "tiktok", "facebook", "discord", "local"]) {
    const cleanQ = String(query || "").trim();
    if (!cleanQ) return [];
    const results = [];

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

  async _replyConversational({
    text = "",
    mode = "fast",
    chatBrainMode = "auto",
    history = [],
    contextText = "",
    signal = null,
    onDelta = null,
    triggerSource = "keyboard",
  }) {
    const cleanText = String(text || "").trim();
    const safeHistory = Array.isArray(history) ? history.slice(-8) : [];
    const historyBlock = safeHistory
      .filter((t) => t && typeof t.content === "string" && t.content.trim())
      .map((t) => `${t.role === "assistant" ? "Trợ lý" : "Người dùng"}: ${t.content.trim().slice(0, 1200)}`)
      .join("\n");
    const cloudPrompt = historyBlock
      ? `Lịch sử trò chuyện:\n${historyBlock}\n\nNgười dùng: ${cleanText}`
      : contextText
        ? `Ngữ cảnh hiện tại:\n${String(contextText).slice(0, 3000)}\n\nNgười dùng: ${cleanText}`
        : cleanText;

    const callCloud = async () => {
      try {
        const aiRes = await this.geminiClient.generate({
          mode: mode === "deep" ? "deep" : "fast",
          prompt: cloudPrompt,
          systemInstruction:
            "Bạn là Trợ lý PinePlay trực tuyến. Trò chuyện tự nhiên bằng tiếng Việt, lắng nghe và tiếp nhận thông tin người dùng cung cấp trong cuộc trò chuyện, trả lời ngắn gọn, rõ ràng, không dùng thuật ngữ kỹ thuật thừa.",
          onDelta,
        });
        return {
          ok: Boolean(aiRes.ok !== false),
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: aiRes.sourceLabel || "Trực tuyến",
          route: "cloud_chat",
          speakResponse: triggerSource === "voice",
          needsSetup: Boolean(aiRes.needsSetup),
          text: aiRes.text || "Chưa nhận được phản hồi trực tuyến.",
        };
      } catch {
        return {
          ok: false,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trực tuyến",
          route: "cloud_error",
          needsSetup: true,
          rawExcerpt: cleanText,
          text: "Dịch vụ Trực tuyến đang gặp sự cố tạm thời. Bạn hãy bấm Chuyển Gemini Web hoặc chọn Nâng cao trên máy.",
        };
      }
    };

    if (chatBrainMode === "cloud") {
      if (this.geminiClient.hasAnyAiCredential()) {
        return await callCloud();
      }
      return {
        ok: false,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Trực tuyến",
        route: "cloud_unconfigured",
        needsSetup: true,
        rawExcerpt: cleanText,
        text: "Bạn chưa đăng nhập Google đồng bộ hoặc chưa gắn khóa riêng. Hãy bấm mở Gemini Web để trò chuyện trực tuyến ngay.",
      };
    }

    if (
      this.localRouter &&
      this.localRouter.enabled &&
      (chatBrainMode === "local_pro" || chatBrainMode === "auto") &&
      typeof this.localRouter.chatLocalCodeMath === "function"
    ) {
      const chatRes = await this.localRouter.chatLocalCodeMath(cleanText, {
        signal,
        history: safeHistory,
        contextText,
      });
      if (chatRes && chatRes.ok) {
        return {
          ok: true,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          route: "local_chat",
          speakResponse: triggerSource === "voice",
          text: chatRes.text,
        };
      }
      if (chatRes && chatRes.aborted) {
        return {
          ok: false,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          route: "cancelled",
          text: "Đã dừng yêu cầu.",
        };
      }
    }

    if (this.geminiClient.hasAnyAiCredential()) {
      return await callCloud();
    }

    return {
      ok: false,
      openDrawer: true,
      responseKind: "chat",
      sourceLabel: "Trên máy",
      route: "chat_unavailable",
      needsSetup: true,
      rawExcerpt: cleanText,
      text: "Trợ lý trên máy hiện chưa sẵn sàng. Hãy bật mô hình trên máy, đăng nhập Google để dùng chế độ Trực tuyến, hoặc bấm mở Gemini Web nhé.",
    };
  }

  async handleInput({
    text = "",
    audio = null,
    activePlatform = "youtube",
    triggerSource = "keyboard",
    fromChatDrawer = false,
    contextText = "",
    history = [],
    sourceDevice = "pc",
    mode = "fast",
    chatBrainMode = "auto",
    signal = null,
    onDelta = null,
  }) {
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
        return this.executeToolCall(audioRes.functionCall, { triggerSource, activePlatform, mode, onDelta, sourceDevice });
      }
      const parsedSpoken = parseLocalCommand(audioRes.text || "", activePlatform);
      if (parsedSpoken) {
        return this.executeLocalResult(parsedSpoken, { triggerSource, activePlatform, mode, onDelta, sourceDevice });
      }
      return {
        ok: true,
        openDrawer: true,
        speakResponse: triggerSource === "voice",
        text: audioRes.text || "Mình chưa nghe rõ lệnh, bạn thử nói lại hoặc gõ trực tiếp nhé.",
      };
    }

    const trimmedText = String(text || "").trim();
    const chosenBrainMode = ["auto", "local_fast", "local_pro", "cloud"].includes(chatBrainMode)
      ? chatBrainMode
      : "auto";
    const hasLocalRouter = Boolean(this.localRouter && this.localRouter.enabled && trimmedText);
    const pre = hasLocalRouter ? this.localRouter.preRoute(trimmedText) : { decision: null, route: null };
    const contrastive = hasLocalRouter ? isContrastive(stripAccents(trimmedText)) : false;

    // Always apply hard red-tier safety gate before routing to cloud or local
    if (hasLocalRouter && pre.decision && pre.route === "guard_unsupported") {
      const routed = await this.localRouter.route(trimmedText, {
        sessionId: activePlatform || null,
        sourceApp: sourceDevice === "mobile" ? "pineplay-ios" : "pineplay-desktop",
        sourceDevice,
        chatBrainMode: chosenBrainMode,
        signal,
        extra: { activePlatform, triggerSource, mode, chatBrainMode: chosenBrainMode },
      });
      return this.executeLocalRouterDecision(routed.decision, routed.meta, {
        triggerSource,
        activePlatform,
        mode,
        chatBrainMode: chosenBrainMode,
        signal,
        onDelta,
        sourceDevice,
        originalText: trimmedText,
      });
    }

    // Smooth image generation handoff straight to Gemini Web (skip tiny local router/404 text endpoints)
    if (trimmedText && isImageGenerationRequest(trimmedText) && typeof this.actions.handoffToGeminiWeb === "function") {
      const cleanedPrompt = cleanImagePrompt(trimmedText) || trimmedText;
      await this.actions.handoffToGeminiWeb(cleanedPrompt, { autoSubmit: true });
      return {
        ok: true,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Gemini Web",
        route: "gemini_image_handoff",
        rawExcerpt: cleanedPrompt,
        speakResponse: triggerSource === "voice",
        text: `Đã chuyển yêu cầu tạo ảnh sang Gemini Web và điền sẵn nội dung: "${cleanedPrompt}". Nếu Gemini Web chưa đăng nhập, bạn chỉ cần bấm Đăng nhập 1 lần để tạo và tải ảnh trực tiếp.`,
      };
    }

    // Explicit Cloud mode -> Gemini Cloud (conversational, never hijacked by Omnibox search)
    if (chosenBrainMode === "cloud" && trimmedText) {
      if (fromChatDrawer) {
        return this._replyConversational({
          text: trimmedText,
          mode,
          chatBrainMode: "cloud",
          history,
          contextText,
          signal,
          onDelta,
          triggerSource,
        });
      }
      if (this.geminiClient.hasAnyAiCredential()) {
        const aiRes = await this.geminiClient.generate({
          mode: mode === "deep" ? "deep" : "fast",
          prompt: trimmedText,
          systemInstruction:
            "Bạn là Trợ lý PinePlay trực tuyến. Trả lời bằng tiếng Việt rõ ràng, ngắn gọn, không dùng thuật ngữ kỹ thuật thừa.",
          tools: getGeminiToolsDeclaration(),
          onDelta,
        });
        if (aiRes.functionCall && SAFE_AUTO_TOOLS.includes(aiRes.functionCall.name)) {
          return this.executeToolCall(aiRes.functionCall, { triggerSource, activePlatform, mode, onDelta, sourceDevice });
        }
        return {
          ok: Boolean(aiRes.ok !== false),
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trực tuyến",
          route: "cloud_direct",
          speakResponse: triggerSource === "voice",
          needsSetup: Boolean(aiRes.needsSetup),
          text: aiRes.text || "Chưa nhận được phản hồi trực tuyến.",
        };
      }
      return {
        ok: false,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Trực tuyến",
        needsSetup: true,
        rawExcerpt: trimmedText,
        text: "Bạn chưa đăng nhập Google đồng bộ hoặc chưa gắn khóa riêng. Hãy bấm mở Gemini Web để hỏi ngay.",
      };
    }

    // Guardrail 2 (math_bitrate): in auto mode keep pure math/bitrate off 8B think:false
    if (chosenBrainMode === "auto" && trimmedText && isPureMathOrBitrateQuery(trimmedText)) {
      if (this.geminiClient.hasAnyAiCredential()) {
        const aiRes = await this.geminiClient.generate({
          mode: "fast",
          prompt: trimmedText,
          systemInstruction:
            "Bạn là trợ lý tính toán chính xác. Trình bày từng bước ngắn gọn và đáp số rõ ràng bằng tiếng Việt.",
          onDelta,
        });
        return {
          ok: Boolean(aiRes.ok !== false),
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trực tuyến",
          route: "cloud_math",
          speakResponse: triggerSource === "voice",
          text: aiRes.text || "",
        };
      }
      const calc = trySafeMathOrBitrateCalc(trimmedText);
      if (calc) {
        return {
          ok: true,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          route: "safe_math_calc",
          speakResponse: triggerSource === "voice",
          text: calc.text,
        };
      }
      return {
        ok: true,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Trực tuyến",
        route: "math_handoff_web",
        needsSetup: true,
        rawExcerpt: trimmedText,
        text: `Câu hỏi tính toán nhiều bước nên được xử lý trực tuyến để tránh sai số.\n\nGợi ý hỏi Gemini Web:\n${trimmedText}`,
      };
    }

    // Strict chat drawer isolation: NEVER fall through to Omnibox multiSearch unless user explicitly asks to search media
    if (fromChatDrawer && trimmedText) {
      const explicitMediaSearch = isExplicitMediaSearchQuery(trimmedText);
      const localCmd = !contrastive ? parseLocalCommand(trimmedText, activePlatform) : null;
      if (localCmd && localCmd.blockedBySafety) {
        return this.executeLocalResult(localCmd, {
          triggerSource,
          activePlatform,
          mode,
          onDelta,
          sourceDevice,
          originalText: trimmedText,
        });
      }
      if (explicitMediaSearch && localCmd && localCmd.tool === "multiSearch") {
        const res = await this.executeLocalResult(localCmd, {
          triggerSource,
          activePlatform,
          mode,
          onDelta,
          sourceDevice,
          originalText: trimmedText,
        });
        return { ...res, allowSpotlightFromDrawer: true };
      }
      if (localCmd && localCmd.tool !== "multiSearch") {
        return this.executeLocalResult(localCmd, {
          triggerSource,
          activePlatform,
          mode,
          onDelta,
          sourceDevice,
          originalText: trimmedText,
        });
      }
      if (hasLocalRouter && pre.decision) {
        const routed = await this.localRouter.route(trimmedText, {
          sessionId: activePlatform || null,
          sourceApp: sourceDevice === "mobile" ? "pineplay-ios" : "pineplay-desktop",
          sourceDevice,
          chatBrainMode: chosenBrainMode,
          signal,
          extra: { activePlatform, triggerSource, mode, chatBrainMode: chosenBrainMode },
        });
        const gateRes = await this.executeLocalRouterDecision(routed.decision, routed.meta, {
          triggerSource,
          activePlatform,
          mode,
          chatBrainMode: chosenBrainMode,
          signal,
          onDelta,
          sourceDevice,
          originalText: trimmedText,
        });
        if (gateRes) return gateRes;
      }
      if (hasLocalRouter && (looksLikePcActionRequest(trimmedText) || contrastive)) {
        const routed = await this.localRouter.route(trimmedText, {
          sessionId: activePlatform || null,
          sourceApp: sourceDevice === "mobile" ? "pineplay-ios" : "pineplay-desktop",
          sourceDevice,
          chatBrainMode: chosenBrainMode,
          signal,
          extra: { activePlatform, triggerSource, mode, chatBrainMode: chosenBrainMode },
        });
        if (routed.decision && routed.decision.action !== "clarify") {
          const actionRes = await this.executeLocalRouterDecision(routed.decision, routed.meta, {
            triggerSource,
            activePlatform,
            mode,
            chatBrainMode: chosenBrainMode,
            signal,
            onDelta,
            sourceDevice,
            originalText: trimmedText,
          });
          if (actionRes) return actionRes;
        }
      }
      return this._replyConversational({
        text: trimmedText,
        mode,
        chatBrainMode: chosenBrainMode,
        history,
        contextText,
        signal,
        onDelta,
        triggerSource,
      });
    }

    if (hasLocalRouter && pre.decision) {
      const routed = await this.localRouter.route(trimmedText, {
        sessionId: activePlatform || null,
        sourceApp: sourceDevice === "mobile" ? "pineplay-ios" : "pineplay-desktop",
        sourceDevice,
        chatBrainMode: chosenBrainMode,
        signal,
        extra: { activePlatform, triggerSource, mode, chatBrainMode: chosenBrainMode },
      });
      const gateRes = await this.executeLocalRouterDecision(routed.decision, routed.meta, {
        triggerSource,
        activePlatform,
        mode,
        chatBrainMode: chosenBrainMode,
        signal,
        onDelta,
        sourceDevice,
        originalText: trimmedText,
      });
      if (gateRes) return gateRes;
    }

    if (!contrastive) {
      const local = parseLocalCommand(text, activePlatform);
      if (local) {
        return this.executeLocalResult(local, { triggerSource, activePlatform, mode, onDelta, sourceDevice, originalText: text });
      }
    }

    // Direct local CODE_MATH chat when user selects local_pro for code/general questions
    if (
      hasLocalRouter &&
      chosenBrainMode === "local_pro" &&
      isCodeOrMathPrompt(trimmedText) &&
      typeof this.localRouter.chatLocalCodeMath === "function"
    ) {
      const chatRes = await this.localRouter.chatLocalCodeMath(trimmedText, { signal });
      if (chatRes.ok) {
        return {
          ok: true,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          route: "local_pro_chat",
          speakResponse: triggerSource === "voice",
          text: chatRes.text,
        };
      }
      if (chatRes.aborted) {
        return {
          ok: false,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          route: "cancelled",
          text: "Đã dừng yêu cầu.",
        };
      }
    }

    if (hasLocalRouter && (contrastive || trimmedText.split(/\s+/).filter(Boolean).length >= 3)) {
      const routed = await this.localRouter.route(trimmedText, {
        sessionId: activePlatform || null,
        sourceApp: sourceDevice === "mobile" ? "pineplay-ios" : "pineplay-desktop",
        sourceDevice,
        chatBrainMode: chosenBrainMode,
        signal,
        extra: { activePlatform, triggerSource, mode, chatBrainMode: chosenBrainMode },
      });
      const tier2Res = await this.executeLocalRouterDecision(routed.decision, routed.meta, {
        triggerSource,
        activePlatform,
        mode,
        chatBrainMode: chosenBrainMode,
        signal,
        onDelta,
        sourceDevice,
        originalText: trimmedText,
      });
      if (tier2Res) return tier2Res;
    }

    if (this.geminiClient.hasAnyAiCredential() && trimmedText.split(/\s+/).length >= 4) {
      const aiRes = await this.geminiClient.generate({
        mode,
        prompt: text,
        systemInstruction:
          "Bạn là trợ lý gọn nhẹ trong PinePlay PC. Trả lời bằng tiếng Việt đời thường, không dùng thuật ngữ kỹ thuật.",
        tools: getGeminiToolsDeclaration(),
        onDelta,
      });
      if (aiRes.functionCall && SAFE_AUTO_TOOLS.includes(aiRes.functionCall.name)) {
        return this.executeToolCall(aiRes.functionCall, { triggerSource, activePlatform, mode, onDelta, sourceDevice });
      }
      return {
        ok: true,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Trực tuyến",
        speakResponse: triggerSource === "voice",
        text: aiRes.text || "",
      };
    }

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
        return { ok: true, openDrawer: true, speakResponse, text: summary };
      }
      return { ok: true, openDrawer: false, speakResponse, text: `Đã chuyển sang ${platform}.` };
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
      return { ...result, openDrawer: true, speakResponse };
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
      return { ok: true, openDrawer: false, speakResponse, text: `Đã lưu nhanh ý tưởng: ${saved.note}` };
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
      return { ok: true, openDrawer: false, speakResponse, text: next ? "Đã bật chế độ nhẹ." : "Đã tắt chế độ nhẹ." };
    }
    if (name === "mediaControl") {
      await this.actions.controlMedia(args.action || "toggle");
      return { ok: true, openDrawer: false, speakResponse, text: "Đã thực hiện điều khiển phát." };
    }
    return { ok: false, openDrawer: false, speakResponse, text: "" };
  }

  async executeLocalRouterDecision(decision, meta, ctx) {
    const speakResponse = ctx.triggerSource === "voice";
    const sourceDevice = ctx.sourceDevice === "mobile" ? "mobile" : "pc";
    const action = decision.action;
    const args = decision.args || {};
    const base = {
      logId: meta.log_id,
      route: meta.route,
      hwTier: meta.hw_tier,
      brainMode: meta.brain_mode,
      statusLabel: meta.status_label,
      sourceLabel: meta.model === "none" ? "Trực tuyến" : "Trên máy",
      downgradedReason: meta.downgraded_reason || null,
      sourceDevice,
      routerDecision: decision,
      speakResponse,
    };

    if (action === "unsupported") {
      return {
        ...base,
        ok: false,
        blocked: true,
        responseKind: "red_blocked",
        actionName: action,
        openDrawer: true,
        text: args.reason || "Yêu cầu nằm ngoài phạm vi hỗ trợ của PinePlay.",
      };
    }

    if (action === "clarify") {
      if (meta.route === "llm_error") return null;
      if (meta.route === "cancelled") {
        return {
          ...base,
          ok: false,
          responseKind: "chat",
          openDrawer: true,
          text: args.question || "Đã dừng yêu cầu.",
        };
      }
      // In local_pro mode, allow offline direct chat when router asks clarify on general questions
      if (
        ctx.chatBrainMode === "local_pro" &&
        meta.route === "llm" &&
        this.localRouter &&
        typeof this.localRouter.chatLocalCodeMath === "function" &&
        (ctx.originalText || "").trim().length >= 6
      ) {
        const chatRes = await this.localRouter.chatLocalCodeMath(ctx.originalText, { signal: ctx.signal });
        if (chatRes.ok) {
          return {
            ...base,
            ok: true,
            openDrawer: true,
            responseKind: "chat",
            sourceLabel: "Trên máy",
            route: "local_pro_chat",
            text: chatRes.text,
          };
        }
      }
      const noAcc = stripAccents(ctx.originalText || "");
      const looksLikeQuestion =
        (ctx.originalText || "").includes("?") ||
        /\b(?:la gi|tai sao|vi sao|nhu the nao|o dau|khi nao|ai la|so sanh|giai thich)\b/.test(noAcc);
      if (meta.route === "llm" && this.geminiClient.hasAnyAiCredential() && looksLikeQuestion) {
        return null;
      }
      return {
        ...base,
        ok: false,
        responseKind: "chat",
        openDrawer: true,
        text: args.question || "Mình chưa đọc rõ yêu cầu, bạn diễn đạt lại ngắn gọn hơn nhé.",
      };
    }

    // Never auto-run yellow actions (legacy or new 9 yellow PC actions)
    if (decision.requires_confirm || YELLOW_ACTIONS.has(action)) {
      const confirmDetails = formatYellowConfirmDetails(action, args, sourceDevice);
      const pendingAction = {
        ...decision,
        action,
        args,
        requires_confirm: true,
        source_device: sourceDevice,
      };
      return {
        ...base,
        ok: true,
        openDrawer: true,
        responseKind: "yellow_confirm",
        actionName: action,
        requiresConfirm: true,
        pendingAction,
        confirmDetails,
        text: confirmDetails,
      };
    }

    // New green PC actions (auto-run via pc-executor when wired)
    if (action === "delegate_cloud") {
      if (meta.safe_calc && meta.safe_calc.text) {
        return {
          ...base,
          ok: true,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trên máy",
          text: meta.safe_calc.text,
        };
      }
      const target = args.target === "claude_code" ? "claude_code" : "gemini_web";
      const prepared = args.prepared_prompt || ctx.originalText || "";
      if (target === "gemini_web") {
        return {
          ...base,
          ok: true,
          openDrawer: true,
          responseKind: "chat",
          sourceLabel: "Trực tuyến",
          needsSetup: true,
          rawExcerpt: prepared,
          text: `${args.reason || "Chuyển yêu cầu sang Gemini Web để giữ máy nhẹ."}\n\nGợi ý hỏi Gemini Web:\n${prepared}`,
        };
      }
      return {
        ...base,
        ok: true,
        openDrawer: true,
        responseKind: "chat",
        sourceLabel: "Trực tuyến",
        rawExcerpt: prepared,
        text: `Đề xuất chuyển sang Claude Code: ${args.reason || ""}\n\nNội dung gợi ý:\n${prepared}`,
      };
    }

    if (ALL_NEW_ACTIONS.has(action)) {
      if (typeof this.actions.executePcAction === "function") {
        const res = await this.actions.executePcAction(action, args, { confirmed: false, sourceDevice });
        if (action === "fs_read_file" && res && res.ok && this.localRouter && typeof this.localRouter.markFileRead === "function") {
          this.localRouter.markFileRead(args.path);
        }
        const blocked = Boolean(res && res.blocked);
        const prefix =
          meta.downgraded_reason === "read_before_edit"
            ? "Đã tự động đọc tệp trước khi đề xuất chỉnh sửa.\n\n"
            : "";
        return {
          ...base,
          ...res,
          responseKind: blocked ? "red_blocked" : "green_action",
          actionName: action,
          actionOutput: `${prefix}${res && res.text ? res.text : ""}`,
          text: `${prefix}${res && res.text ? res.text : ""}`,
          openDrawer: true,
        };
      }
      return {
        ...base,
        ok: false,
        responseKind: "chat",
        actionName: action,
        openDrawer: true,
        text: `Đã nhận lệnh ${action}, nhưng bộ thực thi cục bộ chưa được nối.`,
      };
    }

    if (action === "free_memory") {
      if (typeof this.actions.freeAiMemory === "function") {
        await this.actions.freeAiMemory();
      }
      return {
        ...base,
        ok: true,
        openDrawer: false,
        responseKind: "green_action",
        actionName: "free_memory",
        text: "Đã giải phóng bộ nhớ mô hình trên máy.",
      };
    }

    if (action === "play_pause") {
      await this.actions.controlMedia("toggle");
      return { ...base, ok: true, openDrawer: false, text: "Đã tạm dừng / tiếp tục phát." };
    }
    if (action === "next_video") {
      await this.actions.controlMedia("next");
      return { ...base, ok: true, openDrawer: false, text: "Đã chuyển sang video tiếp theo." };
    }
    if (action === "seek") {
      const sec = Number(args.seconds || 0);
      await this.actions.controlMedia("seekRel", sec);
      return { ...base, ok: true, openDrawer: false, text: `Đã tua ${sec >= 0 ? "+" : ""}${sec} giây.` };
    }
    if (action === "mute") {
      await this.actions.controlMedia("mute");
      return { ...base, ok: true, openDrawer: false, text: "Đã bật / tắt tiếng video." };
    }
    if (action === "set_volume") {
      const pct = Math.max(0, Math.min(100, Number(args.percent ?? 100)));
      await this.actions.controlMedia("setVolume", pct);
      return { ...base, ok: true, openDrawer: false, text: `Đã đặt âm lượng ${pct}%.` };
    }
    if (action === "toggle_pip") {
      const res = await this.executeToolCall({ name: "togglePiP", args: {} }, ctx);
      return { ...base, ...res };
    }
    if (action === "toggle_light_mode") {
      const res = await this.executeToolCall({ name: "toggleLightMode", args: {} }, ctx);
      return { ...base, ...res };
    }
    if (action === "summarize_current") {
      const res = await this.executeToolCall({ name: "summarizeActiveContent", args: {} }, ctx);
      return { ...base, ...res };
    }
    if (action === "search_youtube") {
      const res = await this.executeToolCall(
        { name: "multiSearch", args: { query: args.query || ctx.originalText, platforms: ["youtube"] } },
        ctx
      );
      return { ...base, ...res };
    }
    if (action === "push_to_script") {
      const saved = await this.actions.saveQuickIdea(ctx.originalText || "");
      return { ...base, ok: true, openDrawer: false, text: `Đã lưu ý tưởng sang mục kịch bản: ${saved.note || ""}` };
    }
    // Patch v0.6 (a): map "music" section to ("youtube", "https://music.youtube.com")
    if (action === "switch_section") {
      const sec = String(args.section || "youtube");
      if (sec === "music") {
        await this.actions.switchToPlatform("youtube", "https://music.youtube.com");
      } else if (sec === "gemini_web") {
        await this.actions.switchToPlatform("gemini");
      } else if (sec === "studio") {
        await this.actions.openToolView("studio");
      } else if (sec === "script") {
        await this.actions.openToolView("scripts");
      } else if (sec === "downloads") {
        await this.actions.openToolView("downloads");
      } else {
        await this.actions.switchToPlatform(sec);
      }
      return { ...base, ok: true, openDrawer: false, text: `Đã chuyển sang mục ${sec}.` };
    }
    // Patch v0.6 (a): map music.youtube.com to "youtube" and forward URL
    if (action === "open_allowed_url") {
      const url = String(args.url || "");
      let target = "youtube";
      try {
        const h = new URL(url).hostname.toLowerCase();
        if (h.includes("gemini.google.com")) target = "gemini";
        else if (h.includes("music.youtube.com")) target = "youtube";
        else if (h.includes("messenger.com")) target = "messenger";
        else if (h.includes("facebook.com")) target = "facebook";
        else if (h.includes("discord.com")) target = "discord";
      } catch {
        // fallback to youtube
      }
      await this.actions.switchToPlatform(target, url);
      return { ...base, ok: true, openDrawer: false, text: `Đã mở ${target} (${url}).` };
    }
    if (action === "cancel_job") {
      if (typeof this.actions.cancelStudioJob === "function") {
        await this.actions.cancelStudioJob();
        return { ...base, ok: true, openDrawer: false, text: "Đã gửi yêu cầu hủy tác vụ xuất video." };
      }
      return { ...base, ok: false, openDrawer: true, text: "Chưa nối handler hủy tác vụ render." };
    }
    if (action === "list_workspace_files" && typeof this.actions.listWorkspaceFiles === "function") {
      const info = await this.actions.listWorkspaceFiles();
      const dlCount = Array.isArray(info?.downloads) ? info.downloads.length : 0;
      const clCount = Array.isArray(info?.clips) ? info.clips.length : 0;
      return {
        ...base,
        ok: true,
        openDrawer: true,
        text: `Đang có ${dlCount} file tải về và ${clCount} clip trong Studio.`,
      };
    }
    if (["open_gemini_web_with_prompt", "stage_context_for_gemini", "prepare_clip_for_gemini"].includes(action)) {
      await this.actions.switchToPlatform("gemini");
      const pp = args.prepared_prompt || ctx.originalText || "";
      return {
        ...base,
        ok: true,
        openDrawer: true,
        rawExcerpt: pp,
        text: `Đã mở Gemini Web (định tuyến: ${action}). Prompt sẵn dùng:\n${pp}`,
      };
    }
    if (
      [
        "run_edit_recipe", "generate_subtitles", "detect_video_scenes",
        "make_ken_burns_clip", "build_thumbnail_draft", "create_thumbnail_candidates",
        "export_contact_sheet", "replace_segment_with_latest_gemini_clip",
      ].includes(action)
    ) {
      await this.actions.openToolView("studio");
      return {
        ...base,
        ok: true,
        openDrawer: true,
        text: `Đã định tuyến ${action} (${JSON.stringify(args)}) và mở PinePlay Studio.`,
      };
    }

    return {
      ...base,
      ok: true,
      openDrawer: true,
      text: `Đã định tuyến lệnh ${action} (${JSON.stringify(args)}), nhưng thao tác này chưa có handler thực thi trên bản PC.`,
    };
  }
}

module.exports = {
  ToolsRouter,
  searchYouTubePublic,
  buildExtractionPrompt,
};
