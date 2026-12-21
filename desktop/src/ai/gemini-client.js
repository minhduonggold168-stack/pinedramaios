const { AI_MODELS, AI_MODEL_FALLBACKS, BRIDGE_BASE_URL } = require("../config/app-config");
const { SAFE_AUTO_TOOLS } = require("./command-parser");

function buildExtractionPrompt(kind, meta = {}) {
  const header = `Ngữ cảnh trang: ${meta.platform || "web"} | Tiêu đề: ${meta.title || ""} | Đường dẫn: ${meta.url || ""}`;
  if (kind === "story") {
    return `${header}

Bạn là trợ lý sáng tạo nội dung. Hãy bóc tách truyện/tiểu thuyết/kể chuyện dài thành các phần rõ ràng bằng tiếng Việt tự nhiên:
1. Tóm tắt mạch truyện (ngắn gọn, dễ hiểu).
2. Danh sách nhân vật (tên, vai trò, ngoại hình, trang phục, tính cách).
3. Bối cảnh & thời đại (không gian, ánh sáng, đạo cụ đặc trưng, tông màu chủ đạo).
4. Cao trào chính.
5. Gợi ý 3-5 cảnh chuyển thể ngắn kèm mô tả tạo ảnh/video AI giữ đồng nhất nhân vật & bối cảnh.`;
  }
  if (kind === "video") {
    return `${header}

Bạn là trợ lý làm video ngắn chuyên nghiệp. Hãy phân tích nội dung video này bằng tiếng Việt dễ hiểu:
1. Câu mở đầu thu hút (Hook) trong 3 giây đầu.
2. Cách giữ nhịp người xem.
3. Các ý chính theo mốc thời gian.
4. Gợi ý làm lại theo phong cách riêng + 3 mẫu mô tả & thẻ tìm kiếm cho YouTube Shorts, TikTok, Facebook Reels.`;
  }
  return `${header}

Hãy bóc tách nội dung thảo luận/tin tức sau bằng tiếng Việt ngắn gọn:
1. Tóm tắt nhanh trong 3 dòng.
2. Tách biệt: Dữ kiện đã xác thực vs Quan điểm / Bình luận trái chiều nổi bật.
3. Gợi ý 2 góc khai thác làm video/bài viết mới.`;
}

function getGeminiToolsDeclaration() {
  return [
    {
      functionDeclarations: [
        {
          name: "openPlatform",
          description: "Mở nền tảng trong PinePlay PC (youtube, tiktok, facebook, messenger, discord, gemini) và đọc tin chưa đọc nếu cần.",
          parameters: {
            type: "OBJECT",
            properties: {
              platform: { type: "STRING" },
              readUnread: { type: "BOOLEAN" },
            },
            required: ["platform"],
          },
        },
        {
          name: "multiSearch",
          description: "Tìm kiếm cùng lúc trên YouTube, TikTok, Facebook, Discord và dữ liệu đã lưu cục bộ.",
          parameters: {
            type: "OBJECT",
            properties: {
              query: { type: "STRING" },
              platforms: { type: "ARRAY", items: { type: "STRING" } },
            },
            required: ["query"],
          },
        },
        {
          name: "summarizeActiveContent",
          description: "Tóm tắt và bóc tách nội dung đang xem.",
          parameters: {
            type: "OBJECT",
            properties: {
              targetPlatform: { type: "STRING" },
            },
          },
        },
        {
          name: "downloadCurrentVideo",
          description: "Tải video hiện tại không logo về thư mục TaiVe.",
          parameters: { type: "OBJECT", properties: {} },
        },
        {
          name: "sendClipToStudio",
          description: "Chuyển clip gần nhất sang PinePlay Studio để cắt ghép/che mờ.",
          parameters: { type: "OBJECT", properties: {} },
        },
        {
          name: "quickCapture",
          description: "Lưu nhanh ý tưởng/ghi chú.",
          parameters: {
            type: "OBJECT",
            properties: { note: { type: "STRING" } },
            required: ["note"],
          },
        },
        {
          name: "switchGoogleAccount",
          description: "Chuyển đổi tài khoản Google đang dùng (G1, G2...).",
          parameters: {
            type: "OBJECT",
            properties: { target: { type: "STRING" } },
            required: ["target"],
          },
        },
        {
          name: "togglePiP",
          description: "Bật hoặc tắt cửa sổ nổi thu nhỏ video.",
          parameters: { type: "OBJECT", properties: {} },
        },
        {
          name: "toggleLightMode",
          description: "Bật hoặc tắt chế độ nhẹ khi chơi game/quay màn hình.",
          parameters: { type: "OBJECT", properties: {} },
        },
        {
          name: "mediaControl",
          description: "Điều khiển phát/tạm dừng/bài tiếp/bài trước.",
          parameters: {
            type: "OBJECT",
            properties: { action: { type: "STRING" } },
            required: ["action"],
          },
        },
      ],
    },
  ];
}

