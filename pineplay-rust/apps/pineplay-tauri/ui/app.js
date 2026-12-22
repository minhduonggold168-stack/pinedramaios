(() => {
  const invoke = window.__TAURI__ && window.__TAURI__.core ? window.__TAURI__.core.invoke : null;

  const $ = (id) => document.getElementById(id);

  function escapeHtml(raw) {
    return String(raw || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#39;");
  }

  // Minimal safe Markdown renderer for assistant replies
  function renderMarkdownSafe(text) {
    const escaped = escapeHtml(text);
    const withCodeBlocks = escaped.replace(/```([a-zA-Z0-9_-]*)\n([\s\S]*?)```/g, (_, _lang, code) => {
      return `<pre><code>${code}</code></pre>`;
    });
    return withCodeBlocks
      .replace(/`([^`]+)`/g, "<code>$1</code>")
      .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
      .replace(/\*([^*]+)\*/g, "<em>$1</em>")
      .replace(/\n/g, "<br />");
  }

  function switchTab(tabId) {
    document.querySelectorAll(".tab").forEach((b) => b.classList.toggle("active", b.dataset.tab === tabId));
    document.querySelectorAll(".stage-view").forEach((v) => v.classList.toggle("active", v.id === `view-${tabId}`));
  }

  document.querySelectorAll(".tab").forEach((btn) => {
    btn.addEventListener("click", () => switchTab(btn.dataset.tab));
  });

  // Media search helpers (ONLY triggered manually or by explicit media_search_play tool_call)
  function openYouTubeSearch(query) {
    const q = (query || "").trim();
    if (!q) return;
    $("ytSearchInput").value = q;
    $("ytFrame").src = `https://www.youtube.com/results?search_query=${encodeURIComponent(q)}`;
    $("ytPlaceholder").classList.add("hidden");
    switchTab("youtube");
  }

  function openTikTokSearch(query) {
    const q = (query || "").trim();
    if (!q) return;
    $("ttSearchInput").value = q;
    $("ttFrame").src = `https://www.tiktok.com/search?q=${encodeURIComponent(q)}`;
    $("ttPlaceholder").classList.add("hidden");
    switchTab("tiktok");
  }

  $("ytSearchBtn").addEventListener("click", () => openYouTubeSearch($("ytSearchInput").value));
  $("ttSearchBtn").addEventListener("click", () => openTikTokSearch($("ttSearchInput").value));

  // Studio Timeline controls & J / K / L / Space shortcuts
  const videoEl = $("studioVideo");
  $("btnRewind").addEventListener("click", () => { videoEl.currentTime = Math.max(0, videoEl.currentTime - 5); });
  $("btnPause").addEventListener("click", () => videoEl.pause());
  $("btnPlayToggle").addEventListener("click", () => (videoEl.paused ? videoEl.play().catch(() => {}) : videoEl.pause()));
  $("btnForward").addEventListener("click", () => { videoEl.currentTime = Math.min(videoEl.duration || Infinity, videoEl.currentTime + 5); });
  $("btnLoadVideo").addEventListener("click", () => $("localVideoInput").click());
  $("localVideoInput").addEventListener("change", (ev) => {
    const file = ev.target.files && ev.target.files[0];
    if (!file) return;
    videoEl.src = URL.createObjectURL(file);
    videoEl.play().catch(() => {});
  });

  window.addEventListener("keydown", (ev) => {
    const tag = (document.activeElement && document.activeElement.tagName) || "";
    if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
    const key = ev.key.toLowerCase();
    if (key === "j") { videoEl.currentTime = Math.max(0, videoEl.currentTime - 5); }
    else if (key === "k") { videoEl.pause(); }
    else if (key === "l") { videoEl.currentTime = Math.min(videoEl.duration || Infinity, videoEl.currentTime + 5); }
    else if (ev.code === "Space") {
      ev.preventDefault();
      videoEl.paused ? videoEl.play().catch(() => {}) : videoEl.pause();
    }
  });

  async function refreshTimeline() {
    if (!invoke) return;
    try {
      const tl = await invoke("get_timeline_state");
      $("tlProjectName").textContent = tl.project_name || "PinePlay Project";
      $("tlMeta").textContent = `${tl.width}x${tl.height} • ${tl.fps}fps • ${tl.aspect_ratio}`;
      ["trackVideo", "trackBroll", "trackAudio"].forEach((id) => { $(id).innerHTML = ""; });
      (tl.clips || []).forEach((c) => {
        const pill = document.createElement("span");
        pill.className = `clip-pill ${c.track}`;
        pill.textContent = `${c.clip_id} (${c.in_sec.toFixed(1)}–${c.out_sec.toFixed(1)}s)`;
        const lane = c.track === "audio" ? $("trackAudio") : c.track === "broll" ? $("trackBroll") : $("trackVideo");
        lane.appendChild(pill);
      });
    } catch {}
  }
  $("btnRefreshTimeline").addEventListener("click", refreshTimeline);

  // Offline zero-dependency GLB (glTF 2.0 binary) wireframe/shaded rotatable canvas viewer
  let glbState = { vertices: [], edges: [], rotX: 0.45, rotY: 0.65, dragging: false, lastX: 0, lastY: 0 };
  const canvas = $("glbCanvas");
  const ctx = canvas.getContext("2d");

  function drawGlbScene() {
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    const w = canvas.width;
    const h = canvas.height;
    const verts = glbState.vertices;
    if (!verts.length) {
      ctx.fillStyle = "#94a3b8";
      ctx.font = "15px Segoe UI, sans-serif";
      ctx.textAlign = "center";
      ctx.fillText("Mở tệp .glb (từ Sculta), .svg (từ fframes) hoặc .png để xem trước", w / 2, h / 2);
      return;
    }

    const cx = Math.cos(glbState.rotX), sx = Math.sin(glbState.rotX);
    const cy = Math.cos(glbState.rotY), sy = Math.sin(glbState.rotY);

    let maxAbs = 1e-6;
    for (const v of verts) {
      maxAbs = Math.max(maxAbs, Math.abs(v[0]), Math.abs(v[1]), Math.abs(v[2]));
    }
    const scale = Math.min(w, h) * 0.34 / maxAbs;

    const proj = verts.map(([x, y, z]) => {
      const rx = x * cy + z * sy;
      const rz = -x * sy + z * cy;
      const ry = y * cx - rz * sx;
      const rz2 = y * sx + rz * cx;
      const persp = 4.2 / (4.2 + rz2 / maxAbs);
      return [w / 2 + rx * scale * persp, h / 2 - ry * scale * persp];
    });

    ctx.strokeStyle = "#38bdf8";
    ctx.lineWidth = 1.1;
    ctx.beginPath();
    for (const [a, b] of glbState.edges) {
      const pa = proj[a], pb = proj[b];
      if (!pa || !pb) continue;
      ctx.moveTo(pa[0], pa[1]);
      ctx.lineTo(pb[0], pb[1]);
    }
    ctx.stroke();
  }

  function parseGlbVerticesAndEdges(buffer) {
    const view = new DataView(buffer);
    if (view.byteLength < 20 || view.getUint32(0, true) !== 0x46546c67) {
      throw new Error("Tệp không phải GLB hợp lệ.");
    }
    let offset = 12;
    let gltf = null;
    let bin = null;
    while (offset + 8 <= view.byteLength) {
      const chunkLen = view.getUint32(offset, true);
      const chunkType = view.getUint32(offset + 4, true);
      offset += 8;
      if (chunkType === 0x4e4f534a) {
        const dec = new TextDecoder().decode(new Uint8Array(buffer, offset, chunkLen));
        gltf = JSON.parse(dec);
      } else if (chunkType === 0x004e4942) {
        bin = buffer.slice(offset, offset + chunkLen);
      }
      offset += chunkLen;
    }
    if (!gltf || !bin) throw new Error("GLB thiếu JSON hoặc BIN chunk.");

    const vertices = [];
    const edges = [];
    const meshes = gltf.meshes || [];
    const accessors = gltf.accessors || [];
    const views = gltf.bufferViews || [];

    for (const mesh of meshes) {
      for (const prim of mesh.primitives || []) {
        const posIdx = prim.attributes && prim.attributes.POSITION;
        if (posIdx === undefined) continue;
        const acc = accessors[posIdx];
        const bv = views[acc.bufferView];
        const start = (bv.byteOffset || 0) + (acc.byteOffset || 0);
        const dv = new DataView(bin, start);
        const base = vertices.length;
        for (let i = 0; i < acc.count; i++) {
          const stride = bv.byteStride || 12;
          vertices.push([
            dv.getFloat32(i * stride, true),
            dv.getFloat32(i * stride + 4, true),
            dv.getFloat32(i * stride + 8, true),
          ]);
        }
        if (prim.indices !== undefined) {
          const iAcc = accessors[prim.indices];
          const iBv = views[iAcc.bufferView];
          const iStart = (iBv.byteOffset || 0) + (iAcc.byteOffset || 0);
          const idv = new DataView(bin, iStart);
          const step = iAcc.componentType === 5125 ? 4 : iAcc.componentType === 5123 ? 2 : 1;
          const readIdx = (k) => (step === 4 ? idv.getUint32(k * 4, true) : step === 2 ? idv.getUint16(k * 2, true) : idv.getUint8(k));
          const maxTris = Math.min(iAcc.count, 12000);
          for (let i = 0; i + 2 < maxTris; i += 3) {
            const a = base + readIdx(i);
            const b = base + readIdx(i + 1);
            const c = base + readIdx(i + 2);
            edges.push([a, b], [b, c], [c, a]);
          }
        }
      }
    }
    return { vertices, edges };
  }

  canvas.addEventListener("pointerdown", (ev) => { glbState.dragging = true; glbState.lastX = ev.clientX; glbState.lastY = ev.clientY; });
  window.addEventListener("pointerup", () => { glbState.dragging = false; });
  window.addEventListener("pointermove", (ev) => {
    if (!glbState.dragging) return;
    glbState.rotY += (ev.clientX - glbState.lastX) * 0.01;
    glbState.rotX += (ev.clientY - glbState.lastY) * 0.01;
    glbState.lastX = ev.clientX;
    glbState.lastY = ev.clientY;
    drawGlbScene();
  });

  function showAsset(ext, base64, name) {
    canvas.classList.add("hidden");
    $("svgContainer").classList.add("hidden");
    $("pngPreview").classList.add("hidden");

    const binStr = atob(base64);
    const bytes = new Uint8Array(binStr.length);
    for (let i = 0; i < binStr.length; i++) bytes[i] = binStr.charCodeAt(i);

    if (ext === "glb") {
      try {
        const parsed = parseGlbVerticesAndEdges(bytes.buffer);
        glbState.vertices = parsed.vertices;
        glbState.edges = parsed.edges;
        canvas.classList.remove("hidden");
        drawGlbScene();
        $("assetInfo").textContent = `${name}: ${parsed.vertices.length} đỉnh • kéo để xoay`;
      } catch (e) {
        $("assetInfo").textContent = String(e);
      }
    } else if (ext === "svg") {
      $("svgContainer").classList.remove("hidden");
      $("svgContainer").innerHTML = new TextDecoder().decode(bytes);
      $("assetInfo").textContent = `SVG: ${name}`;
    } else {
      $("pngPreview").classList.remove("hidden");
      $("pngPreview").src = `data:image/png;base64,${base64}`;
      $("assetInfo").textContent = `PNG: ${name}`;
    }
    switchTab("preview3d");
  }

  $("btnPickAsset").addEventListener("click", () => $("assetFileInput").click());
  $("assetFileInput").addEventListener("change", async (ev) => {
    const file = ev.target.files && ev.target.files[0];
    if (!file) return;
    const ext = (file.name.split(".").pop() || "").toLowerCase();
    const buf = await file.arrayBuffer();
    let binary = "";
    const bytes = new Uint8Array(buf);
    for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
    showAsset(ext, btoa(binary), file.name);
  });

  $("btnLoadAssetPath").addEventListener("click", async () => {
    const p = $("assetPathInput").value.trim();
    if (!p || !invoke) return;
    try {
      const res = await invoke("load_local_asset_base64", { path: p });
      showAsset(res.ext, res.base64, p);
    } catch (e) {
      $("assetInfo").textContent = String(e);
    }
  });

  drawGlbScene();

  // Chat UI
  function appendMessage(role, htmlOrText, extraClass = "") {
    const el = document.createElement("div");
    el.className = `msg ${role} ${extraClass}`.trim();
    el.innerHTML = renderMarkdownSafe(htmlOrText);
    $("chatMessages").appendChild(el);
    $("chatMessages").scrollTop = $("chatMessages").scrollHeight;
    return el;
  }

  function appendYellowConfirmCard(pending, replyText) {
    const card = document.createElement("div");
    card.className = "msg assistant yellow-card";
    card.innerHTML = `
      <div><strong>⚠ Cần xác nhận tầng Vàng: <code>${escapeHtml(pending.tool_name)}</code></strong></div>
      <div style="margin-top:4px">${renderMarkdownSafe(replyText || pending.summary)}</div>
      <pre>${escapeHtml(JSON.stringify(pending.arguments, null, 2))}</pre>
      <div class="yellow-actions">
        <button class="btn approve small">Thực hiện</button>
        <button class="btn cancel small">Hủy</button>
      </div>
    `;
    const btnOk = card.querySelector(".approve");
    const btnCancel = card.querySelector(".cancel");
    const resolve = async (approved) => {
      btnOk.disabled = true;
      btnCancel.disabled = true;
      try {
        const res = await invoke("resolve_pending_command", { id: pending.id, approved });
        appendMessage("assistant", approved ? `✅ Đã thực thi \`${pending.tool_name}\`: ${JSON.stringify(res.result)}` : `🚫 Đã hủy lệnh \`${pending.tool_name}\`.`);
        await refreshTimeline();
      } catch (e) {
        appendMessage("assistant", `Lỗi thực thi: ${e}`, "blocked");
      }
    };
    btnOk.addEventListener("click", () => resolve(true));
    btnCancel.addEventListener("click", () => resolve(false));
    $("chatMessages").appendChild(card);
    $("chatMessages").scrollTop = $("chatMessages").scrollHeight;
  }

  $("chatForm").addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const text = $("chatInput").value.trim();
    if (!text) return;
    $("chatInput").value = "";
    appendMessage("user", text);

    if (!invoke) {
      appendMessage("assistant", "Đang mở ở chế độ trình duyệt tĩnh (chưa gắn Tauri backend).");
      return;
    }

    const pendingEl = appendMessage("assistant", "Đang xử lý với `pinecore-9b-v2`...");
    try {
      const outcome = await invoke("assistant_chat", { userText: text });
      pendingEl.remove();

      if (outcome.status === "completed") {
        appendMessage("assistant", outcome.reply || "Hoàn tất.");
        // ONLY trigger YouTube/TikTok search when AI explicitly returned media_search_play tool_call
        if (outcome.media_search && outcome.media_search.query) {
          if (outcome.media_search.platform === "tiktok") openTikTokSearch(outcome.media_search.query);
          else openYouTubeSearch(outcome.media_search.query);
        }
        await refreshTimeline();
      } else if (outcome.status === "pending_confirm") {
        appendYellowConfirmCard(outcome.pending, outcome.reply);
      } else if (outcome.status === "blocked") {
        appendMessage("assistant", outcome.reply || outcome.reason, "blocked");
      } else {
        appendMessage("assistant", outcome.reply || "Đã đạt giới hạn bước.");
      }
    } catch (e) {
      pendingEl.remove();
      appendMessage("assistant", `Lỗi gọi PineCore-9B: ${e}`, "blocked");
    }
  });

  $("btnUnloadRam").addEventListener("click", async () => {
    if (!invoke) return;
    try {
      const msg = await invoke("unload_ollama_ram");
      appendMessage("assistant", `🧹 ${msg}`);
    } catch (e) {
      appendMessage("assistant", `Không xả được RAM: ${e}`, "blocked");
    }
  });

  $("btnRemoteScreen").addEventListener("click", () => switchTab("settings"));

  // Settings & Toolchain
  async function loadSettingsAndStatus() {
    if (!invoke) return;
    try {
      const s = await invoke("get_settings");
      $("cfgOllamaUrl").value = s.ollama.base_url;
      $("cfgOllamaModel").value = s.ollama.model;
      $("cfgOllamaTimeout").value = s.ollama.timeout_secs;
      $("cfgCloudAdvisor").checked = Boolean(s.ollama.cloud_advisor_enabled);
      $("cfgCraftEnabled").checked = Boolean(s.craft_mcp.enabled);
      $("cfgPhotoCraftBin").value = s.craft_mcp.photocraft_bin || "";
      $("cfgFilmCraftBin").value = s.craft_mcp.filmcraft_bin || "";
      $("cfgRdEnabled").checked = Boolean(s.rustdesk.enabled);
      $("cfgRdServer").value = s.rustdesk.id_server || "";
      $("cfgRdKey").value = s.rustdesk.public_key_ed25519 || "";
      $("cfgBridgeEnabled").checked = Boolean(s.bridge.enabled);
      $("cfgBridgeUrl").value = s.bridge.base_url;
    } catch {}
    await checkToolchain();
  }

  async function checkToolchain() {
    if (!invoke) return;
    try {
      const st = await invoke("check_toolchain_status");
      const badge = $("ollamaBadge");
      badge.textContent = st.ollama.model_loaded ? `Ollama: ${st.ollama.target_model}` : "Ollama: chưa sẵn sàng";
      badge.className = `status-pill ${st.ollama.model_loaded ? "ok" : "warn"}`;
      $("toolchainList").innerHTML = [
        `• Ollama: ${st.ollama.reachable ? "OK" : "OFF"} (${st.ollama.target_model})`,
        `• FFmpeg / FFprobe: ${st.ffmpeg_available ? "OK" : "Thiếu"} / ${st.ffprobe_available ? "OK" : "Thiếu"}`,
        `• Sculta 3D sidecar: ${st.sculta_path ? escapeHtml(st.sculta_path) : "Chưa tải (chạy setup-tools.ps1)"}`,
        `• fframes CLI: ${st.fframes_installed ? "OK" : "Chưa cài (dùng SVG fallback)"}`,
      ].map((line) => `<div>${line}</div>`).join("");
    } catch {}
  }

  $("btnSaveSettings").addEventListener("click", async () => {
    if (!invoke) return;
    const current = await invoke("get_settings");
    const next = {
      ...current,
      ollama: {
        ...current.ollama,
        base_url: $("cfgOllamaUrl").value.trim(),
        model: $("cfgOllamaModel").value.trim(),
        timeout_secs: Math.max(60, Number($("cfgOllamaTimeout").value || 90)),
        cloud_advisor_enabled: $("cfgCloudAdvisor").checked,
      },
      craft_mcp: {
        ...current.craft_mcp,
        enabled: $("cfgCraftEnabled").checked,
        photocraft_bin: $("cfgPhotoCraftBin").value.trim() || null,
        filmcraft_bin: $("cfgFilmCraftBin").value.trim() || null,
      },
      rustdesk: {
        ...current.rustdesk,
        enabled: $("cfgRdEnabled").checked,
        id_server: $("cfgRdServer").value.trim(),
        public_key_ed25519: $("cfgRdKey").value.trim(),
      },
      bridge: {
        ...current.bridge,
        enabled: $("cfgBridgeEnabled").checked,
        base_url: $("cfgBridgeUrl").value.trim(),
      },
    };
    await invoke("save_settings", { newSettings: next });
    $("saveMsg").textContent = "Đã lưu cấu hình.";
    await checkToolchain();
  });

  $("btnCheckToolchain").addEventListener("click", checkToolchain);
  $("btnTestRd").addEventListener("click", async () => {
    if (!invoke) return;
    const res = await invoke("test_rustdesk_connection");
    $("rdStatus").textContent = res.message;
  });
  $("btnLaunchRd").addEventListener("click", async () => {
    if (!invoke) return;
    try {
      const msg = await invoke("launch_rustdesk");
      $("rdStatus").textContent = msg;
    } catch (e) {
      $("rdStatus").textContent = String(e);
    }
  });

  loadSettingsAndStatus();
  refreshTimeline();
})();
