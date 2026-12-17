export function renderVaultHtml({ quotaGb, chunkSizeMb, requiresAuth }) {
  return `<!DOCTYPE html>
<html lang="vi">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
  <meta name="theme-color" content="#070b18" />
  <title>PineVault 100 GB — Tải lên &amp; Phát Video Siêu Tốc</title>
  <style>
    :root {
      color-scheme: dark;
      --bg: #070b18;
      --card: rgba(17, 25, 48, 0.88);
      --border: rgba(148, 163, 184, 0.22);
      --text: #f8fafc;
      --muted: #94a3b8;
      --accent: #38bdf8;
      --blue: #2563eb;
      --green: #22c55e;
      --red: #f87171;
      --amber: #f59e0b;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif;
      background: radial-gradient(circle at top, #172554 0%, var(--bg) 55%);
      color: var(--text);
      line-height: 1.5;
      padding: 20px 14px 48px;
    }
    main { max-width: 860px; margin: 0 auto; }
    .card {
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 20px;
      padding: 20px;
      margin-bottom: 16px;
      backdrop-filter: blur(14px);
    }
    h1 { margin: 8px 0 6px; font-size: 1.7rem; }
    h2 { margin: 0 0 10px; font-size: 1.12rem; }
    p { margin: 0 0 12px; color: var(--muted); }
    .pill {
      display: inline-block;
      padding: 4px 10px;
      border-radius: 999px;
      font-size: 0.78rem;
      font-weight: 600;
      background: rgba(56, 189, 248, 0.16);
      color: #7dd3fc;
      margin-right: 6px;
    }
    .pill-green { background: rgba(34, 197, 94, 0.16); color: #86efac; }
    .quota-bar {
      height: 12px;
      border-radius: 999px;
      background: rgba(148, 163, 184, 0.18);
      overflow: hidden;
      margin: 10px 0 8px;
    }
    .quota-fill {
      height: 100%;
      width: 0%;
      background: linear-gradient(90deg, #0ea5e9, #22c55e);
      transition: width 0.25s ease;
    }
    .row { display: flex; flex-wrap: wrap; gap: 10px; align-items: center; }
    input, select {
      flex: 1 1 200px;
      min-width: 0;
      padding: 11px 12px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: rgba(10, 15, 30, 0.88);
      color: var(--text);
      font-size: 0.94rem;
    }
    select { flex: 0 0 auto; }
    .btn {
      border: 0;
      border-radius: 12px;
      padding: 11px 16px;
      font-size: 0.94rem;
      font-weight: 600;
      cursor: pointer;
      color: #fff;
      background: linear-gradient(135deg, #0ea5e9, var(--blue));
    }
    .btn-secondary {
      background: rgba(148, 163, 184, 0.16);
      border: 1px solid var(--border);
    }
    .btn-danger {
      background: rgba(239, 68, 68, 0.22);
      border: 1px solid rgba(248, 113, 113, 0.45);
      color: #fecaca;
    }
    .dropzone {
      border: 2px dashed rgba(56, 189, 248, 0.45);
      border-radius: 16px;
      padding: 24px 16px;
      text-align: center;
      cursor: pointer;
      background: rgba(15, 23, 42, 0.5);
      margin-bottom: 12px;
    }
    .dropzone.drag { border-color: var(--green); background: rgba(34, 197, 94, 0.1); }
    .progress-box {
      padding: 14px;
      border-radius: 14px;
      background: rgba(10, 15, 30, 0.82);
      border: 1px solid var(--border);
      margin-top: 12px;
    }
    .grid {
      display: grid;
      grid-template-columns: repeat(auto-fill, minmax(250px, 1fr));
      gap: 12px;
      margin-top: 12px;
    }
    .video-card {
      background: rgba(10, 15, 30, 0.82);
      border: 1px solid var(--border);
      border-radius: 16px;
      padding: 14px;
      display: flex;
      flex-direction: column;
      gap: 8px;
    }
    .video-title {
      font-weight: 600;
      word-break: break-word;
    }
    .meta { font-size: 0.82rem; color: var(--muted); }
    .modal {
      position: fixed;
      inset: 0;
      background: rgba(2, 6, 23, 0.86);
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 16px;
      z-index: 50;
    }
    .modal-inner {
      width: 100%;
      max-width: 760px;
      background: #0f172a;
      border: 1px solid var(--border);
      border-radius: 18px;
      padding: 16px;
    }
    video { width: 100%; max-height: 70vh; border-radius: 12px; background: #000; }
    .hidden { display: none !important; }
    .error { color: var(--red); font-size: 0.9rem; margin-top: 8px; }
    .ok { color: var(--green); font-size: 0.9rem; margin-top: 8px; }
  </style>
</head>
<body>
  <main>
    <header class="card">
      <div>
        <span class="pill">Hạn mức ${quotaGb} GB</span>
        <span class="pill pill-green">Chia mảnh song song ${chunkSizeMb} MB · Tua tức thì HTTP Range</span>
      </div>
      <h1>PineVault 100 GB</h1>
      <p>
        Kho lưu trữ &amp; phát video cá nhân trên Cloudflare R2 ($0 phí băng thông xem lại).
        ${requiresAuth ? "Đang bật mã bảo vệ Vault." : "Bạn có thể đặt Secret VAULT_ACCESS_KEY trên Cloudflare để khóa quyền tải lên."}
      </p>
      <div class="quota-bar"><div id="quotaFill" class="quota-fill"></div></div>
      <div class="row" style="justify-content:space-between;">
        <span id="quotaText" class="meta">Đang tải thông tin dung lượng...</span>
        <span id="videoCountText" class="meta"></span>
      </div>
    </header>

    <section class="card">
      <h2>Mã truy cập Vault (tùy chọn)</h2>
      <div class="row">
        <input id="vaultKeyInput" type="password" placeholder="Nhập VAULT_ACCESS_KEY nếu bạn đã cài đặt" />
        <button id="saveKeyBtn" class="btn btn-secondary" type="button">Lưu &amp; Tải lại</button>
      </div>
    </section>

    <section class="card">
      <h2>Tải video lên siêu tốc (Multipart đa luồng + Tiếp tục khi rớt mạng)</h2>
      <div id="dropZone" class="dropzone">
        <strong>Chạm để chọn video hoặc kéo thả vào đây</strong>
        <div class="meta" style="margin-top:4px;">Hỗ trợ MP4, MOV, M4V, WebM, MKV · Tự động chia mảnh ${chunkSizeMb} MB</div>
        <input id="fileInput" type="file" accept="video/*,.mp4,.mov,.m4v,.webm,.mkv" class="hidden" />
      </div>
      <div class="row">
        <input id="titleInput" type="text" placeholder="Tên hiển thị (để trống sẽ lấy tên file)" />
        <select id="concurrencySelect" aria-label="Số luồng song song">
          <option value="2">2 luồng</option>
          <option value="4" selected>4 luồng (Khuyên dùng)</option>
          <option value="6">6 luồng (Tối đa)</option>
        </select>
        <button id="startUploadBtn" class="btn" type="button">Bắt đầu tải lên</button>
      </div>
      <div id="selectedFileText" class="meta" style="margin-top:8px;">Chưa chọn file nào.</div>

      <div id="progressBox" class="progress-box hidden">
        <div class="row" style="justify-content:space-between;">
          <strong id="progressStatus">Đang chuẩn bị...</strong>
          <span id="progressStats" class="meta">0%</span>
        </div>
        <div class="quota-bar"><div id="uploadFill" class="quota-fill"></div></div>
        <div class="row">
          <button id="pauseBtn" class="btn btn-secondary" type="button">Tạm dừng</button>
          <button id="cancelBtn" class="btn btn-danger" type="button">Hủy tải lên</button>
        </div>
      </div>
      <div id="uploadFeedback"></div>
    </section>

    <section class="card">
      <div class="row" style="justify-content:space-between;margin-bottom:10px;">
        <h2 style="margin:0;">Thư viện video</h2>
        <button id="refreshBtn" class="btn btn-secondary" type="button">Làm mới</button>
      </div>
      <input id="searchInput" type="text" placeholder="Tìm video theo tên..." />
      <div id="videoGrid" class="grid"></div>
    </section>
  </main>

  <div id="playerModal" class="modal hidden">
    <div class="modal-inner">
      <div class="row" style="justify-content:space-between;margin-bottom:10px;">
        <strong id="modalTitle">Đang phát</strong>
        <button id="closeModalBtn" class="btn btn-secondary" type="button">Đóng</button>
      </div>
      <video id="modalVideo" controls playsinline preload="metadata"></video>
    </div>
  </div>

  <script>
    (function () {
      const CHUNK_SIZE_MB = ${chunkSizeMb};
      const el = (id) => document.getElementById(id);

      let selectedFile = null;
      let allVideos = [];
      let uploadState = null;
      let paused = false;
      let aborted = false;
      let activeControllers = new Set();

      const keyInput = el("vaultKeyInput");
      keyInput.value = localStorage.getItem("pinevault_access_key") || "";

      function authHeaders(extra = {}) {
        const headers = Object.assign({}, extra);
        const key = (localStorage.getItem("pinevault_access_key") || "").trim();
        if (key) headers["X-Vault-Key"] = key;
        return headers;
      }

      function streamUrlFor(path) {
        const key = (localStorage.getItem("pinevault_access_key") || "").trim();
        const url = new URL(path, window.location.origin);
        if (key) url.searchParams.set("key", key);
        return url.href;
      }

      function formatBytes(bytes) {
        if (!bytes) return "0 MB";
        const gb = bytes / (1024 * 1024 * 1024);
        if (gb >= 1) return gb.toFixed(2) + " GB";
        return (bytes / (1024 * 1024)).toFixed(1) + " MB";
      }

      function renderQuota(q) {
        if (!q) return;
        el("quotaFill").style.width = q.percentUsed + "%";
        el("quotaText").textContent =
          "Đã dùng " + formatBytes(q.usedBytes) + " / " + formatBytes(q.limitBytes) +
          " (" + q.percentUsed + "%, còn " + formatBytes(q.remainingBytes) + ")";
        el("videoCountText").textContent = q.videoCount + " video";
      }

      function renderVideos() {
        const grid = el("videoGrid");
        const query = el("searchInput").value.trim().toLowerCase();
        const filtered = allVideos.filter((v) =>
          (v.title + " " + v.filename).toLowerCase().includes(query)
        );
        grid.innerHTML = "";
        if (!filtered.length) {
          grid.innerHTML = '<div class="meta">Chưa có video nào khớp.</div>';
          return;
        }
        for (const v of filtered) {
          const card = document.createElement("div");
          card.className = "video-card";

          const title = document.createElement("div");
          title.className = "video-title";
          title.textContent = v.title;

          const meta = document.createElement("div");
          meta.className = "meta";
          meta.textContent = formatBytes(v.size) + " · " + new Date(v.uploadedAt).toLocaleString("vi-VN");

          const btnRow = document.createElement("div");
          btnRow.className = "row";

          const playBtn = document.createElement("button");
          playBtn.className = "btn";
          playBtn.type = "button";
          playBtn.textContent = "Phát";
          playBtn.onclick = () => openPlayer(v);

          const copyBtn = document.createElement("button");
          copyBtn.className = "btn btn-secondary";
          copyBtn.type = "button";
          copyBtn.textContent = "Copy link";
          copyBtn.onclick = async () => {
            try {
              await navigator.clipboard.writeText(streamUrlFor(v.streamPath));
              copyBtn.textContent = "Đã chép";
            } catch {
              copyBtn.textContent = "Lỗi chép";
            }
          };

          const delBtn = document.createElement("button");
          delBtn.className = "btn btn-danger";
          delBtn.type = "button";
          delBtn.textContent = "Xóa";
          delBtn.onclick = async () => {
            const res = await fetch("/api/videos/" + encodeURIComponent(v.key), {
              method: "DELETE",
              headers: authHeaders(),
            });
            if (res.ok) loadLibrary();
          };

          btnRow.append(playBtn, copyBtn, delBtn);
          card.append(title, meta, btnRow);
          grid.appendChild(card);
        }
      }

      async function loadLibrary() {
        try {
          const res = await fetch("/api/videos", { headers: authHeaders() });
          if (!res.ok) {
            el("quotaText").textContent = "Không tải được thư viện (kiểm tra lại mã Vault).";
            return;
          }
          const data = await res.json();
          allVideos = data.videos || [];
          renderQuota(data.quota);
          renderVideos();
        } catch {
          el("quotaText").textContent = "Lỗi kết nối máy chủ.";
        }
      }

      function openPlayer(video) {
        el("modalTitle").textContent = video.title;
        const vid = el("modalVideo");
        vid.src = streamUrlFor(video.streamPath);
        el("playerModal").classList.remove("hidden");
        vid.play().catch(() => {});
      }

      el("closeModalBtn").onclick = () => {
        const vid = el("modalVideo");
        vid.pause();
        vid.removeAttribute("src");
        vid.load();
        el("playerModal").classList.add("hidden");
      };

      el("saveKeyBtn").onclick = () => {
        localStorage.setItem("pinevault_access_key", keyInput.value.trim());
        loadLibrary();
      };
      el("refreshBtn").onclick = loadLibrary;
      el("searchInput").addEventListener("input", renderVideos);

      const dropZone = el("dropZone");
      const fileInput = el("fileInput");
      dropZone.onclick = () => fileInput.click();
      dropZone.ondragover = (e) => { e.preventDefault(); dropZone.classList.add("drag"); };
      dropZone.ondragleave = () => dropZone.classList.remove("drag");
      dropZone.ondrop = (e) => {
        e.preventDefault();
        dropZone.classList.remove("drag");
        if (e.dataTransfer.files && e.dataTransfer.files[0]) {
          selectFile(e.dataTransfer.files[0]);
        }
      };
      fileInput.onchange = () => {
        if (fileInput.files && fileInput.files[0]) selectFile(fileInput.files[0]);
      };

      function selectFile(file) {
        selectedFile = file;
        el("selectedFileText").textContent = "Đã chọn: " + file.name + " (" + formatBytes(file.size) + ")";
        if (!el("titleInput").value.trim()) {
          el("titleInput").value = file.name.replace(/\.[^.]+$/, "");
        }
      }

      function resumeStorageKey(file) {
        return "pinevault_resume:" + file.name + ":" + file.size + ":" + file.lastModified;
      }

      async function uploadPartWithRetry(key, uploadId, partNumber, blob) {
        for (let attempt = 1; attempt <= 3; attempt += 1) {
          if (paused || aborted) throw new Error("PAUSED_OR_ABORTED");
          const ctrl = new AbortController();
          activeControllers.add(ctrl);
          try {
            const url =
              "/api/uploads/part?key=" + encodeURIComponent(key) +
              "&uploadId=" + encodeURIComponent(uploadId) +
              "&partNumber=" + partNumber;
            const res = await fetch(url, {
              method: "PUT",
              headers: authHeaders({ "Content-Type": "application/octet-stream" }),
              body: blob,
              signal: ctrl.signal,
            });
            activeControllers.delete(ctrl);
            if (!res.ok) {
              throw new Error("HTTP " + res.status);
            }
            return await res.json();
          } catch (err) {
            activeControllers.delete(ctrl);
            if (paused || aborted || attempt === 3) throw err;
            await new Promise((r) => setTimeout(r, attempt * 800));
          }
        }
      }

      async function runUpload() {
        if (!selectedFile) {
          el("uploadFeedback").innerHTML = '<div class="error">Vui lòng chọn một file video trước.</div>';
          return;
        }
        paused = false;
        aborted = false;
        el("pauseBtn").textContent = "Tạm dừng";
        el("progressBox").classList.remove("hidden");
        el("uploadFeedback").innerHTML = "";

        const file = selectedFile;
        const title = el("titleInput").value.trim() || file.name;
        const contentType = file.type || "video/mp4";
        const defaultChunk = CHUNK_SIZE_MB * 1024 * 1024;

        try {
          if (file.size <= defaultChunk) {
            el("progressStatus").textContent = "Đang tải lên trực tiếp...";
            el("uploadFill").style.width = "35%";
            const res = await fetch("/api/uploads/simple", {
              method: "PUT",
              headers: authHeaders({
                "Content-Type": contentType,
                "X-Video-Filename": encodeURIComponent(file.name),
                "X-Video-Title": encodeURIComponent(title),
              }),
              body: file,
            });
            if (!res.ok) {
              const errData = await res.json().catch(() => ({}));
              throw new Error(errData.error || ("Lỗi HTTP " + res.status));
            }
            el("uploadFill").style.width = "100%";
            el("progressStatus").textContent = "Hoàn tất!";
            el("uploadFeedback").innerHTML = '<div class="ok">Tải video lên thành công!</div>';
            loadLibrary();
            return;
          }

          const storageKey = resumeStorageKey(file);
          let session = null;
          try {
            const saved = localStorage.getItem(storageKey);
            if (saved) session = JSON.parse(saved);
          } catch {}

          if (!session || !session.uploadId || !session.key) {
            el("progressStatus").textContent = "Đang khởi tạo phiên tải đa luồng...";
            const initRes = await fetch("/api/uploads/init", {
              method: "POST",
              headers: authHeaders({ "Content-Type": "application/json" }),
              body: JSON.stringify({
                filename: file.name,
                title,
                contentType,
                size: file.size,
              }),
            });
            const initData = await initRes.json();
            if (!initRes.ok) {
              throw new Error(initData.error || ("Lỗi khởi tạo HTTP " + initRes.status));
            }
            session = {
              key: initData.key,
              uploadId: initData.uploadId,
              chunkSizeBytes: initData.chunkSizeBytes || defaultChunk,
              parts: {},
            };
            localStorage.setItem(storageKey, JSON.stringify(session));
          }

          uploadState = { storageKey, session };
          const chunkSize = session.chunkSizeBytes;
          const totalParts = Math.ceil(file.size / chunkSize);
          const concurrency = Number(el("concurrencySelect").value || 4);

          const pending = [];
          let uploadedBytes = 0;
          for (let partNum = 1; partNum <= totalParts; partNum += 1) {
            const start = (partNum - 1) * chunkSize;
            const end = Math.min(file.size, start + chunkSize);
            if (session.parts[partNum]) {
              uploadedBytes += end - start;
            } else {
              pending.push({ partNum, start, end });
            }
          }

          const startedAt = Date.now();
          let bytesThisRun = 0;

          function updateMetrics() {
            const pct = Math.min(100, (uploadedBytes / file.size) * 100);
            const elapsedSec = Math.max(0.2, (Date.now() - startedAt) / 1000);
            const speedBps = bytesThisRun / elapsedSec;
            const remainingBytes = Math.max(0, file.size - uploadedBytes);
            const etaSec = speedBps > 1024 ? Math.ceil(remainingBytes / speedBps) : 0;
            el("uploadFill").style.width = pct.toFixed(1) + "%";
            el("progressStatus").textContent = "Đang tải " + pct.toFixed(1) + "% (" + formatBytes(uploadedBytes) + " / " + formatBytes(file.size) + ")";
            el("progressStats").textContent = (speedBps / (1024 * 1024)).toFixed(2) + " MB/s" + (etaSec ? " · còn ~" + etaSec + "s" : "");
          }

          updateMetrics();

          let cursor = 0;
          async function worker() {
            while (cursor < pending.length) {
              if (paused || aborted) return;
              const task = pending[cursor];
              cursor += 1;
              const blob = file.slice(task.start, task.end);
              const result = await uploadPartWithRetry(session.key, session.uploadId, task.partNum, blob);
              session.parts[task.partNum] = result.etag;
              localStorage.setItem(storageKey, JSON.stringify(session));
              const size = task.end - task.start;
              uploadedBytes += size;
              bytesThisRun += size;
              updateMetrics();
            }
          }

          await Promise.all(Array.from({ length: Math.min(concurrency, Math.max(1, pending.length)) }, worker));
          if (paused || aborted) return;

          el("progressStatus").textContent = "Đang ghép mảnh video...";
          const partsArray = Object.keys(session.parts)
            .map((num) => ({ partNumber: Number(num), etag: session.parts[num] }))
            .sort((a, b) => a.partNumber - b.partNumber);

          const completeRes = await fetch("/api/uploads/complete", {
            method: "POST",
            headers: authHeaders({ "Content-Type": "application/json" }),
            body: JSON.stringify({
              key: session.key,
              uploadId: session.uploadId,
              parts: partsArray,
            }),
          });
          const completeData = await completeRes.json();
          if (!completeRes.ok) {
            throw new Error(completeData.error || "Không hoàn tất ghép file.");
          }

          localStorage.removeItem(storageKey);
          uploadState = null;
          el("uploadFill").style.width = "100%";
          el("progressStatus").textContent = "Hoàn tất!";
          el("uploadFeedback").innerHTML = '<div class="ok">Tải video lên thành công!</div>';
          loadLibrary();
        } catch (err) {
          if (paused) {
            el("progressStatus").textContent = "Đã tạm dừng (bấm Tiếp tục để tải tiếp phần còn lại).";
          } else if (!aborted) {
            const errDiv = document.createElement("div");
            errDiv.className = "error";
            errDiv.textContent = err.message || "Tải lên thất bại";
            el("uploadFeedback").replaceChildren(errDiv);
          }
        }
      }

      el("startUploadBtn").onclick = runUpload;

      el("pauseBtn").onclick = () => {
        if (!uploadState) return;
        if (!paused) {
          paused = true;
          el("pauseBtn").textContent = "Tiếp tục";
          for (const ctrl of activeControllers) ctrl.abort();
        } else {
          runUpload();
        }
      };

      el("cancelBtn").onclick = async () => {
        aborted = true;
        paused = false;
        for (const ctrl of activeControllers) ctrl.abort();
        if (uploadState) {
          const { storageKey, session } = uploadState;
          localStorage.removeItem(storageKey);
          await fetch(
            "/api/uploads/abort?key=" + encodeURIComponent(session.key) + "&uploadId=" + encodeURIComponent(session.uploadId),
            { method: "DELETE", headers: authHeaders() }
          ).catch(() => {});
          uploadState = null;
        }
        el("progressBox").classList.add("hidden");
        el("uploadFeedback").innerHTML = '<div class="meta">Đã hủy phiên tải lên.</div>';
      };

      loadLibrary();
    })();
  </script>
</body>
</html>
`;
}