class GeminiClient {
  constructor(accountStore, options = {}) {
    this.accountStore = accountStore;
    this.bridgeUrl = String(options.bridgeUrl || BRIDGE_BASE_URL).replace(/\/+$/, "");
    this.fetchImpl = options.fetchImpl || fetch;
  }

  hasAnyAiCredential() {
    const personalKey = this.accountStore.getPersonalGeminiKey();
    const sessionToken = this.accountStore.getActiveSessionToken();
    return Boolean(personalKey || sessionToken);
  }

  getActiveModel(mode = "fast") {
    const settings = this.accountStore.getPublicSettings();
    if (mode === "deep") {
      return settings.aiModelDeep || AI_MODELS.deep;
    }
    return settings.aiModelFast || AI_MODELS.fast;
  }

  getCandidateModels(mode = "fast") {
    const kind = mode === "deep" ? "deep" : "fast";
    const fallbacks = (AI_MODEL_FALLBACKS && AI_MODEL_FALLBACKS[kind]) || [AI_MODELS[kind]];
    const preferred = this.getActiveModel(kind);
    const out = [];
    for (const m of [preferred, ...fallbacks]) {
      const clean = String(m || "").trim();
      if (clean && !out.includes(clean)) out.push(clean);
    }
    return out;
  }

  async _discoverAvailableModel(personalKey, mode = "fast") {
    try {
      const listRes = await this.fetchImpl("https://generativelanguage.googleapis.com/v1beta/models", {
        method: "GET",
        headers: { "x-goog-api-key": personalKey },
      });
      if (!listRes || !listRes.ok) return "";
      const data = await listRes.json().catch(() => null);
      const models = Array.isArray(data?.models) ? data.models : [];
      const usable = models
        .filter((m) => Array.isArray(m?.supportedGenerationMethods) && m.supportedGenerationMethods.includes("generateContent"))
        .map((m) => String(m.name || "").replace(/^models\//, "").trim())
        .filter(Boolean);
      const wantPro = mode === "deep";
      const preferredHit = usable.find((n) => (wantPro ? /pro/i.test(n) : /flash/i.test(n)) && !/image|tts|audio|embedding/i.test(n));
      return preferredHit || usable.find((n) => !/image|tts|audio|embedding/i.test(n)) || "";
    } catch {
      return "";
    }
  }

  async generate({
    prompt = "",
    systemInstruction = "",
    images = [],
    audio = null,
    mode = "fast",
    tools = null,
    onDelta = null,
  }) {
    const personalKey = this.accountStore.getPersonalGeminiKey();
    const sessionToken = this.accountStore.getActiveSessionToken();
    if (!personalKey && !sessionToken) {
      return {
        ok: false,
        needsSetup: true,
        sourceLabel: "Trực tuyến",
        text: "Chưa gắn khóa Google AI Studio cá nhân và chưa đăng nhập tài khoản Google đồng bộ. Bạn có thể mở nhanh bằng Gemini Web chỉ với 1 bấm.",
      };
    }

    const parts = [];
    if (prompt && String(prompt).trim()) {
      parts.push({ text: String(prompt).trim() });
    }
    for (const img of (images || []).slice(0, 4)) {
      if (img && img.data) {
        parts.push({
          inlineData: {
            mimeType: img.mimeType || "image/png",
            data: img.data,
          },
        });
      }
    }
    if (audio && audio.data) {
      parts.push({
        inlineData: {
          mimeType: audio.mimeType || "audio/webm",
          data: audio.data,
        },
      });
    }

    const payload = { contents: [{ role: "user", parts }] };
    if (systemInstruction) {
      payload.systemInstruction = { parts: [{ text: systemInstruction }] };
    }
    if (tools && Array.isArray(tools) && tools.length > 0) {
      payload.tools = tools;
    }

    let response;
    let lastErrBody = "";
    const callPersonalModel = async (modelName) => {
      const endpoint = `https://generativelanguage.googleapis.com/v1beta/models/${encodeURIComponent(
        modelName
      )}:streamGenerateContent?alt=sse`;
      return this.fetchImpl(endpoint, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": personalKey,
        },
        body: JSON.stringify(payload),
      });
    };

    try {
      if (personalKey) {
        const candidates = this.getCandidateModels(mode);
        let triedDiscovery = false;
        for (let i = 0; i < candidates.length; i += 1) {
          response = await callPersonalModel(candidates[i]);
          if (response && response.ok && response.body) break;
          lastErrBody = response ? await response.text().catch(() => "") : "";
          const isModelGone =
            response &&
            (response.status === 404 || /no longer available|not found/i.test(lastErrBody));
          if (!isModelGone) break;
          if (i === candidates.length - 1 && !triedDiscovery) {
            triedDiscovery = true;
            const discovered = await this._discoverAvailableModel(personalKey, mode);
            if (discovered && !candidates.includes(discovered)) {
              candidates.push(discovered);
            }
          }
        }
      } else {
        response = await this.fetchImpl(`${this.bridgeUrl}/ai/gemini`, {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            Authorization: `Bearer ${sessionToken}`,
          },
          body: JSON.stringify({
            mode,
            prompt,
            images,
            audio,
            systemInstruction,
            tools,
          }),
        });
        if (!response || !response.ok || !response.body) {
          lastErrBody = response ? await response.text().catch(() => "") : "";
        }
      }
    } catch {
      return {
        ok: false,
        needsSetup: true,
        sourceLabel: "Trực tuyến",
        text: "Không kết nối được dịch vụ Trực tuyến lúc này. Bạn hãy thử lại, bấm Chuyển Gemini Web hoặc chọn Nâng cao trên máy.",
      };
    }

