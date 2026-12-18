const SAFE_AUTO_TOOLS = [
  "openPlatform",
  "multiSearch",
  "summarizeActiveContent",
  "downloadCurrentVideo",
  "sendClipToStudio",
  "quickCapture",
  "switchGoogleAccount",
  "togglePiP",
  "toggleLightMode",
  "mediaControl",
];

// Hard safety boundary: AI NEVER auto-sends messages, auto-posts, or auto-deletes data.
const BLOCKED_AUTO_ACTIONS = ["sendMessage", "postContent", "deleteData"];

function normalizeCommandText(rawText) {
  return String(rawText || "")
    .trim()
    .replace(/\s+/g, " ");
}

function detectSafetyBlock(rawText) {
  const lower = normalizeCommandText(rawText).toLowerCase();
  if (!lower) return null;

  const isSendMessageIntent =
    /^(?:hay\s+|hãy\s+|giup\s+|giúp\s+)?(?:gui|gửi|nhan|nhắn|tra\s*loi|trả\s*lời|rep)\s+(?:tin\s*(?:nhan|nhắn)?\s*)?(?:cho|toi|tới|len|lên)\b/.test(
      lower
    ) ||
    /(?:gui|gửi|nhan|nhắn)\s+(?:tin\s*)?(?:qua|tren|trên)\s+(?:mess|messenger|discord|facebook)/.test(
      lower
    );
  if (isSendMessageIntent && !/^(?:xem|doc|đọc|mo|mở|kiem|kiểm|check)/.test(lower)) {
    return {
      blockedBySafety: true,
      blockedAction: "sendMessage",
      message:
        "Trợ lý chỉ hỗ trợ đọc, mở hộp thư và soạn gợi ý. Để an toàn, vui lòng tự bấm gửi tin nhắn.",
    };
  }

  const isAutoPostIntent =
    /^(?:hay\s+|hãy\s+|tu\s*dong\s*|tự\s*động\s*)?(?:dang|đăng|post|upload)\s+(?:bai|bài|video|clip|reel|short)/.test(
      lower
    );
  if (isAutoPostIntent) {
    return {
      blockedBySafety: true,
      blockedAction: "postContent",
      message:
        "Trợ lý không tự động đăng bài công khai. Bạn có thể đẩy nội dung sang Kịch bản rồi tự xác nhận đăng.",
    };
  }

  const isAutoDeleteIntent =
    /^(?:hay\s+|hãy\s+)?(?:xoa|xoá|xóa|huy|hủy)\s+(?:toan\s*bo|toàn\s*bộ|tat\s*ca|tất\s*cả|tai\s*khoan|tài\s*khoản|du\s*lieu|dữ\s*liệu)/.test(
      lower
    );
  if (isAutoDeleteIntent) {
    return {
      blockedBySafety: true,
      blockedAction: "deleteData",
      message: "Để bảo vệ dữ liệu, thao tác xóa cần bạn tự bấm xác nhận trực tiếp trong Cài đặt.",
    };
  }

  return null;
}

function detectPlatformMention(lowerText) {
  if (/(?:\bmessenger\b|\bmess\b|nhan\s*gi|nhắn\s*gì|tin\s*nhan|tin\s*nhắn|hop\s*thu|hộp\s*thư)/.test(lowerText)) {
    return "messenger";
  }
  if (/\bdiscord\b/.test(lowerText)) return "discord";
  if (/(?:\bfacebook\b|\bfb\b)/.test(lowerText)) return "facebook";
  if (/\btiktok\b/.test(lowerText)) return "tiktok";
  if (/(?:\byoutube\b|\bytb\b|trang\s*chu|trang\s*chủ)/.test(lowerText)) return "youtube";
  if (/\bgemini\b/.test(lowerText)) return "gemini";
  return "";
}

function extractPlatformsList(lowerText) {
  const found = [];
  if (/(?:\byoutube\b|\bytb\b)/.test(lowerText)) found.push("youtube");
  if (/\btiktok\b/.test(lowerText)) found.push("tiktok");
  if (/(?:\bfacebook\b|\bfb\b)/.test(lowerText)) found.push("facebook");
  if (/\bdiscord\b/.test(lowerText)) found.push("discord");
  if (/(?:da\s*luu|đã\s*lưu|kich\s*ban|kịch\s*bản|cuc\s*bo|cục\s*bộ)/.test(lowerText)) found.push("local");
  return found;
}

