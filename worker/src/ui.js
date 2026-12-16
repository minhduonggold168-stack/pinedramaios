function escapeHtml(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

export function renderInstallerHtml({ origin, counts, version }) {
  const cleanOrigin = escapeHtml(origin.replace(/\/+$/, ""));
  const safeVersion = escapeHtml(version);

  return `<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
  <title>PineShield DNS — Cài đặt 1 chạm cho iOS 18–27</title>
  <style>
    :root {
      color-scheme: light dark;
      --bg: #0b1020;
      --card: rgba(20, 28, 50, 0.88);
      --border: rgba(148, 163, 184, 0.22);
      --text: #f8fafc;
      --muted: #94a3b8;
      --accent: #38bdf8;
      --accent-2: #22c55e;
      --warn-bg: rgba(245, 158, 11, 0.16);
      --warn-border: rgba(245, 158, 11, 0.5);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
      background: radial-gradient(circle at top, #172554 0%, var(--bg) 55%);
      color: var(--text);
      line-height: 1.55;
      padding: 20px 16px 48px;
    }
    main { max-width: 680px; margin: 0 auto; }
    .card {
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 20px;
      padding: 20px;
      margin-bottom: 16px;
      backdrop-filter: blur(12px);
    }
    h1 { font-size: 1.6rem; margin: 0 0 8px; }
    h2 { font-size: 1.12rem; margin: 0 0 10px; }
    p { margin: 0 0 12px; color: var(--muted); }
    .badge {
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 0.78rem;
      font-weight: 600;
      background: rgba(56, 189, 248, 0.16);
      color: var(--accent);
      margin-bottom: 10px;
    }
    .btn {
      display: block;
      width: 100%;
      text-align: center;
      text-decoration: none;
      border: 0;
      border-radius: 14px;
      padding: 14px 16px;
      font-size: 1rem;
      font-weight: 600;
      cursor: pointer;
      margin-bottom: 10px;
    }
    .btn-primary {
      background: linear-gradient(135deg, #0ea5e9, #2563eb);
      color: #fff;
    }
    .btn-secondary {
      background: rgba(148, 163, 184, 0.16);
      color: var(--text);
      border: 1px solid var(--border);
    }
    .banner {
      display: none;
      background: var(--warn-bg);
      border: 1px solid var(--warn-border);
      border-radius: 16px;
      padding: 16px;
      margin-bottom: 16px;
    }
    .banner.show { display: block; }
    ol { padding-left: 20px; margin: 0; color: var(--muted); }
    li { margin-bottom: 8px; }
    strong { color: var(--text); }
    .checker-row {
      display: flex;
      gap: 8px;
      flex-wrap: wrap;
      margin-bottom: 10px;
    }
    input, select {
      flex: 1 1 180px;
      padding: 11px 12px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: rgba(15, 23, 42, 0.75);
      color: var(--text);
      font-size: 0.95rem;
    }
    .result {
      padding: 10px 12px;
      border-radius: 12px;
      background: rgba(15, 23, 42, 0.75);
      font-size: 0.92rem;
      display: none;
    }
    .result.show { display: block; }
    .ok { color: var(--accent-2); }
    .blk { color: #f87171; }
    .small { font-size: 0.85rem; }
    code {
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 0.85em;
      background: rgba(148, 163, 184, 0.15);
      padding: 2px 6px;
      border-radius: 6px;
    }
  </style>
</head>
<body>
  <main>
    <div id="safariBanner" class="banner">
      <strong>Hãy mở bằng Safari để cài đặt chỉ với 1 chạm!</strong>
      <p class="small" style="margin-top:6px;color:#fde68a">
        Bạn đang mở từ trình duyệt nhúng (Zalo, Messenger, TikTok hoặc Chrome). iOS chỉ cho phép tải hồ sơ cấu hình DNS trực tiếp trên Safari.
      </p>
      <button id="copyBtn" class="btn btn-secondary" type="button">Sao chép link để mở bằng Safari</button>
    </div>

    <section class="card">
      <span class="badge">Worker DoH tự vận hành · v${safeVersion}</span>
      <h1>PineShield DNS cho iOS 18–27</h1>
      <p>
        Cài đặt Encrypted DNS (DoH) chính chủ của Apple chỉ với 1 chạm từ Safari — không cần jailbreak, không cần chứng chỉ Apple trả phí, không bị thu hồi sau 7 ngày.
      </p>
      <a class="btn btn-primary" href="/profile/standard.mobileconfig">
        Cài ngay chế độ Tiêu chuẩn (Khuyên dùng cho PineDrama)
      </a>
      <a class="btn btn-secondary" href="/profile/strict.mobileconfig">
        Cài chế độ Nghiêm ngặt (Chặn thêm telemetry &amp; đo lường)
      </a>
      <p class="small" style="margin-bottom:0">
        Rule hiện tại: <strong>${counts.standard}</strong> domain quảng cáo tiêu chuẩn,
        <strong>${counts.strict}</strong> domain telemetry bổ sung,
        <strong>${counts.allowlist}</strong> domain video/hệ thống được bảo vệ.
      </p>
    </section>

    <section class="card">
      <h2>Hướng dẫn 3 bước trên iPhone (iOS 18 / 26 / 27)</h2>
      <ol>
        <li>Mở trang này bằng <strong>Safari</strong> và bấm nút tải ở trên, chọn <strong>Cho phép (Allow)</strong>.</li>
        <li>Mở app <strong>Cài đặt (Settings)</strong> → bấm mục <strong>Đã tải về hồ sơ</strong> (hoặc <em>Cài đặt chung → VPN &amp; Quản lý thiết bị</em>).</li>
        <li>Bấm <strong>Cài đặt (Install)</strong> → nhập mật mã máy → xong. Bật/tắt bất kỳ lúc nào tại <em>Cài đặt chung → VPN, DNS &amp; Quản lý thiết bị → DNS</em>.</li>
      </ol>
    </section>

    <section class="card">
      <h2>Kiểm tra tên miền trực tiếp</h2>
      <div class="checker-row">
        <input id="domainInput" type="text" placeholder="Ví dụ: ads.tiktok.com" value="ads.tiktok.com" />
        <select id="modeSelect">
          <option value="standard">Tiêu chuẩn</option>
          <option value="strict">Nghiêm ngặt</option>
        </select>
        <button id="checkBtn" class="btn btn-primary" style="flex:0 0 auto;width:auto;margin:0;padding:11px 18px" type="button">Kiểm tra</button>
      </div>
      <div id="checkResult" class="result"></div>
    </section>

    <section class="card">
      <h2>Lưu ý minh bạch về phạm vi lọc DNS</h2>
      <p class="small" style="margin-bottom:0">
        PineShield chỉ dùng API cấu hình DNS chính thống của Apple để chặn các tên miền quảng cáo và theo dõi bên thứ 3 ở tầng mạng.
        Giải pháp này không chỉnh sửa ứng dụng PineDrama, không khai thác lỗi giao diện, và không thể tự mở khóa các tập phim yêu cầu xem quảng cáo có thưởng xác thực từ máy chủ hoặc quảng cáo phát chung đúng một tên miền với video chính.
        Máy chủ DoH hiện tại: <code>${cleanOrigin}/dns-query</code>.
      </p>
    </section>
  </main>

  <script>
    (function () {
      const ua = navigator.userAgent || "";
      const isIOS = /iPhone|iPad|iPod/i.test(ua) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
      const isInAppOrNonSafari = /Zalo|FBAN|FBAV|Messenger|Line|BytedanceWebview|musical_ly|TikTok|CriOS|FxiOS|EdgiOS|OPiOS/i.test(ua);
      const banner = document.getElementById("safariBanner");
      if (isIOS && isInAppOrNonSafari) {
        banner.classList.add("show");
      }

      const copyBtn = document.getElementById("copyBtn");
      copyBtn.addEventListener("click", async () => {
        try {
          await navigator.clipboard.writeText(window.location.href);
          copyBtn.textContent = "Đã sao chép! Hãy dán vào Safari";
        } catch {
          copyBtn.textContent = window.location.href;
        }
      });

      const checkBtn = document.getElementById("checkBtn");
      const domainInput = document.getElementById("domainInput");
      const modeSelect = document.getElementById("modeSelect");
      const checkResult = document.getElementById("checkResult");

      async function runCheck() {
        const domain = domainInput.value.trim();
        const mode = modeSelect.value;
        if (!domain) return;
        const res = await fetch("/api/check?domain=" + encodeURIComponent(domain) + "&mode=" + encodeURIComponent(mode));
        const data = await res.json();
        checkResult.classList.add("show");
        if (data.action === "block") {
          checkResult.innerHTML = '<span class="blk">CHẶN</span> — <code>' + data.domain + '</code> khớp rule <code>' + data.matchedRule + '</code>';
        } else {
          checkResult.innerHTML = '<span class="ok">CHO PHÉP</span> — <code>' + data.domain + '</code>' + (data.matchedRule ? ' (ưu tiên allowlist: <code>' + data.matchedRule + '</code>)' : '');
        }
      }

      checkBtn.addEventListener("click", runCheck);
    })();
  </script>
</body>
</html>
`;
}