    if (!response || !response.ok || !response.body) {
      const status = response ? response.status : 0;
      if (status === 429) {
        return {
          ok: false,
          needsSetup: true,
          rateLimited: true,
          sourceLabel: "Trực tuyến",
          text: "Bạn đang hỏi quá nhanh (chạm giới hạn tạm thời). Hãy đợi vài chục giây hoặc bấm Chuyển Gemini Web để tiếp tục miễn phí ngay.",
        };
      }
      if (status === 503 || status === 401 || status === 403) {
        return {
          ok: false,
          needsSetup: true,
          sourceLabel: "Trực tuyến",
          text: "Trợ lý dùng chung tạm chưa sẵn sàng. Bấm Chuyển Gemini Web để phân tích trực tiếp bằng tài khoản của bạn hoặc gắn khóa cá nhân trong Tùy chọn nâng cao.",
        };
      }
      return {
        ok: false,
        needsSetup: true,
        sourceLabel: "Trực tuyến",
        text:
          status === 404 || /no longer available|not found/i.test(lastErrBody)
            ? "Dịch vụ Trực tuyến hiện không hỗ trợ mô hình hoặc khóa này. Hãy bấm Chuyển Gemini Web hoặc chọn chế độ Nâng cao trên máy."
            : "Dịch vụ Trực tuyến đang gặp sự cố tạm thời. Hãy bấm Chuyển Gemini Web hoặc chọn chế độ Nâng cao trên máy.",
      };
    }

    let fullText = "";
    let functionCall = null;
    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";

    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop() || "";
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed.startsWith("data:")) continue;
        const jsonText = trimmed.slice(5).trim();
        if (!jsonText || jsonText === "[DONE]") continue;
        try {
          const parsed = JSON.parse(jsonText);
          const candidateParts = parsed?.candidates?.[0]?.content?.parts || [];
          for (const part of candidateParts) {
            if (typeof part.text === "string" && part.text) {
              fullText += part.text;
              if (onDelta) onDelta(part.text, fullText);
            }
            if (part.functionCall && SAFE_AUTO_TOOLS.includes(part.functionCall.name)) {
              functionCall = part.functionCall;
            }
          }
        } catch {
          // ignore partial SSE event
        }
      }
    }

    return {
      ok: true,
      text: fullText.trim(),
      functionCall,
    };
  }
}

module.exports = {
  GeminiClient,
  buildExtractionPrompt,
  getGeminiToolsDeclaration,
};