function parseLocalCommand(rawText, activePlatform = "youtube") {
  const text = normalizeCommandText(rawText);
  if (!text) return null;

  const safety = detectSafetyBlock(text);
  if (safety) return safety;

  const lower = text.toLowerCase();

  // 1. Account switch
  const switchMatch = lower.match(
    /(?:doi|đổi|chuyen|chuyển)\s+(?:sang\s+)?(?:tai\s*khoan|tài\s*khoản|gmail|google)\s*(.+)?$/
  );
  if (switchMatch) {
    return {
      tool: "switchGoogleAccount",
      args: { target: (switchMatch[1] || "").trim() },
      confidence: 0.96,
    };
  }

  // 2. Picture-in-Picture & Light Mode
  if (/(?:cua\s*so\s*noi|cửa\s*sổ\s*nổi|\bpip\b|thu\s*nho\s*video|thu\s*nhỏ\s*video)/.test(lower)) {
    return { tool: "togglePiP", args: {}, confidence: 0.95 };
  }
  if (/(?:che\s*do\s*nhe|chế\s*độ\s*nhẹ|choi\s*game|chơi\s*game)/.test(lower)) {
    return { tool: "toggleLightMode", args: {}, confidence: 0.95 };
  }

  // 3. Media controls
  if (/^(?:tam\s*dung|tạm\s*dừng|dung\s*phat|dừng\s*phát|pause)$/.test(lower)) {
    return { tool: "mediaControl", args: { action: "pause" }, confidence: 0.95 };
  }
  if (/^(?:phat\s*tiep|phát\s*tiếp|tiep\s*tuc|tiếp\s*tục|play)$/.test(lower)) {
    return { tool: "mediaControl", args: { action: "play" }, confidence: 0.95 };
  }
  if (/(?:bai\s*tiep|bài\s*tiếp|video\s*tiep|video\s*tiếp|next)/.test(lower)) {
    return { tool: "mediaControl", args: { action: "next" }, confidence: 0.92 };
  }
  if (/(?:bai\s*truoc|bài\s*trước|video\s*truoc|video\s*trước|quay\s*lai\s*bai)/.test(lower)) {
    return { tool: "mediaControl", args: { action: "prev" }, confidence: 0.92 };
  }

  // 4. Download / Studio / Quick Note
  if (/(?:^|\s)(?:tai|tải)\s+(?:video|clip|nhac|nhạc|file)(?:\s+nay|\s+này)?(?:\s+khong\s+logo|\s+không\s+logo)?/.test(lower)) {
    return { tool: "downloadCurrentVideo", args: {}, confidence: 0.94 };
  }
  if (/(?:gui|gửi|chuyen|chuyển|dua|đưa).*\bstudio\b|^mo\s*studio$|^mở\s*studio$/.test(lower)) {
    return { tool: "sendClipToStudio", args: {}, confidence: 0.92 };
  }
  const captureMatch = text.match(/^(?:lưu|luu|ghi\s*chú|ghi\s*chu|note)\s*(?:ý\s*tưởng|y\s*tuong)?\s*[:\-]?\s*(.+)$/i);
  if (captureMatch && captureMatch[1]) {
    return { tool: "quickCapture", args: { note: captureMatch[1].trim() }, confidence: 0.91 };
  }

  // 5. Summarize / Extract active content
  if (/(?:tom\s*tat|tóm\s*tắt|boc\s*tach|bóc\s*tách|phan\s*tich|phân\s*tích|dich\s*va\s*tom|dịch\s*và\s*tóm)/.test(lower)) {
    const mentioned = detectPlatformMention(lower);
    return {
      tool: "summarizeActiveContent",
      args: { targetPlatform: mentioned || activePlatform },
      confidence: 0.94,
    };
  }

  // 6. Multi-platform search
  const multiMatch = text.match(
    /^(?:hãy\s+|hay\s+|tìm\s*kiếm\s+|tìm\s+|tim\s+|kiếm\s+)(.+?)(?:\s+(?:trên|tren|ở|o)\s+(?:tất\s*cả\s*(?:nền\s*tảng)?|tat\s*ca.*|toàn\s*bộ.*|.+))?$/i
  );
  if (/^(?:hãy\s+|hay\s+)?(?:tìm|tim|search|tìm\s*kiếm)\b/i.test(text) && multiMatch) {
    const fullLower = text.toLowerCase();
    let query = text
      .replace(/^(?:hãy\s+|hay\s+)?(?:tìm\s*kiếm|tìm|tim|search)\s+/i, "")
      .replace(/\s+(?:trên|tren|ở|o)\s+(?:tất\s*cả.*|toàn\s*bộ.*|(?:youtube|ytb|tiktok|facebook|fb|discord|và|,|\s)+)$/i, "")
      .trim();
    let platforms = extractPlatformsList(fullLower);
    if (
      platforms.length === 0 ||
      /(?:tat\s*ca|tất\s*cả|toan\s*bo|toàn\s*bộ|da\s*nen\s*tang|đa\s*nền\s*tảng)/.test(fullLower)
    ) {
      platforms = ["youtube", "tiktok", "facebook", "discord", "local"];
    }
    if (query) {
      return {
        tool: "multiSearch",
        args: { query, platforms },
        confidence: 0.95,
      };
    }
  }

  // 7. Open platform / check messages
  const checkMsgIntent =
    /(?:xem|doc|đọc|check|kiem\s*tra|kiểm\s*tra).*(?:nhan\s*gi|nhắn\s*gì|tin\s*nhan|tin\s*nhắn|mess|messenger|hop\s*thu|hộp\s*thư|discord)/.test(
      lower
    ) || /^(?:check\s*mess|xem\s*tin\s*nhắn)$/.test(lower);
  if (checkMsgIntent) {
    const targetPlatform = /\bdiscord\b/.test(lower) ? "discord" : "messenger";
    return {
      tool: "openPlatform",
      args: { platform: targetPlatform, readUnread: true },
      confidence: 0.96,
    };
  }

  if (/^(?:mo|mở|qua|vao|vào|chuyen\s*sang|chuyển\s*sang|ve|về)\s+/.test(lower)) {
    const target = detectPlatformMention(lower);
    if (target) {
      return {
        tool: "openPlatform",
        args: { platform: target, readUnread: target === "messenger" || target === "discord" },
        confidence: 0.95,
      };
    }
  }

  return null;
}

module.exports = {
  SAFE_AUTO_TOOLS,
  BLOCKED_AUTO_ACTIONS,
  detectSafetyBlock,
  parseLocalCommand,
};
