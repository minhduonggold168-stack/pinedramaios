(() => {
  "use strict";

  const state = {
    route: "youtube",
    accounts: [],
    activeAccount: null,
    settings: {},
    unreadCounts: { facebook: 0, messenger: 0, discord: 0 },
    hasAiCredential: false,
    downloads: [],
    studioClips: [],
    selectedClipPath: "",
    studioMasks: [],
    spotlightHits: [],
    spotlightIdx: 0,
    activeDownloadJobId: "",
    drawerOpen: false,
    drawerPinned: false,
    sidebarExpanded: false,
    accountMenuOpen: false,
    spotlightOpen: false,
    modalOpen: false,
    focusMode: false,
    hasActiveMedia: false,
    updateBannerOpen: false,
    updateState: null,
    lastRawExcerpt: "",
    lastRouterLogId: null,
    pendingRouterAction: null,
    chatBrainMode: "auto",
    brainStatus: null,
    aiBusy: false,
    chatMessages: [],
    activeChatStreamIndex: -1,
    remoteScreen: { enabled: false, status: "off", statusText: "Đang tắt" },
    hwProfile: null,
    modelStatus: null,
    recorder: null,
    recordingStream: null,
    recordedChunks: [],
    recordingTimer: null,
  };

  const $ = (id) => document.getElementById(id);

  function showToast(msg) {
    const el = $("toast");
    el.textContent = String(msg || "");
    el.classList.remove("hidden");
    clearTimeout(showToast._timer);
    showToast._timer = setTimeout(() => el.classList.add("hidden"), 2800);
  }

  function syncOverlayToMain() {
    document.body.classList.toggle("sidebar-expanded", state.sidebarExpanded);
    document.body.classList.toggle("drawer-open", state.drawerOpen);
    document.body.classList.toggle("focus-mode", state.focusMode);
    document.body.classList.toggle("update-banner-open", state.updateBannerOpen);

    window.pineplay.setUiOverlay({
      sidebarExpanded: state.sidebarExpanded,
      drawerOpen: state.drawerOpen,
      spotlightOpen: state.spotlightOpen,
      accountMenuOpen: state.accountMenuOpen,
      modalOpen: state.modalOpen,
      focusMode: state.focusMode,
      hasActiveMedia: state.hasActiveMedia,
      updateBannerOpen: state.updateBannerOpen,
    });
  }

  function resetRouterFeedbackButtons() {
    const okBtn = $("drawerFeedbackOkBtn");
    const badBtn = $("drawerFeedbackBadBtn");
    const lbl = $("drawerFeedbackLabel");
    if (okBtn) okBtn.disabled = false;
    if (badBtn) badBtn.disabled = false;
    if (lbl) lbl.textContent = "Phản hồi lệnh vừa rồi?";
  }

  function getChatModeLabel(mode) {
    if (mode === "local_fast") return "Nhanh trên máy";
    if (mode === "local_pro") return "Nâng cao trên máy";
    if (mode === "cloud") return "Trực tuyến";
    return "Tự động";
  }

  function syncBrainModeControls() {
    const brain = state.brainStatus || {};
    const hasPro = Boolean(brain.hasProBrain);
    const hasFast = Boolean(brain.hasFastRouter);
    let effective = ["auto", "local_fast", "local_pro", "cloud"].includes(state.chatBrainMode)
      ? state.chatBrainMode
      : "auto";
    if (effective === "local_pro" && state.brainStatus && !hasPro) {
      effective = "auto";
    }

    for (const selectId of ["drawerBrainModeSelect", "setChatBrainMode"]) {
      const sel = $(selectId);
      if (!sel) continue;
      const proOpt = Array.from(sel.options).find((o) => o.value === "local_pro");
      if (proOpt) {
        proOpt.disabled = Boolean(state.brainStatus && !hasPro);
        proOpt.textContent = hasPro ? "Nâng cao trên máy" : "Nâng cao trên máy (chưa có)";
      }
      sel.value = effective;
    }

    const hintEl = $("setBrainStatusHint");
    if (hintEl) {
      if (!state.brainStatus) {
        hintEl.textContent = "Đang kiểm tra mô hình trên máy...";
      } else if (hasPro) {
        hintEl.textContent = "Đã sẵn sàng chế độ Nâng cao trên máy và Tự động.";
      } else if (hasFast) {
        hintEl.textContent = "Đang có mô hình nhẹ trên máy; chế độ Nâng cao chưa được cài.";
      } else {
        hintEl.textContent = "Chưa có mô hình trên máy; sẽ dùng tính toán an toàn hoặc Trực tuyến.";
      }
    }

    const badge = $("drawerAiStatusBadge");
    if (badge) {
      if (effective === "cloud") {
        badge.textContent = "Trực tuyến";
      } else if (state.brainStatus) {
        badge.textContent = brain.activeLabel || (hasPro ? "Sẵn sàng trên máy" : "Trực tuyến");
      } else {
        badge.textContent =
          (state.hwProfile && state.hwProfile.statusLabel) ||
          (state.modelStatus && state.modelStatus.statusLabel) ||
          "Đang dùng gợi ý web";
      }
    }
  }

  async function refreshBrainStatus() {
    if (!window.pineplay || typeof window.pineplay.getBrainStatus !== "function") return;
    try {
      const status = await window.pineplay.getBrainStatus();
      state.brainStatus = status || null;
      if (status && status.chatBrainMode && !state.settings.chatBrainMode) {
        state.chatBrainMode = status.chatBrainMode;
      }
      syncBrainModeControls();
    } catch {
      syncBrainModeControls();
    }
  }

  function renderRemoteScreenStatus(nextStatus) {
    if (nextStatus && typeof nextStatus === "object") {
      state.remoteScreen = nextStatus;
    }
    const rs = state.remoteScreen || { enabled: false, status: "off", statusText: "Đang tắt" };
    const toggle = $("setRemoteScreenToggle");
    const statusEl = $("remoteScreenStatusText");
    const drawerBtn = $("drawerRemoteScreenBtn");
    const reconnectBtn = $("setRemoteScreenReconnectBtn");
    if (toggle) toggle.checked = Boolean(rs.enabled);
    if (reconnectBtn) reconnectBtn.classList.toggle("hidden", !rs.enabled);
    if (statusEl) {
      const activeEmail = state.activeAccount && state.activeAccount.email ? ` (${state.activeAccount.email})` : "";
      statusEl.textContent = rs.enabled
        ? `${rs.statusText || "Đang chờ điện thoại kết nối..."}${activeEmail}`
        : rs.status === "error" && rs.statusText
          ? `${rs.statusText}${activeEmail}`
          : activeEmail
            ? `Đang tắt — tài khoản ghép đôi: ${state.activeAccount.email}`
            : "Đang tắt — bật khi bạn muốn xem màn hình từ iPhone.";
    }
    if (drawerBtn) {
      drawerBtn.classList.remove("active", "waiting");
      if (!rs.enabled) {
        drawerBtn.textContent = "Màn hình từ xa: Tắt";
      } else if (rs.status === "connected") {
        drawerBtn.classList.add("active");
        drawerBtn.textContent = "Đã kết nối ĐT";
      } else if (rs.status === "connecting") {
        drawerBtn.classList.add("waiting");
        drawerBtn.textContent = "Đang kết nối ĐT...";
      } else if (rs.status === "error") {
        drawerBtn.classList.add("waiting");
        drawerBtn.textContent = "Kết nối gián đoạn";
      } else {
        drawerBtn.classList.add("waiting");
        drawerBtn.textContent = "Chờ điện thoại...";
      }
    }
  }

  async function refreshRemoteScreenStatus() {
    if (!window.pineplay || typeof window.pineplay.getRemoteScreenStatus !== "function") return;
    try {
      const rs = await window.pineplay.getRemoteScreenStatus();
      renderRemoteScreenStatus(rs);
    } catch {
      renderRemoteScreenStatus();
    }
  }

  async function setRemoteScreenEnabled(enabled) {
    if (!window.pineplay || typeof window.pineplay.setRemoteScreenEnabled !== "function") return;
    const res = await window.pineplay.setRemoteScreenEnabled(Boolean(enabled));
    renderRemoteScreenStatus(res);
    if (res && res.ok === false && res.error) {
      showToast(res.error);
    } else {
      showToast(enabled ? "Đã bật chia sẻ màn hình cho điện thoại." : "Đã tắt chia sẻ màn hình.");
    }
  }

  function setAiBusyState(busy, brainMode = "") {
    state.aiBusy = Boolean(busy);
    const prog = $("aiProgressLine");
    if (prog) prog.classList.toggle("busy", state.aiBusy);
    const busyBar = $("drawerBusyBar");
    const busyText = $("drawerBusyText");
    if (busyBar) busyBar.classList.toggle("hidden", !state.aiBusy);
    if (busyText && state.aiBusy) {
      const activeMode = brainMode || state.chatBrainMode || "auto";
      busyText.textContent =
        activeMode === "cloud" ? "Đang hỏi trợ lý trực tuyến..." : "Đang suy nghĩ trên máy...";
    }
    const sendBtn = $("drawerFollowupBtn");
    if (sendBtn) sendBtn.disabled = state.aiBusy;
    if (!state.aiBusy) state.activeChatStreamIndex = -1;
  }

  function hasPendingCardInTimeline() {
    return state.chatMessages.some((m) => m.kind === "yellow_confirm" && m.pendingStatus === "pending");
  }

  function hasFeedbackInTimeline(logId) {
    if (!logId) return false;
    return state.chatMessages.some((m) => m.logId === logId);
  }

  function syncRouterDrawerBars() {
    const confirmBar = $("drawerConfirmBar");
    const feedbackBar = $("drawerFeedbackBar");
    syncBrainModeControls();

    if (confirmBar) {
      const pending = state.pendingRouterAction;
      if (pending && pending.action && !hasPendingCardInTimeline()) {
        confirmBar.classList.remove("hidden");
        const src = pending.source_device === "mobile" ? "[Từ điện thoại]" : "[Từ máy tính]";
        $("drawerConfirmSource").textContent = src;
        $("drawerConfirmText").textContent = `Xác nhận chạy: ${pending.action}`;
        $("drawerConfirmDetails").textContent =
          pending.confirmDetails ||
          state.lastConfirmDetails ||
          JSON.stringify(pending.args || {}, null, 2);
      } else {
        confirmBar.classList.add("hidden");
        $("drawerConfirmText").textContent = "";
        $("drawerConfirmDetails").textContent = "";
      }
    }

    if (feedbackBar) {
      if (state.lastRouterLogId && !hasFeedbackInTimeline(state.lastRouterLogId)) {
        feedbackBar.classList.remove("hidden");
      } else {
        feedbackBar.classList.add("hidden");
      }
    }
  }

  function appendInlineMarkdown(parent, lineText) {
    const source = String(lineText || "");
    const pattern = /(`[^`]+`|\*\*[^*]+\*\*)/g;
    let last = 0;
    let match;
    while ((match = pattern.exec(source)) !== null) {
      if (match.index > last) {
        parent.appendChild(document.createTextNode(source.slice(last, match.index)));
      }
      const token = match[0];
      if (token.startsWith("`") && token.endsWith("`")) {
        const code = document.createElement("code");
        code.className = "chat-inline-code";
        code.textContent = token.slice(1, -1);
        parent.appendChild(code);
      } else if (token.startsWith("**") && token.endsWith("**")) {
        const strong = document.createElement("strong");
        strong.textContent = token.slice(2, -2);
        parent.appendChild(strong);
      }
      last = pattern.lastIndex;
    }
    if (last < source.length) {
      parent.appendChild(document.createTextNode(source.slice(last)));
    }
  }

  function buildRichTextElement(text) {
    const wrap = document.createElement("div");
    wrap.style.display = "flex";
    wrap.style.flexDirection = "column";
    wrap.style.gap = "5px";
    const raw = String(text || "");
    const segments = raw.split(/```/);
    for (let i = 0; i < segments.length; i += 1) {
      const seg = segments[i];
      if (i % 2 === 1) {
        const lines = seg.replace(/^\r?\n/, "").split(/\r?\n/);
        let lang = "Mã";
        let codeBody = seg.replace(/^\r?\n/, "");
        if (lines.length > 0 && /^[a-z0-9_+-]{1,18}$/i.test(lines[0].trim())) {
          lang = lines[0].trim();
          codeBody = lines.slice(1).join("\n");
        }
        const block = document.createElement("div");
        block.className = "chat-code-block";
        const head = document.createElement("div");
        head.className = "chat-code-head";
        const label = document.createElement("span");
        label.textContent = lang;
        const copyBtn = document.createElement("button");
        copyBtn.className = "chat-code-copy";
        copyBtn.textContent = "Sao chép";
        copyBtn.addEventListener("click", () => {
          navigator.clipboard.writeText(codeBody);
          showToast("Đã sao chép đoạn mã.");
        });
        head.appendChild(label);
        head.appendChild(copyBtn);
        const pre = document.createElement("pre");
        pre.className = "chat-code-pre";
        pre.textContent = codeBody;
        block.appendChild(head);
        block.appendChild(pre);
        wrap.appendChild(block);
      } else {
        const trimmed = seg.trim();
        if (!trimmed) continue;
        const lines = trimmed.split(/\r?\n/);
        for (const line of lines) {
          if (!line.trim()) continue;
          const p = document.createElement("div");
          if (/^[-*]\s+/.test(line.trim())) {
            p.className = "chat-list-item";
            p.appendChild(document.createTextNode("• "));
            appendInlineMarkdown(p, line.trim().replace(/^[-*]\s+/, ""));
          } else {
            p.className = "chat-text-block";
            appendInlineMarkdown(p, line);
          }
          wrap.appendChild(p);
        }
      }
    }
    return wrap;
  }

  function formatActionDisplayName(actionName) {
    const names = {
      fs_read_file: "Đọc tệp",
      fs_list_dir: "Liệt kê thư mục",
      fs_search_text: "Tìm chữ trong tệp",
      fs_write_file: "Ghi tệp mới",
      fs_patch_file: "Sửa tệp",
      fs_move_file: "Di chuyển tệp",
      fs_delete_file: "Xóa tệp",
      term_git_status: "Xem trạng thái Git",
      term_git_action: "Thao tác Git",
      term_run_powershell: "Chạy lệnh PowerShell",
      sys_health: "Kiểm tra máy tính",
      sys_list_processes: "Xem tiến trình đang chạy",
      free_memory: "Giải phóng bộ nhớ",
    };
    return names[actionName] || actionName || "Thao tác";
  }

  async function submitCardFeedback(msg, feedback) {
    if (!msg || !msg.logId || msg.feedbackSent) return;
    msg.feedbackSent = feedback;
    renderChatTimeline();
    try {
      const res = await window.pineplay.submitRouterFeedback({
        logId: msg.logId,
        feedback,
        sourceDevice: "pc",
      });
      if (res && res.ok) {
        showToast("Cảm ơn bạn đã phản hồi.");
      } else {
        msg.feedbackSent = "";
        renderChatTimeline();
        showToast("Chưa gửi được phản hồi.");
      }
    } catch {
      msg.feedbackSent = "";
      renderChatTimeline();
      showToast("Chưa gửi được phản hồi.");
    }
  }

  async function handleCardConfirm(msg) {
    if (!msg || !msg.pendingAction || msg.pendingStatus !== "pending") return;
    msg.pendingStatus = "running";
    state.pendingRouterAction = null;
    state.lastConfirmDetails = "";
    renderChatTimeline();
    syncRouterDrawerBars();
    try {
      const res = await window.pineplay.confirmRouterAction(msg.pendingAction);
      msg.pendingStatus = res && res.ok ? "done" : "failed";
      appendChatMessage({
        role: "assistant",
        kind: res && res.ok ? "green_action" : "red_blocked",
        sourceLabel: "Trên máy",
        actionName: msg.actionName || (msg.pendingAction && msg.pendingAction.action) || "",
        text: (res && res.text) || (res && res.ok ? "Đã thực hiện thao tác." : "Không thể thực hiện thao tác."),
      });
      showToast(res && res.ok ? "Đã thực hiện thao tác." : (res && res.text) || "Không thể thực hiện thao tác.");
    } catch (err) {
      msg.pendingStatus = "failed";
      renderChatTimeline();
      showToast(err && err.message ? err.message : "Thao tác thất bại.");
    }
  }

  async function handleCardCancel(msg) {
    if (!msg || msg.pendingStatus !== "pending") return;
    msg.pendingStatus = "cancelled";
    state.pendingRouterAction = null;
    state.lastConfirmDetails = "";
    renderChatTimeline();
    syncRouterDrawerBars();
    if (msg.logId) {
      window.pineplay
        .submitRouterFeedback({ logId: msg.logId, feedback: "cancelled", sourceDevice: "pc" })
        .catch(() => null);
    }
    showToast("Đã hủy thao tác.");
  }

  function appendChatMessage(entry) {
    if (!entry) return -1;
    state.chatMessages.push({
      role: entry.role === "user" ? "user" : "assistant",
      kind: entry.kind || "chat",
      sourceLabel: entry.sourceLabel || "",
      actionName: entry.actionName || "",
      downgradedReason: entry.downgradedReason || null,
      text: String(entry.text || ""),
      logId: entry.logId || null,
      pendingAction: entry.pendingAction || null,
      pendingStatus: entry.pendingAction ? "pending" : "",
      feedbackSent: "",
    });
    if (state.chatMessages.length > 60) {
      state.chatMessages.splice(0, state.chatMessages.length - 60);
    }
    renderChatTimeline();
    return state.chatMessages.length - 1;
  }

  function renderChatTimeline() {
    const timeline = $("drawerChatTimeline");
    const emptyEl = $("drawerEmptyState");
    const rawBox = $("drawerResultText");
    if (!timeline) return;
    timeline.textContent = "";
    const hasItems = state.chatMessages.length > 0;
    timeline.classList.toggle("hidden", !hasItems);
    if (emptyEl) emptyEl.classList.toggle("hidden", hasItems || Boolean(rawBox && rawBox.value.trim()));
    if (rawBox && hasItems) rawBox.classList.add("hidden");

    state.chatMessages.forEach((msg) => {
      const row = document.createElement("div");
      row.className = "chat-msg";

      if (msg.role === "user") {
        const bubble = document.createElement("div");
        bubble.className = "chat-bubble-user";
        bubble.textContent = msg.text;
        row.appendChild(bubble);
        timeline.appendChild(row);
        return;
      }

      const card = document.createElement("div");
      card.className = "chat-bubble-ai";

      const meta = document.createElement("div");
      meta.className = "chat-msg-meta";
      if (msg.sourceLabel) {
        const pill = document.createElement("span");
        const isOnline = msg.sourceLabel === "Trực tuyến";
        pill.className = `chat-source-pill ${isOnline ? "online" : "local"}`;
        pill.textContent = msg.sourceLabel;
        meta.appendChild(pill);
      }
      if (msg.downgradedReason === "read_before_edit") {
        const note = document.createElement("span");
        note.className = "chat-source-pill";
        note.textContent = "Đọc trước khi sửa";
        meta.appendChild(note);
      }
      if (meta.childNodes.length > 0) card.appendChild(meta);

      if (msg.kind === "red_blocked") {
        const red = document.createElement("div");
        red.className = "chat-red-card";
        red.textContent = msg.text || "Yêu cầu bị từ chối vì lý do an toàn.";
        card.appendChild(red);
      } else if (msg.kind === "yellow_confirm" && msg.pendingAction) {
        const yellow = document.createElement("div");
        yellow.className = "chat-yellow-card";
        const srcBadge = document.createElement("span");
        srcBadge.className = "drawer-confirm-source";
        srcBadge.textContent =
          msg.pendingAction.source_device === "mobile" ? "[Từ điện thoại]" : "[Từ máy tính]";
        const head = document.createElement("div");
        head.className = "chat-yellow-head";
        head.textContent = `Cần xác nhận: ${formatActionDisplayName(msg.actionName || msg.pendingAction.action)}`;
        const diff = document.createElement("pre");
        diff.className = "chat-yellow-diff";
        diff.textContent = msg.text || "";
        yellow.appendChild(srcBadge);
        yellow.appendChild(head);
        yellow.appendChild(diff);

        if (msg.pendingStatus === "pending") {
          const actions = document.createElement("div");
          actions.className = "chat-yellow-actions";
          const cancelBtn = document.createElement("button");
          cancelBtn.textContent = "Hủy";
          cancelBtn.addEventListener("click", () => handleCardCancel(msg));
          const confirmBtn = document.createElement("button");
          confirmBtn.className = "primary";
          confirmBtn.textContent = "Thực hiện";
          confirmBtn.addEventListener("click", () => handleCardConfirm(msg));
          actions.appendChild(cancelBtn);
          actions.appendChild(confirmBtn);
          yellow.appendChild(actions);
        } else {
          const done = document.createElement("div");
          done.className = "chat-rate-note";
          done.textContent =
            msg.pendingStatus === "done"
              ? "Đã thực hiện."
              : msg.pendingStatus === "cancelled"
                ? "Đã hủy thao tác."
                : msg.pendingStatus === "running"
                  ? "Đang thực hiện..."
                  : "Chưa thực hiện thành công.";
          yellow.appendChild(done);
        }
        card.appendChild(yellow);
      } else if (msg.kind === "green_action") {
        const det = document.createElement("details");
        det.className = "chat-green-details";
        const sum = document.createElement("summary");
        sum.textContent = `Đã chạy: ${formatActionDisplayName(msg.actionName)}`;
        const body = document.createElement("pre");
        body.className = "chat-green-body";
        body.textContent = msg.text || "Hoàn tất.";
        det.appendChild(sum);
        det.appendChild(body);
        card.appendChild(det);
      } else {
        card.appendChild(buildRichTextElement(msg.text));
      }

      if (msg.logId) {
        const rateRow = document.createElement("div");
        rateRow.className = "chat-rate-row";
        if (msg.feedbackSent) {
          const note = document.createElement("span");
          note.className = "chat-rate-note";
          note.textContent =
            msg.feedbackSent === "ok" ? "Đã ghi nhận: Hữu ích" : "Đã ghi nhận: Chưa đúng";
          rateRow.appendChild(note);
        } else {
          const okBtn = document.createElement("button");
          okBtn.className = "chat-rate-btn";
          okBtn.textContent = "Hữu ích";
          okBtn.addEventListener("click", () => submitCardFeedback(msg, "ok"));
          const badBtn = document.createElement("button");
          badBtn.className = "chat-rate-btn";
          badBtn.textContent = "Chưa đúng";
          badBtn.addEventListener("click", () => submitCardFeedback(msg, "bad"));
          rateRow.appendChild(okBtn);
          rateRow.appendChild(badBtn);
        }
        card.appendChild(rateRow);
      }

      row.appendChild(card);
      timeline.appendChild(row);
    });

    const bodyEl = timeline.parentElement;
    if (bodyEl) bodyEl.scrollTop = bodyEl.scrollHeight;
  }

  async function sendRouterFeedback(feedback) {
    if (!state.lastRouterLogId) return;
    const okBtn = $("drawerFeedbackOkBtn");
    const badBtn = $("drawerFeedbackBadBtn");
    const lbl = $("drawerFeedbackLabel");
    if (okBtn) okBtn.disabled = true;
    if (badBtn) badBtn.disabled = true;
    try {
      const res = await window.pineplay.submitRouterFeedback({
        logId: state.lastRouterLogId,
        feedback,
        sourceDevice: "pc",
      });
      if (res && res.ok) {
        if (lbl) lbl.textContent = feedback === "ok" ? "Đã ghi nhận: Hữu ích" : "Đã ghi nhận: Chưa đúng";
        showToast("Cảm ơn bạn đã phản hồi.");
      } else {
        resetRouterFeedbackButtons();
        showToast("Chưa gửi được phản hồi.");
      }
    } catch {
      resetRouterFeedbackButtons();
      showToast("Chưa gửi được phản hồi.");
    }
  }

  async function handleConfirmPendingAction() {
    const pending = state.pendingRouterAction;
    if (!pending) return;
    const matched = state.chatMessages.find((m) => m.kind === "yellow_confirm" && m.pendingStatus === "pending");
    if (matched) {
      await handleCardConfirm(matched);
      return;
    }
    state.pendingRouterAction = null;
    state.lastConfirmDetails = "";
    syncRouterDrawerBars();
    try {
      const res = await window.pineplay.confirmRouterAction(pending);
      if (res && res.text) {
        setDrawerContent(res.text);
        appendChatMessage({
          role: "assistant",
          kind: res.ok ? "green_action" : "red_blocked",
          sourceLabel: "Trên máy",
          actionName: pending.action,
          text: res.text,
        });
      }
      showToast(res && res.ok ? "Đã thực hiện thao tác." : (res && res.text) || "Không thể thực hiện thao tác.");
    } catch (err) {
      showToast(err && err.message ? err.message : "Thao tác thất bại.");
    }
  }

  async function handleCancelPendingAction() {
    const matched = state.chatMessages.find((m) => m.kind === "yellow_confirm" && m.pendingStatus === "pending");
    if (matched) {
      await handleCardCancel(matched);
      return;
    }
    const logId = state.lastRouterLogId;
    state.pendingRouterAction = null;
    state.lastConfirmDetails = "";
    syncRouterDrawerBars();
    if (logId) {
      window.pineplay.submitRouterFeedback({ logId, feedback: "cancelled", sourceDevice: "pc" }).catch(() => null);
    }
    showToast("Đã hủy thao tác.");
  }

  function renderWorkspacesList() {
    const host = $("setWorkspacesList");
    if (!host) return;
    host.textContent = "";
    const list = Array.isArray(state.settings.allowedWorkspaces) ? state.settings.allowedWorkspaces : [];
    if (list.length === 0) {
      const empty = document.createElement("div");
      empty.className = "muted";
      empty.textContent = "Chưa thêm thư mục ngoài. Mặc định chỉ cho phép thư mục lưu video của ứng dụng.";
      host.appendChild(empty);
      return;
    }
    list.forEach((dirPath) => {
      const row = document.createElement("div");
      row.className = "workspace-chip-row";
      const label = document.createElement("span");
      label.className = "workspace-chip-path";
      label.textContent = String(dirPath);
      label.title = String(dirPath);
      const delBtn = document.createElement("button");
      delBtn.className = "danger";
      delBtn.textContent = "Xóa";
      delBtn.addEventListener("click", async () => {
        const updated = await window.pineplay.removeAllowedWorkspace(dirPath);
        state.settings = updated || state.settings;
        renderWorkspacesList();
      });
      row.appendChild(label);
      row.appendChild(delBtn);
      host.appendChild(row);
    });
  }

  async function refreshAiHardwareAndModelStatus() {
    try {
      const [hw, model] = await Promise.all([
        window.pineplay.getHardwareProfile(),
        window.pineplay.getModelStatus(),
      ]);
      state.hwProfile = hw || null;
      state.modelStatus = model || null;
      const hwEl = $("hwProfileSummary");
      if (hwEl && hw) {
        const gpuText = hw.gpuName ? `GPU: ${hw.gpuName} (${hw.vramTotalMb} MB)` : "GPU rời: Không có";
        hwEl.textContent = `Cấu hình: RAM ${hw.freeRamMb}/${hw.totalRamMb} MB · ${gpuText} · Chế độ: ${hw.statusLabel}`;
      }
      const modEl = $("modelStatusText");
      if (modEl && model) {
        modEl.textContent = model.guidance || "";
      }
      const dlBtn = $("downloadSharedModelBtn");
      if (dlBtn && model) {
        dlBtn.textContent = model.hasRouterModel ? "Đã có mô hình nhẹ" : "Tải mô hình nhẹ";
        dlBtn.disabled = Boolean(model.hasRouterModel);
      }
      syncRouterDrawerBars();
    } catch {
      // keep UI clean on transient failure
    }
  }

  function setDrawerContent(text) {
    const clean = String(text || "");
    const hasContent = Boolean(clean.trim());
    const hasTimeline = state.chatMessages.length > 0;
    $("drawerResultText").value = clean;
    $("drawerResultText").classList.toggle("hidden", !hasContent || hasTimeline);
    $("drawerEmptyState").classList.toggle("hidden", hasContent || hasTimeline);
  }

  function formatDuration(sec) {
    const total = Math.max(0, Math.floor(Number(sec || 0)));
    const m = Math.floor(total / 60);
    const s = total % 60;
    return `${m}:${String(s).padStart(2, "0")}`;
  }

  function formatBytes(bytes) {
    const mb = Number(bytes || 0) / (1024 * 1024);
    if (mb >= 1024) return `${(mb / 1024).toFixed(2)} GB`;
    return `${mb.toFixed(1)} MB`;
  }

  function speakVietnamese(text) {
    if (!text || typeof window.speechSynthesis === "undefined") return;
    window.speechSynthesis.cancel();
    const utter = new SpeechSynthesisUtterance(String(text).slice(0, 1200));
    const voices = window.speechSynthesis.getVoices();
    const viVoice = voices.find((v) => String(v.lang || "").toLowerCase().startsWith("vi"));
    if (viVoice) utter.voice = viVoice;
    utter.lang = "vi-VN";
    utter.rate = 1.05;
    $("drawerSpeakBtn").classList.add("hidden");
    $("drawerStopSpeakBtn").classList.remove("hidden");
    utter.onend = () => {
      $("drawerSpeakBtn").classList.remove("hidden");
      $("drawerStopSpeakBtn").classList.add("hidden");
    };
    utter.onerror = utter.onend;
    window.speechSynthesis.speak(utter);
  }

  function stopSpeaking() {
    if (typeof window.speechSynthesis !== "undefined") {
      window.speechSynthesis.cancel();
    }
    $("drawerSpeakBtn").classList.remove("hidden");
    $("drawerStopSpeakBtn").classList.add("hidden");
  }

  function openDrawer(metaLabel = "") {
    state.drawerOpen = true;
    $("aiDrawer").classList.add("open");
    $("aiDoneDot").classList.add("hidden");
    if (metaLabel) $("drawerMetaLabel").textContent = metaLabel;
    syncOverlayToMain();
  }

  function closeDrawer(force = false) {
    if (!force && state.drawerPinned) return;
    state.drawerOpen = false;
    $("aiDrawer").classList.remove("open");
    syncOverlayToMain();
  }

  function closeTransientPopups() {
    let changed = false;
    if (state.spotlightOpen) {
      state.spotlightOpen = false;
      $("spotlightDropdown").classList.add("hidden");
      changed = true;
    }
    if (state.accountMenuOpen) {
      state.accountMenuOpen = false;
      $("accountDropdown").classList.add("hidden");
      changed = true;
    }
    if (changed) syncOverlayToMain();
  }

  function updateSidebarNavActive() {
    document.querySelectorAll(".nav-item[data-route]").forEach((btn) => {
      btn.classList.toggle("active", btn.dataset.route === state.route);
    });
    const isTool = ["adblock", "downloads", "studio", "scripts", "calendar", "settings"].includes(state.route);
    $("toolViewport").classList.toggle("hidden", !isTool);
    document.querySelectorAll(".tool-view").forEach((sec) => {
      sec.classList.toggle("hidden", sec.id !== `view-${state.route}`);
    });
  }

  async function navigate(routeId, url = "") {
    closeTransientPopups();
    state.route = routeId;
    updateSidebarNavActive();
    await window.pineplay.switchPlatform(routeId, url);
    if (routeId === "downloads") await refreshDownloadsList();
    if (routeId === "studio") await refreshStudioClips();
    if (routeId === "scripts") await refreshScriptsView();
    if (routeId === "calendar") await refreshCalendarView();
    if (routeId === "settings") {
      await refreshStorageStats();
      await refreshAiHardwareAndModelStatus();
      await refreshBrainStatus();
      await refreshRemoteScreenStatus();
    }
  }

  function renderAccountHeaderAndList() {
    const active = state.activeAccount;
    const tag = active ? active.shortTag || "G1" : "Đăng nhập";
    $("accountShortLabel").textContent = tag;

    const topAdblock = $("topAdblockBtn");
    topAdblock.classList.toggle("active", state.settings.adblockEnabled !== false);

    // Popover menu
    const dd = $("accountDropdown");
    const accRows = state.accounts
      .map(
        (acc) => `
        <div class="acc-row ${acc.isActive ? "active" : ""}" data-switch-id="${acc.id}">
          <div style="min-width:0;">
            <div style="font-weight:500; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">${acc.shortTag} · ${acc.name || acc.email}</div>
            <div class="muted" style="font-size:11px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">${acc.email}</div>
          </div>
          <span>${acc.isActive ? "✓" : ""}</span>
        </div>`
      )
      .join("");

    dd.innerHTML = `
      <div style="padding:4px 8px 6px; font-weight:600; font-size:12px;">Tài khoản Google</div>
      ${accRows || '<div class="muted" style="padding:6px 8px;">Chưa đăng nhập tài khoản Google nào.</div>'}
      <div class="nav-divider"></div>
      <div class="acc-row" id="ddAddAccBtn"><span>+ Thêm tài khoản Google</span></div>
      ${active ? '<div class="acc-row" id="ddSyncNowBtn"><span>↻ Đồng bộ ngay</span></div>' : ""}
      ${active ? '<div class="acc-row" id="ddLogoutBtn"><span>Đăng xuất tài khoản này</span></div>' : ""}
    `;

    dd.querySelectorAll("[data-switch-id]").forEach((el) => {
      el.addEventListener("click", async () => {
        closeTransientPopups();
        await window.pineplay.switchGoogleAccount(el.dataset.switchId);
        showToast("Đã chuyển tài khoản Google.");
      });
    });
    const addBtn = $("ddAddAccBtn");
    if (addBtn) {
      addBtn.addEventListener("click", async () => {
        closeTransientPopups();
        try {
          await window.pineplay.addGoogleAccount();
          showToast("Đã thêm và đồng bộ tài khoản Google.");
        } catch (err) {
          showToast(err.message);
        }
      });
    }
    const syncBtn = $("ddSyncNowBtn");
    if (syncBtn) {
      syncBtn.addEventListener("click", async () => {
        closeTransientPopups();
        try {
          await window.pineplay.syncNow();
          showToast("Đã đồng bộ dữ liệu lên đám mây.");
        } catch (err) {
          showToast(err.message);
        }
      });
    }
    const logoutBtn = $("ddLogoutBtn");
    if (logoutBtn) {
      logoutBtn.addEventListener("click", async () => {
        closeTransientPopups();
        await window.pineplay.logoutAccount();
        showToast("Đã đăng xuất.");
      });
    }

    // Settings account list
    const setList = $("settingsAccountList");
    if (setList) {
      setList.innerHTML =
        state.accounts
          .map(
            (a) => `
          <div class="row-between" style="padding:6px 0; border-bottom:1px solid var(--border-subtle);">
            <div><strong>${a.shortTag} · ${a.name || a.email}</strong> <span class="muted">(${a.email})</span></div>
            <button data-set-switch="${a.id}">${a.isActive ? "Đang dùng" : "Chuyển"}</button>
          </div>`
          )
          .join("") || '<div class="muted">Chưa đăng nhập Google. Bạn vẫn có thể xem và tải video bình thường.</div>';
      setList.querySelectorAll("[data-set-switch]").forEach((btn) => {
        btn.addEventListener("click", () => window.pineplay.switchGoogleAccount(btn.dataset.setSwitch));
      });
    }
  }

  function applySettingsToInputs() {
    const s = state.settings || {};
    $("abMainToggle").checked = s.adblockEnabled !== false;
    $("abFbToggle").checked = s.hideFacebookSponsored !== false;
    $("abDiscordToggle").checked = s.cleanDiscordPromo !== false;

    $("setAiMode").value = s.aiMode || "fast";
    $("drawerModeSelect").value = s.aiMode || "fast";
    state.chatBrainMode = s.chatBrainMode || "auto";
    syncBrainModeControls();
    if ($("setAiComputeMode")) $("setAiComputeMode").value = s.aiComputeMode || "auto";
    if ($("setOllamaUrl")) $("setOllamaUrl").value = s.ollamaUrl || "http://127.0.0.1:11434";
    if ($("setCloudSyncEnabled")) $("setCloudSyncEnabled").checked = Boolean(s.cloudSyncEnabled);
    if ($("setMobilePairingEnabled")) $("setMobilePairingEnabled").checked = Boolean(s.mobilePairingEnabled);
    if ($("setCloudBridgeUrl")) $("setCloudBridgeUrl").value = s.cloudBridgeUrl || "";
    renderWorkspacesList();
    $("setWakeWord").checked = Boolean(s.wakeWordEnabled);
    $("setAutoStart").checked = Boolean(s.autoStartWindows);
    $("setAutoSleep").checked = s.autoSleepTabs !== false;
    $("setLightMode").checked = Boolean(s.lightMode);
    if ($("setAutoUpdate")) $("setAutoUpdate").checked = Boolean(s.autoUpdateEnabled);
    $("setGpuCompat").checked = Boolean(state.gpuCompat && state.gpuCompat.disableHardwareAcceleration);
    $("setMediaDir").value = s.mediaBaseDir || "";
    $("setWhisperBin").value = s.whisperBinaryPath || "";
    $("setWhisperModel").value = s.whisperModelPath || "";
    $("setGoogleClientId").value = s.googleClientIdOverride || "";
    $("setGoogleClientSecret").placeholder = s.hasGoogleClientSecret
      ? "Đã lưu mã phụ trợ cục bộ (nhập mới để thay đổi, để trống để xóa)..."
      : "Chỉ nhập nếu dùng mã ứng dụng Google riêng...";
    $("setGeminiKey").placeholder = s.hasPersonalGeminiKey
      ? "Đã lưu khóa cá nhân (nhập mới để thay đổi)..."
      : "Nhập khóa Google AI Studio cá nhân...";
  }

  function renderUpdateState(u) {
    state.updateState = u || state.updateState;
    const cur = state.updateState || {
      status: "idle",
      availableVersion: "",
      percent: 0,
      message: "",
      isPortable: false,
      showBanner: false,
    };

    const statusEl = $("updateStatusText");
    const checkBtn = $("checkUpdatesBtn");
    const setActionBtn = $("settingsUpdateActionBtn");
    const setManualBtn = $("settingsManualDownloadBtn");

    if (statusEl) {
      statusEl.textContent = cur.message || "";
    }

    if (checkBtn && setActionBtn && setManualBtn) {
      checkBtn.classList.remove("hidden");
      checkBtn.disabled = false;
      checkBtn.textContent = "Kiểm tra cập nhật";
      setActionBtn.classList.add("hidden");
      setActionBtn.disabled = false;
      setManualBtn.classList.add("hidden");

      if (cur.status === "checking") {
        checkBtn.disabled = true;
        checkBtn.textContent = "Đang kiểm tra...";
      } else if (cur.status === "available") {
        setActionBtn.classList.remove("hidden");
        setActionBtn.textContent = cur.isPortable ? "Tải bản mới" : "Cập nhật ngay";
      } else if (cur.status === "downloading") {
        checkBtn.classList.add("hidden");
        setActionBtn.classList.remove("hidden");
        setActionBtn.disabled = true;
        setActionBtn.textContent = `Đang tải ${Math.round(cur.percent || 0)}%`;
      } else if (cur.status === "downloaded") {
        setActionBtn.classList.remove("hidden");
        setActionBtn.textContent = "Khởi động lại để cập nhật";
      } else if (cur.status === "error") {
        setActionBtn.classList.remove("hidden");
        setActionBtn.textContent = "Thử lại";
        setManualBtn.classList.remove("hidden");
      }
    }

    const bannerEl = $("updateBanner");
    const bannerText = $("updateBannerText");
    const primaryBtn = $("updatePrimaryBtn");
    const secondaryBtn = $("updateSecondaryBtn");
    const shouldShowBanner = Boolean(cur.showBanner && !(state.settings && state.settings.lightMode));

    if (bannerEl && bannerText && primaryBtn && secondaryBtn) {
      if (shouldShowBanner) {
        secondaryBtn.classList.add("hidden");
        primaryBtn.disabled = false;
        if (cur.status === "available") {
          bannerText.textContent = cur.availableVersion
            ? `Đã có PinePlay ${cur.availableVersion}`
            : "Đã có bản cập nhật mới";
          primaryBtn.textContent = cur.isPortable ? "Tải bản mới" : "Cập nhật ngay";
        } else if (cur.status === "downloading") {
          bannerText.textContent = cur.availableVersion
            ? `Đang tải PinePlay ${cur.availableVersion} (${Math.round(cur.percent || 0)}%)`
            : `Đang tải bản cập nhật (${Math.round(cur.percent || 0)}%)`;
          primaryBtn.textContent = `Đang tải ${Math.round(cur.percent || 0)}%`;
          primaryBtn.disabled = true;
        } else if (cur.status === "downloaded") {
          bannerText.textContent = cur.availableVersion
            ? `PinePlay ${cur.availableVersion} sẵn sàng cài khi khởi động lại`
            : "Sẵn sàng cài khi khởi động lại";
          primaryBtn.textContent = "Khởi động lại để cập nhật";
        } else if (cur.status === "error") {
          bannerText.textContent = cur.message || "Không thể kiểm tra hoặc tải bản cập nhật lúc này.";
          primaryBtn.textContent = "Thử lại";
          secondaryBtn.classList.remove("hidden");
        }
        bannerEl.classList.remove("hidden");
      } else {
        bannerEl.classList.add("hidden");
      }
    }

    if (state.updateBannerOpen !== shouldShowBanner) {
      state.updateBannerOpen = shouldShowBanner;
      syncOverlayToMain();
    }
  }

  async function handleUpdatePrimaryAction() {
    const cur = state.updateState || {};
    if (cur.status === "available") {
      if (cur.isPortable) {
        await window.pineplay.openManualDownload(true);
      } else {
        await window.pineplay.downloadUpdate();
      }
      return;
    }
    if (cur.status === "downloaded") {
      await window.pineplay.installUpdate();
      return;
    }
    await window.pineplay.checkForUpdates();
  }

  function updateUnreadBadges() {
    for (const key of ["facebook", "messenger", "discord"]) {
      const el = $(`badge-${key}`);
      if (!el) continue;
      const count = Number(state.unreadCounts[key] || 0);
      el.textContent = count > 99 ? "99+" : String(count);
      el.classList.toggle("hidden", count <= 0);
    }
  }

  function renderSpotlight(hits) {
    state.spotlightHits = hits || [];
    state.spotlightIdx = 0;
    const dd = $("spotlightDropdown");
    if (state.spotlightHits.length === 0) {
      closeTransientPopups();
      return;
    }
    state.spotlightOpen = true;
    state.accountMenuOpen = false;
    $("accountDropdown").classList.add("hidden");
    dd.classList.remove("hidden");

    dd.innerHTML = state.spotlightHits
      .map(
        (hit, i) => `
      <div class="spotlight-item ${i === state.spotlightIdx ? "selected" : ""}" data-spot-idx="${i}">
        <div style="min-width:0;">
          <div style="font-weight:500; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">${hit.title}</div>
          <div class="muted" style="font-size:11px;">${hit.subtitle || ""}</div>
        </div>
        <span class="spotlight-badge">${hit.badge || hit.platform}</span>
      </div>`
      )
      .join("");

    dd.querySelectorAll("[data-spot-idx]").forEach((row) => {
      row.addEventListener("click", () => selectSpotlightHit(Number(row.dataset.spotIdx)));
    });
    syncOverlayToMain();
  }

  async function selectSpotlightHit(index) {
    const hit = state.spotlightHits[index];
    closeTransientPopups();
    if (!hit) return;
    if (hit.toolRoute) {
      await navigate(hit.toolRoute);
    } else if (hit.actionPlatform) {
      await navigate(hit.actionPlatform);
    } else if (hit.platform && hit.url) {
      await navigate(hit.platform, hit.url);
    }
  }

  function handleAiResultPayload(res, opts = {}) {
    if (!res) return;
    if (res.spotlightResults) {
      if (opts.fromChatDrawer && !res.allowSpotlightFromDrawer) {
        const msg =
          res.text ||
          "Mình là Trợ lý trò chuyện — nếu bạn muốn tìm video/nhạc, hãy nói rõ ví dụ: \"tìm video ... trên YouTube\".";
        appendChatMessage({
          role: "assistant",
          kind: "chat",
          sourceLabel: "Trên máy",
          text: msg,
        });
        setDrawerContent(msg);
        openDrawer("Trả lời từ Trợ lý");
        return;
      }
      renderSpotlight(res.spotlightResults);
      return;
    }
    if (res.rawExcerpt) state.lastRawExcerpt = res.rawExcerpt;
    if (res.logId) {
      state.lastRouterLogId = res.logId;
      resetRouterFeedbackButtons();
    }
    if (res.requiresConfirm && res.pendingAction) {
      state.pendingRouterAction = {
        ...res.pendingAction,
        confirmDetails: res.confirmDetails || res.text || "",
      };
      state.lastConfirmDetails = res.confirmDetails || res.text || "";
    } else if (!res.requiresConfirm && res.logId) {
      state.pendingRouterAction = null;
      state.lastConfirmDetails = "";
    }
    if (res.statusLabel && $("drawerAiStatusBadge")) {
      $("drawerAiStatusBadge").textContent = res.statusLabel;
    }
    if (res.needsSetup) {
      $("drawerSendGeminiWebBtn").classList.remove("hidden");
    } else {
      $("drawerSendGeminiWebBtn").classList.add("hidden");
    }

    const msgKind = res.responseKind
      ? res.responseKind
      : res.requiresConfirm && res.pendingAction
        ? "yellow_confirm"
        : res.blocked
          ? "red_blocked"
          : "chat";
    const sourceLabel =
      res.sourceLabel ||
      (res.route && String(res.route).includes("cloud")
        ? "Trực tuyến"
        : state.chatBrainMode === "cloud"
          ? "Trực tuyến"
          : "Trên máy");
    const displayText = res.actionOutput || res.confirmDetails || res.text || "";
    if (displayText || msgKind === "yellow_confirm" || msgKind === "red_blocked") {
      if (
        state.activeChatStreamIndex >= 0 &&
        state.chatMessages[state.activeChatStreamIndex] &&
        msgKind === "chat"
      ) {
        const target = state.chatMessages[state.activeChatStreamIndex];
        target.text = displayText;
        target.sourceLabel = sourceLabel;
        target.logId = res.logId || target.logId;
        state.activeChatStreamIndex = -1;
        renderChatTimeline();
      } else {
        state.activeChatStreamIndex = -1;
        appendChatMessage({
          role: "assistant",
          kind: msgKind,
          sourceLabel,
          actionName: res.actionName || (res.pendingAction && res.pendingAction.action) || "",
          downgradedReason: res.downgradedReason || null,
          text: displayText,
          logId: res.logId || null,
          pendingAction: msgKind === "yellow_confirm" ? res.pendingAction || state.pendingRouterAction : null,
        });
      }
      setDrawerContent(displayText);
    }

    syncRouterDrawerBars();
    if (res.openDrawer) {
      const metaText = res.meta && res.meta.title ? res.meta.title : "Kết quả từ Trợ lý";
      openDrawer(metaText);
    } else if (res.text) {
      $("aiDoneDot").classList.remove("hidden");
      showToast(res.text);
    }
    if (res.speakResponse && res.text) {
      speakVietnamese(res.text);
    }
  }

  async function submitTextCommand(rawText, triggerSource = "keyboard", fromDrawer = false) {
    const text = String(rawText || "").trim();
    if (!text) return;
    if (state.aiBusy) {
      showToast("Trợ lý đang xử lý yêu cầu trước.");
      return;
    }
    const mode = $("drawerModeSelect").value || "fast";
    if (fromDrawer || state.drawerOpen) {
      appendChatMessage({ role: "user", text });
    }
    setAiBusyState(true, state.chatBrainMode);
    try {
      const res = await window.pineplay.submitCommand({
        text,
        triggerSource,
        mode,
        chatBrainMode: state.chatBrainMode,
      });
      if (fromDrawer && res && res.openDrawer === undefined) {
        res.openDrawer = true;
      }
      handleAiResultPayload(res);
    } catch (err) {
      handleAiResultPayload({
        ok: false,
        openDrawer: fromDrawer || state.drawerOpen,
        responseKind: "red_blocked",
        sourceLabel: state.chatBrainMode === "cloud" ? "Trực tuyến" : "Trên máy",
        text: err && err.message ? err.message : "Chưa xử lý được yêu cầu.",
      });
    } finally {
      setAiBusyState(false);
    }
  }

  async function toggleVoiceRecording() {
    if (state.recorder && state.recorder.state === "recording") {
      clearTimeout(state.recordingTimer);
      state.recorder.stop();
      return;
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true });
      state.recordingStream = stream;
      state.recordedChunks = [];
      const rec = new MediaRecorder(stream);
      state.recorder = rec;
      $("micBtn").classList.add("recording");
      showToast("Đang nghe... bấm lại mic hoặc Ctrl+Space để gửi");

      rec.ondataavailable = (ev) => {
        if (ev.data && ev.data.size > 0) state.recordedChunks.push(ev.data);
      };
      rec.onstop = async () => {
        $("micBtn").classList.remove("recording");
        stream.getTracks().forEach((t) => t.stop());
        const blob = new Blob(state.recordedChunks, { type: rec.mimeType || "audio/webm" });
        if (blob.size < 400) return;
        const base64 = await new Promise((resolve) => {
          const reader = new FileReader();
          reader.onloadend = () => {
            const parts = String(reader.result || "").split(",");
            resolve(parts[1] || "");
          };
          reader.readAsDataURL(blob);
        });
        if (!base64) return;
        const res = await window.pineplay.submitCommand({
          audio: { data: base64, mimeType: blob.type || "audio/webm" },
          triggerSource: "voice",
          mode: $("drawerModeSelect").value || "fast",
        });
        handleAiResultPayload(res);
      };

      rec.start();
      state.recordingTimer = setTimeout(() => {
        if (rec.state === "recording") rec.stop();
      }, 9500);
    } catch {
      $("micBtn").classList.remove("recording");
      showToast("Không truy cập được micro trên máy. Hãy gõ lệnh trực tiếp vào ô trên.");
    }
  }

  // --- Downloads ---
  async function refreshDownloadsList() {
    state.downloads = await window.pineplay.listDownloads();
    const listEl = $("downloadsList");
    listEl.innerHTML =
      state.downloads
        .map(
          (item) => `
      <div class="row-between" style="padding:10px 0; border-bottom:1px solid var(--border-subtle);">
        <div style="min-width:0;">
          <div style="font-weight:500; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">${item.title}</div>
          <div class="muted">${formatBytes(item.sizeBytes)} · ${item.ext}</div>
        </div>
        <div class="row">
          <button data-dl-play="${item.filePath}" data-dl-title="${item.title}">Phát</button>
          <button data-dl-pip="${item.filePath}" data-dl-title="${item.title}">Cửa sổ nổi</button>
          <button data-dl-studio="${item.filePath}">Studio</button>
          <button class="danger" data-dl-del="${item.filePath}">Xóa</button>
        </div>
      </div>`
        )
        .join("") || '<div class="muted">Chưa có tệp tải về nào.</div>';

    listEl.querySelectorAll("[data-dl-play]").forEach((btn) => {
      btn.addEventListener("click", () => {
        $("offlinePlayerCard").classList.remove("hidden");
        $("offlinePlayerTitle").textContent = btn.dataset.dlTitle;
        const v = $("offlinePlayerEl");
        v.src = "file:///" + btn.dataset.dlPlay.replace(/\\/g, "/");
        v.dataset.currentPath = btn.dataset.dlPlay;
        v.play().catch(() => null);
      });
    });
    listEl.querySelectorAll("[data-dl-pip]").forEach((btn) => {
      btn.addEventListener("click", () => {
        window.pineplay.togglePiP({ filePath: btn.dataset.dlPip, title: btn.dataset.dlTitle });
      });
    });
    listEl.querySelectorAll("[data-dl-studio]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        state.selectedClipPath = btn.dataset.dlStudio;
        await navigate("studio");
        loadStudioClip(btn.dataset.dlStudio);
      });
    });
    listEl.querySelectorAll("[data-dl-del]").forEach((btn) => {
      btn.addEventListener("click", async () => {
        await window.pineplay.deleteDownload(btn.dataset.dlDel);
        await refreshDownloadsList();
      });
    });
  }

  // --- Studio ---
  async function refreshStudioClips() {
    state.studioClips = await window.pineplay.listStudioClips();
    const el = $("studioClipList");
    el.innerHTML =
      state.studioClips
        .map(
          (clip) => `
      <div class="clip-item ${clip.filePath === state.selectedClipPath ? "active" : ""}" data-clip-path="${clip.filePath}">
        <div style="font-weight:500; white-space:nowrap; overflow:hidden; text-overflow:ellipsis;">${clip.title}</div>
        <div class="muted" style="font-size:11px;">${clip.folder} · ${formatBytes(clip.sizeBytes)}</div>
      </div>`
        )
        .join("") || '<div class="muted">Thư mục Bản ghi màn hình hiện đang trống.</div>';

    el.querySelectorAll("[data-clip-path]").forEach((item) => {
      item.addEventListener("click", () => loadStudioClip(item.dataset.clipPath));
    });
  }

  async function loadStudioClip(filePath) {
    state.selectedClipPath = filePath;
    $("studioCurrentTitle").textContent = filePath.split(/[\\/]/).pop();
    const v = $("studioPreviewVideo");
    v.src = "file:///" + filePath.replace(/\\/g, "/");
    const info = await window.pineplay.probeVideo(filePath);
    $("studioStartSec").value = 0;
    $("studioEndSec").value = info.durationSec ? Math.round(info.durationSec) : 0;
    await refreshStudioClips();
  }

  function renderStudioMasks() {
    const el = $("studioMasksList");
    if (state.studioMasks.length === 0) {
      el.innerHTML = '<div class="muted">Chưa thêm vùng che mờ nào.</div>';
      return;
    }
    el.innerHTML = state.studioMasks
      .map(
        (m, idx) => `
      <div class="row" style="margin-bottom:6px; flex-wrap:wrap;">
        <span class="muted">Vùng ${idx + 1}:</span>
        <input type="number" step="0.05" min="0" max="0.95" value="${m.x}" data-m="${idx}:x" title="Vị trí ngang (0-1)" style="width:68px;" />
        <input type="number" step="0.05" min="0" max="0.95" value="${m.y}" data-m="${idx}:y" title="Vị trí dọc (0-1)" style="width:68px;" />
        <input type="number" step="0.05" min="0.05" max="1" value="${m.w}" data-m="${idx}:w" title="Chiều rộng (0-1)" style="width:68px;" />
        <input type="number" step="0.05" min="0.05" max="1" value="${m.h}" data-m="${idx}:h" title="Chiều cao (0-1)" style="width:68px;" />
        <input type="number" min="0" value="${m.startSec}" data-m="${idx}:startSec" title="Từ giây" style="width:66px;" />
        <input type="number" min="0.5" value="${m.endSec}" data-m="${idx}:endSec" title="Đến giây" style="width:66px;" />
        <button data-del-mask="${idx}" class="danger">Xóa</button>
      </div>`
      )
      .join("");

    el.querySelectorAll("[data-m]").forEach((inp) => {
      inp.addEventListener("change", () => {
        const [idxStr, field] = inp.dataset.m.split(":");
        state.studioMasks[Number(idxStr)][field] = Number(inp.value || 0);
      });
    });
    el.querySelectorAll("[data-del-mask]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.studioMasks.splice(Number(btn.dataset.delMask), 1);
        renderStudioMasks();
      });
    });
  }

  // --- Scripts & Snippets ---
  async function refreshScriptsView() {
    const projects = await window.pineplay.getSyncItems("projects");
    $("projectsList").innerHTML =
      projects
        .map(
          (p) => `
      <div class="row-between" style="padding:7px 0; border-bottom:1px solid var(--border-subtle);">
        <div><strong>${p.payload.title || "Dự án"}</strong></div>
        <div class="row">
          <button data-proj-load="${p.item_id}">Mở</button>
          <button class="danger" data-proj-del="${p.item_id}">Xóa</button>
        </div>
      </div>`
        )
        .join("") || '<div class="muted">Chưa có dự án nào được lưu.</div>';

    $("projectsList")
      .querySelectorAll("[data-proj-load]")
      .forEach((btn) => {
        btn.addEventListener("click", () => {
          const hit = projects.find((x) => x.item_id === btn.dataset.projLoad);
          if (!hit) return;
          $("projTitle").value = hit.payload.title || "";
          $("projCharacters").value = hit.payload.characters || "";
          $("projSetting").value = hit.payload.setting || "";
          $("projStyle").value = hit.payload.style || "";
          $("projScenes").value = hit.payload.scenes || "";
        });
      });
    $("projectsList")
      .querySelectorAll("[data-proj-del]")
      .forEach((btn) => {
        btn.addEventListener("click", async () => {
          await window.pineplay.saveSyncItem("projects", btn.dataset.projDel, {}, true);
          await refreshScriptsView();
        });
      });

    const snippets = await window.pineplay.getSyncItems("snippets");
    $("snippetsList").innerHTML =
      snippets
        .map(
          (s) => `
      <div class="row-between" style="padding:6px 0; border-bottom:1px solid var(--border-subtle);">
        <div style="min-width:0;"><strong>${s.payload.title}</strong><div class="muted">${s.payload.text}</div></div>
        <div class="row">
          <button data-snip-copy="${encodeURIComponent(s.payload.text || "")}">Chép</button>
          <button class="danger" data-snip-del="${s.item_id}">Xóa</button>
        </div>
      </div>`
        )
        .join("") || '<div class="muted">Chưa có mẫu dán nhanh nào.</div>';

    $("snippetsList")
      .querySelectorAll("[data-snip-copy]")
      .forEach((btn) => {
        btn.addEventListener("click", () => {
          navigator.clipboard.writeText(decodeURIComponent(btn.dataset.snipCopy));
          showToast("Đã sao chép mẫu dán nhanh.");
        });
      });
    $("snippetsList")
      .querySelectorAll("[data-snip-del]")
      .forEach((btn) => {
        btn.addEventListener("click", async () => {
          await window.pineplay.saveSyncItem("snippets", btn.dataset.snipDel, {}, true);
          await refreshScriptsView();
        });
      });
  }

  // --- Calendar Kanban & Revenue ---
  async function refreshCalendarView() {
    const items = await window.pineplay.getSyncItems("calendar");
    const stages = [
      { key: "idea", title: "Ý tưởng", next: "editing" },
      { key: "editing", title: "Đang dựng", next: "ready" },
      { key: "ready", title: "Chờ đăng", next: "published" },
      { key: "published", title: "Đã đăng", next: "idea" },
    ];
    const cards = items.filter((i) => !i.item_id.startsWith("rev_"));
    const revs = items.filter((i) => i.item_id.startsWith("rev_"));

    $("kanbanBoard").innerHTML = stages
      .map((st) => {
        const list = cards.filter((c) => (c.payload.stage || "idea") === st.key);
        return `
        <div class="kanban-col">
          <strong>${st.title} (${list.length})</strong>
          ${list
            .map(
              (card) => `
            <div class="kanban-card">
              <div style="margin-bottom:6px;">${card.payload.title || "Ý tưởng mới"}</div>
              <div class="row-between">
                <button data-kb-next="${card.item_id}" data-next="${st.next}">Chuyển →</button>
                <button class="danger" data-kb-del="${card.item_id}">×</button>
              </div>
            </div>`
            )
            .join("")}
        </div>`;
      })
      .join("");

    $("kanbanBoard")
      .querySelectorAll("[data-kb-next]")
      .forEach((btn) => {
        btn.addEventListener("click", async () => {
          const item = cards.find((c) => c.item_id === btn.dataset.kbNext);
          if (!item) return;
          await window.pineplay.saveSyncItem(
            "calendar",
            item.item_id,
            { ...item.payload, stage: btn.dataset.next },
            false
          );
          await refreshCalendarView();
        });
      });
    $("kanbanBoard")
      .querySelectorAll("[data-kb-del]")
      .forEach((btn) => {
        btn.addEventListener("click", async () => {
          await window.pineplay.saveSyncItem("calendar", btn.dataset.kbDel, {}, true);
          await refreshCalendarView();
        });
      });

    $("revenueList").innerHTML =
      revs
        .map(
          (r) =>
            `<div class="row-between" style="padding:5px 0; border-bottom:1px solid var(--border-subtle);"><span>Tháng ${r.payload.month}: <strong>${r.payload.views}</strong> lượt xem · <strong>${r.payload.money}</strong></span><button class="danger" data-rev-del="${r.item_id}">Xóa</button></div>`
        )
        .join("") || "Chưa có số liệu tháng nào.";
    $("revenueList")
      .querySelectorAll("[data-rev-del]")
      .forEach((btn) => {
        btn.addEventListener("click", async () => {
          await window.pineplay.saveSyncItem("calendar", btn.dataset.revDel, {}, true);
          await refreshCalendarView();
        });
      });
  }

  async function refreshStorageStats() {
    const st = await window.pineplay.getStorageStats();
    $("storageStatsLabel").textContent = `Đã dùng: ${formatBytes(st.totalBytes)} (Tải về ${formatBytes(
      st.downloadsBytes
    )} · Đã xuất ${formatBytes(st.exportsBytes)})`;
  }

  function wireEvents() {
    $("winMinBtn").addEventListener("click", () => window.pineplay.windowAction("minimize"));
    $("winMaxBtn").addEventListener("click", () => window.pineplay.windowAction("maximize"));
    $("winCloseBtn").addEventListener("click", () => window.pineplay.windowAction("close"));

    const sidebar = $("sidebar");
    $("toggleSidebarBtn").addEventListener("click", () => {
      state.sidebarExpanded = !state.sidebarExpanded;
      sidebar.classList.toggle("expanded", state.sidebarExpanded);
      syncOverlayToMain();
    });
    sidebar.addEventListener("mouseenter", () => {
      if (!state.sidebarExpanded) {
        state.sidebarExpanded = true;
        sidebar.classList.add("expanded");
        syncOverlayToMain();
      }
    });
    sidebar.addEventListener("mouseleave", () => {
      if (state.sidebarExpanded) {
        state.sidebarExpanded = false;
        sidebar.classList.remove("expanded");
        syncOverlayToMain();
      }
    });

    document.querySelectorAll(".nav-item[data-route]").forEach((btn) => {
      btn.addEventListener("click", () => navigate(btn.dataset.route));
    });

    $("topAdblockBtn").addEventListener("click", () => navigate("adblock"));
    $("topDrawerBtn").addEventListener("click", () => {
      if (state.drawerOpen) closeDrawer(true);
      else openDrawer();
    });

    $("accountSwitchBtn").addEventListener("click", () => {
      state.accountMenuOpen = !state.accountMenuOpen;
      state.spotlightOpen = false;
      $("spotlightDropdown").classList.add("hidden");
      $("accountDropdown").classList.toggle("hidden", !state.accountMenuOpen);
      syncOverlayToMain();
    });

    // Command Bar
    const cmdInput = $("commandInput");
    cmdInput.addEventListener("keydown", async (ev) => {
      if (state.spotlightOpen) {
        if (ev.key === "ArrowDown") {
          ev.preventDefault();
          state.spotlightIdx = (state.spotlightIdx + 1) % Math.max(1, state.spotlightHits.length);
          renderSpotlight(state.spotlightHits);
          return;
        }
        if (ev.key === "ArrowUp") {
          ev.preventDefault();
          state.spotlightIdx =
            (state.spotlightIdx - 1 + state.spotlightHits.length) % Math.max(1, state.spotlightHits.length);
          renderSpotlight(state.spotlightHits);
          return;
        }
        if (ev.key === "Enter") {
          ev.preventDefault();
          await selectSpotlightHit(state.spotlightIdx);
          return;
        }
        if (ev.key === "Escape") {
          closeTransientPopups();
          return;
        }
      }
      if (ev.key === "Enter") {
        ev.preventDefault();
        await submitTextCommand(cmdInput.value, "keyboard");
      } else if (ev.key === "Escape") {
        closeDrawer();
      }
    });

    $("micBtn").addEventListener("click", () => toggleVoiceRecording());

    // Drawer Controls
    $("closeDrawerBtn").addEventListener("click", () => closeDrawer(true));
    if ($("drawerConfirmBtn")) $("drawerConfirmBtn").addEventListener("click", () => handleConfirmPendingAction());
    if ($("drawerCancelBtn")) $("drawerCancelBtn").addEventListener("click", () => handleCancelPendingAction());
    if ($("drawerFeedbackOkBtn")) $("drawerFeedbackOkBtn").addEventListener("click", () => sendRouterFeedback("ok"));
    if ($("drawerFeedbackBadBtn")) $("drawerFeedbackBadBtn").addEventListener("click", () => sendRouterFeedback("bad"));
    if ($("drawerClearBtn")) {
      $("drawerClearBtn").addEventListener("click", () => {
        state.lastRouterLogId = null;
        state.pendingRouterAction = null;
        state.lastConfirmDetails = "";
        state.lastRawExcerpt = "";
        state.chatMessages = [];
        state.activeChatStreamIndex = -1;
        resetRouterFeedbackButtons();
        renderChatTimeline();
        setDrawerContent("");
        syncRouterDrawerBars();
      });
    }
    const handleBrainModeChange = async (nextMode) => {
      const cleanMode = ["auto", "local_fast", "local_pro", "cloud"].includes(nextMode)
        ? nextMode
        : "auto";
      state.chatBrainMode = cleanMode;
      state.settings = { ...state.settings, chatBrainMode: cleanMode };
      syncBrainModeControls();
      await window.pineplay.updateSettings({ chatBrainMode: cleanMode });
      showToast(`Đã chuyển sang chế độ: ${getChatModeLabel(cleanMode)}.`);
    };
    if ($("drawerBrainModeSelect")) {
      $("drawerBrainModeSelect").addEventListener("change", (e) => handleBrainModeChange(e.target.value));
    }
    if ($("setChatBrainMode")) {
      $("setChatBrainMode").addEventListener("change", (e) => handleBrainModeChange(e.target.value));
    }
    if ($("drawerStopRequestBtn")) {
      $("drawerStopRequestBtn").addEventListener("click", async () => {
        if (window.pineplay && typeof window.pineplay.cancelAiRequest === "function") {
          await window.pineplay.cancelAiRequest();
        }
        setAiBusyState(false);
        showToast("Đã dừng yêu cầu.");
      });
    }
    if ($("drawerFreeMemBtn")) {
      $("drawerFreeMemBtn").addEventListener("click", async () => {
        if (!window.pineplay || typeof window.pineplay.freeAiMemory !== "function") return;
        const btn = $("drawerFreeMemBtn");
        btn.disabled = true;
        try {
          const res = await window.pineplay.freeAiMemory();
          showToast((res && res.message) || "Đã giải phóng bộ nhớ mô hình trên máy.");
        } catch {
          showToast("Chưa giải phóng được bộ nhớ.");
        } finally {
          btn.disabled = false;
        }
      });
    }
    if ($("drawerRemoteScreenBtn")) {
      $("drawerRemoteScreenBtn").addEventListener("click", async () => {
        await setRemoteScreenEnabled(!(state.remoteScreen && state.remoteScreen.enabled));
      });
    }
    if ($("setRemoteScreenToggle")) {
      $("setRemoteScreenToggle").addEventListener("change", async (e) => {
        await setRemoteScreenEnabled(Boolean(e.target.checked));
      });
    }
    if ($("setRemoteScreenReconnectBtn")) {
      $("setRemoteScreenReconnectBtn").addEventListener("click", async () => {
        if (!window.pineplay || typeof window.pineplay.reconnectRemoteScreen !== "function") return;
        const btn = $("setRemoteScreenReconnectBtn");
        btn.disabled = true;
        try {
          const res = await window.pineplay.reconnectRemoteScreen();
          renderRemoteScreenStatus(res);
          if (res && res.ok === false && res.error) {
            showToast(res.error);
          } else {
            showToast("Đã làm mới kết nối chia sẻ màn hình.");
          }
        } finally {
          btn.disabled = false;
        }
      });
    }
    $("pinDrawerBtn").addEventListener("click", () => {
      state.drawerPinned = !state.drawerPinned;
      $("pinDrawerBtn").style.opacity = state.drawerPinned ? "1" : "0.6";
      $("pinDrawerBtn").setAttribute("aria-pressed", state.drawerPinned ? "true" : "false");
      showToast(state.drawerPinned ? "Đã ghim ngăn trợ lý." : "Đã bỏ ghim.");
    });
    $("openGeminiWebBtn").addEventListener("click", () => navigate("gemini"));
    $("drawerSendGeminiWebBtn").addEventListener("click", async () => {
      const prompt = state.lastRawExcerpt || $("drawerResultText").value;
      await window.pineplay.handoffToGeminiWeb(prompt);
      closeDrawer(true);
    });
    $("drawerSpeakBtn").addEventListener("click", () => speakVietnamese($("drawerResultText").value));
    $("drawerStopSpeakBtn").addEventListener("click", () => stopSpeaking());
    $("drawerCopyBtn").addEventListener("click", () => {
      navigator.clipboard.writeText($("drawerResultText").value || "");
      showToast("Đã sao chép.");
    });
    $("drawerPushScriptBtn").addEventListener("click", async () => {
      const content = $("drawerResultText").value || "";
      $("projScenes").value = content;
      await navigate("scripts");
      showToast("Đã chuyển nội dung sang Kịch bản.");
    });
    const sendDrawerFollowup = async () => {
      const inp = $("drawerFollowupInput");
      const q = inp.value.trim();
      if (!q || state.aiBusy) return;
      const history = state.chatMessages
        .filter((m) => (m.role === "user" || m.kind === "chat") && m.text)
        .slice(-8)
        .map((m) => ({
          role: m.role === "user" ? "user" : "assistant",
          content: String(m.text).slice(0, 1500),
        }));
      inp.value = "";
      appendChatMessage({ role: "user", text: q });
      openDrawer();
      setAiBusyState(true, state.chatBrainMode);
      try {
        const res = await window.pineplay.askFollowUp(
          q,
          $("drawerResultText").value,
          $("drawerModeSelect").value,
          state.chatBrainMode,
          history
        );
        if (res && res.needsSetup) $("drawerSendGeminiWebBtn").classList.remove("hidden");
        if (res) {
          handleAiResultPayload({ ...res, openDrawer: true }, { fromChatDrawer: true });
        }
      } catch (err) {
        handleAiResultPayload(
          {
            ok: false,
            openDrawer: true,
            responseKind: "red_blocked",
            sourceLabel: state.chatBrainMode === "cloud" ? "Trực tuyến" : "Trên máy",
            text: err && err.message ? err.message : "Chưa xử lý được câu hỏi.",
          },
          { fromChatDrawer: true }
        );
      } finally {
        setAiBusyState(false);
      }
    };
    $("drawerFollowupBtn").addEventListener("click", () => sendDrawerFollowup());
    $("drawerFollowupInput").addEventListener("keydown", (ev) => {
      if (ev.key === "Enter" && !ev.shiftKey) {
        ev.preventDefault();
        sendDrawerFollowup();
      }
    });

    // Global Esc & outside click dismissal
    document.addEventListener("keydown", (ev) => {
      if (ev.key === "Escape") {
        closeTransientPopups();
        closeDrawer();
      }
    });
    document.addEventListener("click", (ev) => {
      if (!ev.target.closest(".command-wrap") && !ev.target.closest("#spotlightDropdown")) {
        if (state.spotlightOpen) closeTransientPopups();
      }
      if (!ev.target.closest("#accountSwitchBtn") && !ev.target.closest("#accountDropdown")) {
        if (state.accountMenuOpen) closeTransientPopups();
      }
    });

    // Bottom media bar
    $("bottomPrevBtn").addEventListener("click", () => window.pineplay.mediaControl("prev"));
    $("bottomBack10Btn").addEventListener("click", () => window.pineplay.mediaControl("seekRel", -10));
    $("bottomToggleBtn").addEventListener("click", () => window.pineplay.mediaControl("toggle"));
    $("bottomFwd10Btn").addEventListener("click", () => window.pineplay.mediaControl("seekRel", 10));
    $("bottomNextBtn").addEventListener("click", () => window.pineplay.mediaControl("next"));
    $("bottomPipBtn").addEventListener("click", () => window.pineplay.togglePiP());

    // Adblock single card
    $("abMainToggle").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ adblockEnabled: e.target.checked })
    );
    $("abFbToggle").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ hideFacebookSponsored: e.target.checked })
    );
    $("abDiscordToggle").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ cleanDiscordPromo: e.target.checked })
    );

    // Downloads
    $("dlStartBtn").addEventListener("click", async () => {
      const url = $("dlUrlInput").value.trim();
      const quality = $("dlQualitySelect").value;
      if (!url) return showToast("Hãy dán đường dẫn video trước.");
      $("dlProgressWrap").classList.remove("hidden");
      $("dlStatusText").textContent = "Đang chuẩn bị tải...";
      try {
        const res = await window.pineplay.downloadVideo(url, quality);
        state.activeDownloadJobId = res.jobId || "";
        $("dlUrlInput").value = "";
        await refreshDownloadsList();
      } catch (err) {
        showToast(err.message);
      } finally {
        $("dlProgressWrap").classList.add("hidden");
      }
    });
    $("dlCancelBtn").addEventListener("click", () => {
      if (state.activeDownloadJobId) window.pineplay.cancelDownload(state.activeDownloadJobId);
    });
    $("dlOpenFolderBtn").addEventListener("click", () => window.pineplay.openFolder("downloads"));
    $("offlineCloseBtn").addEventListener("click", () => {
      $("offlinePlayerEl").pause();
      $("offlinePlayerCard").classList.add("hidden");
    });
    $("offlinePipBtn").addEventListener("click", () => {
      window.pineplay.togglePiP({
        filePath: $("offlinePlayerEl").dataset.currentPath || "",
        title: $("offlinePlayerTitle").textContent,
      });
    });

    // Studio
    $("studioOpenExportDirBtn").addEventListener("click", () => window.pineplay.openFolder("exports"));
    $("studioPickFileBtn").addEventListener("click", async () => {
      const p = await window.pineplay.pickFile([{ name: "Video", extensions: ["mp4", "mov", "mkv", "webm"] }]);
      if (p) loadStudioClip(p);
    });
    $("studioPickLogoBtn").addEventListener("click", async () => {
      const p = await window.pineplay.pickFile([{ name: "Hình ảnh", extensions: ["png", "jpg", "webp"] }]);
      if (p) $("studioLogoPath").value = p;
    });
    $("studioAddMaskBtn").addEventListener("click", () => {
      state.studioMasks.push({ x: 0.25, y: 0.65, w: 0.4, h: 0.15, startSec: 0, endSec: 5, strength: 18 });
      renderStudioMasks();
    });
    $("studioExportBtn").addEventListener("click", async () => {
      if (!state.selectedClipPath) return showToast("Hãy chọn video nguồn trước.");
      $("studioCancelBtn").classList.remove("hidden");
      try {
        const res = await window.pineplay.exportStudioClip({
          inputPath: state.selectedClipPath,
          startSec: Number($("studioStartSec").value || 0),
          endSec: Number($("studioEndSec").value || 0),
          aspectMode: $("studioAspectMode").value,
          focusX: Number($("studioFocusX").value || 0.5),
          blurMasks: state.studioMasks,
          logoPath: $("studioLogoPath").value,
          logoPosition: $("studioLogoPos").value,
        });
        $("studioProgressText").textContent = `Đã xuất xong: ${res.outputPath}`;
        showToast("Đã xuất video hoàn tất!");
      } catch (err) {
        $("studioProgressText").textContent = err.message;
      } finally {
        $("studioCancelBtn").classList.add("hidden");
      }
    });
    $("studioCancelBtn").addEventListener("click", () => window.pineplay.cancelStudioExport());
    $("studioThumbBtn").addEventListener("click", async () => {
      if (!state.selectedClipPath) return showToast("Hãy chọn video nguồn trước.");
      const t = $("studioPreviewVideo").currentTime || 1;
      const res = await window.pineplay.captureThumbnail({ inputPath: state.selectedClipPath, timeSec: t });
      $("studioProgressText").textContent = `Đã chụp ảnh bìa: ${res.outputPath}`;
      showToast("Đã lưu ảnh bìa vào thư mục Thumbnail.");
    });
    $("studioMp3Btn").addEventListener("click", async () => {
      if (!state.selectedClipPath) return showToast("Hãy chọn video nguồn trước.");
      const res = await window.pineplay.extractAudio({ inputPath: state.selectedClipPath, format: "mp3" });
      $("studioProgressText").textContent = `Đã tách nhạc MP3: ${res.outputPath}`;
    });
    $("studioWavBtn").addEventListener("click", async () => {
      if (!state.selectedClipPath) return showToast("Hãy chọn video nguồn trước.");
      const res = await window.pineplay.extractAudio({ inputPath: state.selectedClipPath, format: "wav" });
      $("studioProgressText").textContent = `Đã tách âm WAV: ${res.outputPath}`;
    });
    $("studioSubBtn").addEventListener("click", async () => {
      if (!state.selectedClipPath) return showToast("Hãy chọn video nguồn trước.");
      try {
        const res = await window.pineplay.runOfflineSubtitles({ inputPath: state.selectedClipPath });
        $("studioProgressText").textContent = `Đã tạo phụ đề: ${res.srtPath}`;
      } catch (err) {
        showToast(err.message);
      }
    });

    // Scripts
    $("saveProjectBtn").addEventListener("click", async () => {
      const title = $("projTitle").value.trim() || `Dự án ${new Date().toLocaleDateString("vi-VN")}`;
      await window.pineplay.saveSyncItem(
        "projects",
        `proj_${Date.now()}`,
        {
          title,
          characters: $("projCharacters").value,
          setting: $("projSetting").value,
          style: $("projStyle").value,
          scenes: $("projScenes").value,
        },
        false
      );
      showToast("Đã lưu dự án.");
      await refreshScriptsView();
    });
    const copyCaptionFormat = (platformName) => {
      const title = $("capTitle").value.trim();
      const body = $("capBody").value.trim();
      const tags = $("capTags").value.trim();
      const formatted =
        platformName === "YouTube Shorts"
          ? `${title}\n\n${body}\n\n#Shorts ${tags}`.trim()
          : platformName === "TikTok"
            ? `${title} — ${body} ${tags}`.trim()
            : `${title}\n${body}\n\n${tags}`.trim();
      navigator.clipboard.writeText(formatted);
      showToast(`Đã chép mô tả chuẩn ${platformName}.`);
    };
    $("copyCapYt").addEventListener("click", () => copyCaptionFormat("YouTube Shorts"));
    $("copyCapTt").addEventListener("click", () => copyCaptionFormat("TikTok"));
    $("copyCapFb").addEventListener("click", () => copyCaptionFormat("Facebook Reels"));
    $("addSnippetBtn").addEventListener("click", async () => {
      const title = $("snippetTitle").value.trim();
      const text = $("snippetText").value.trim();
      if (!title || !text) return showToast("Nhập đủ tên và nội dung mẫu.");
      await window.pineplay.saveSyncItem("snippets", `snip_${Date.now()}`, { title, text }, false);
      $("snippetTitle").value = "";
      $("snippetText").value = "";
      await refreshScriptsView();
    });

    // Calendar
    $("calAddBtn").addEventListener("click", async () => {
      const title = $("calNewTitle").value.trim();
      if (!title) return;
      await window.pineplay.saveSyncItem(
        "calendar",
        `cal_${Date.now()}`,
        { title, stage: $("calNewStage").value },
        false
      );
      $("calNewTitle").value = "";
      await refreshCalendarView();
    });
    $("revAddBtn").addEventListener("click", async () => {
      const month = $("revMonth").value.trim();
      if (!month) return;
      await window.pineplay.saveSyncItem(
        "calendar",
        `rev_${Date.now()}`,
        { month, views: Number($("revViews").value || 0), money: $("revMoney").value.trim() || "0" },
        false
      );
      $("revMonth").value = "";
      $("revViews").value = "";
      $("revMoney").value = "";
      await refreshCalendarView();
    });

    // Settings
    $("setAddGoogleBtn").addEventListener("click", async () => {
      try {
        await window.pineplay.addGoogleAccount();
        showToast("Đã thêm tài khoản Google.");
      } catch (err) {
        showToast(err.message);
      }
    });
    $("setSyncNowBtn").addEventListener("click", async () => {
      try {
        await window.pineplay.syncNow();
        showToast("Đã đồng bộ.");
      } catch (err) {
        showToast(err.message);
      }
    });
    $("setLogoutBtn").addEventListener("click", () => window.pineplay.logoutAccount());
    $("setDeleteAccBtn").addEventListener("click", async () => {
      if (!confirm("Bạn có chắc chắn muốn xóa vĩnh viễn tài khoản và dữ liệu đồng bộ này?")) return;
      try {
        await window.pineplay.deleteAccount();
        showToast("Đã xóa tài khoản và dữ liệu.");
      } catch (err) {
        showToast(err.message);
      }
    });
    $("saveGoogleClientBtn").addEventListener("click", () => {
      window.pineplay.updateSettings({ googleClientIdOverride: $("setGoogleClientId").value.trim() });
      showToast("Đã lưu mã ứng dụng Google.");
    });
    $("saveGoogleSecretBtn").addEventListener("click", async () => {
      const secretVal = $("setGoogleClientSecret").value.trim();
      await window.pineplay.setGoogleClientSecret(secretVal);
      $("setGoogleClientSecret").value = "";
      showToast(
        secretVal
          ? "Đã mã hóa và lưu mã phụ trợ cục bộ."
          : "Đã xóa mã phụ trợ cục bộ, chuyển sang dùng máy chủ mặc định."
      );
    });
    $("setAiMode").addEventListener("change", (e) => {
      $("drawerModeSelect").value = e.target.value;
      window.pineplay.updateSettings({ aiMode: e.target.value });
    });
    if ($("setAiComputeMode")) {
      $("setAiComputeMode").addEventListener("change", async (e) => {
        await window.pineplay.updateSettings({ aiComputeMode: e.target.value });
        await refreshAiHardwareAndModelStatus();
      });
    }
    if ($("refreshModelStatusBtn")) {
      $("refreshModelStatusBtn").addEventListener("click", () => refreshAiHardwareAndModelStatus());
    }
    if ($("downloadSharedModelBtn")) {
      $("downloadSharedModelBtn").addEventListener("click", async () => {
        const btn = $("downloadSharedModelBtn");
        btn.disabled = true;
        btn.textContent = "Đang chuẩn bị...";
        try {
          const res = await window.pineplay.downloadSharedModel();
          $("modelStatusText").textContent = (res && res.message) || "Hoàn tất.";
          showToast((res && res.message) || "Hoàn tất cài đặt mô hình nhẹ.");
        } catch (err) {
          showToast(err && err.message ? err.message : "Chưa tải được mô hình nhẹ.");
        } finally {
          await refreshAiHardwareAndModelStatus();
        }
      });
    }
    if ($("addWorkspaceBtn")) {
      $("addWorkspaceBtn").addEventListener("click", async () => {
        const updated = await window.pineplay.addAllowedWorkspace();
        state.settings = updated || state.settings;
        renderWorkspacesList();
      });
    }
    if ($("saveOllamaUrlBtn")) {
      $("saveOllamaUrlBtn").addEventListener("click", async () => {
        const url = $("setOllamaUrl").value.trim() || "http://127.0.0.1:11434";
        await window.pineplay.updateSettings({ ollamaUrl: url });
        showToast("Đã lưu địa chỉ máy chủ trợ lý cục bộ.");
        await refreshAiHardwareAndModelStatus();
      });
    }
    if ($("setCloudSyncEnabled")) {
      $("setCloudSyncEnabled").addEventListener("change", (e) => {
        window.pineplay.updateSettings({ cloudSyncEnabled: e.target.checked });
      });
    }
    if ($("setMobilePairingEnabled")) {
      $("setMobilePairingEnabled").addEventListener("change", (e) => {
        window.pineplay.updateSettings({ mobilePairingEnabled: e.target.checked });
      });
    }
    if ($("saveCloudBridgeUrlBtn")) {
      $("saveCloudBridgeUrlBtn").addEventListener("click", () => {
        window.pineplay.updateSettings({ cloudBridgeUrl: $("setCloudBridgeUrl").value.trim() });
        showToast("Đã lưu địa chỉ trạm đồng bộ riêng.");
      });
    }
    $("saveGeminiKeyBtn").addEventListener("click", async () => {
      const k = $("setGeminiKey").value.trim();
      await window.pineplay.setPersonalGeminiKey(k);
      $("setGeminiKey").value = "";
      showToast(k ? "Đã mã hóa và lưu khóa cá nhân." : "Đã gỡ khóa cá nhân.");
    });
    $("setWakeWord").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ wakeWordEnabled: e.target.checked })
    );
    $("setAutoStart").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ autoStartWindows: e.target.checked })
    );
    $("setAutoSleep").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ autoSleepTabs: e.target.checked })
    );
    $("setLightMode").addEventListener("change", (e) =>
      window.pineplay.updateSettings({ lightMode: e.target.checked })
    );
    $("setGpuCompat").addEventListener("change", async (e) => {
      state.gpuCompat = await window.pineplay.setGpuCompat(e.target.checked);
      $("relaunchAppBtn").classList.remove("hidden");
      showToast("Đã lưu chế độ đồ họa tương thích. Bấm Khởi động lại ngay để áp dụng.");
    });
    $("relaunchAppBtn").addEventListener("click", () => window.pineplay.relaunchApp());
    $("pickMediaDirBtn").addEventListener("click", async () => {
      const dir = await window.pineplay.pickDirectory();
      if (dir) {
        await window.pineplay.updateSettings({ mediaBaseDir: dir });
        await refreshStorageStats();
      }
    });
    $("openMediaDirBtn").addEventListener("click", () => window.pineplay.openFolder("base"));
    $("pickWhisperBinBtn").addEventListener("click", async () => {
      const f = await window.pineplay.pickFile();
      if (f) window.pineplay.updateSettings({ whisperBinaryPath: f });
    });
    $("pickWhisperModelBtn").addEventListener("click", async () => {
      const f = await window.pineplay.pickFile();
      if (f) window.pineplay.updateSettings({ whisperModelPath: f });
    });
    $("clearCacheBtn").addEventListener("click", async () => {
      await window.pineplay.clearCache();
      showToast("Đã dọn bộ nhớ đệm, vẫn giữ nguyên đăng nhập.");
    });
    $("setAutoUpdate").addEventListener("change", async (e) => {
      const enabled = Boolean(e.target.checked);
      await window.pineplay.updateSettings({ autoUpdateEnabled: enabled });
      showToast(
        enabled
          ? "Đã bật tự động tải và cài khi khởi động lại."
          : "Đã chuyển sang chế độ bấm để cập nhật."
      );
    });
    $("checkUpdatesBtn").addEventListener("click", () => {
      window.pineplay.checkForUpdates();
    });
    $("settingsUpdateActionBtn").addEventListener("click", () => handleUpdatePrimaryAction());
    $("settingsManualDownloadBtn").addEventListener("click", () =>
      window.pineplay.openManualDownload(Boolean(state.updateState && state.updateState.isPortable))
    );
    $("updatePrimaryBtn").addEventListener("click", () => handleUpdatePrimaryAction());
    $("updateSecondaryBtn").addEventListener("click", () =>
      window.pineplay.openManualDownload(Boolean(state.updateState && state.updateState.isPortable))
    );
    $("updateDismissBtn").addEventListener("click", async () => {
      const next = await window.pineplay.dismissUpdateBanner();
      if (next) renderUpdateState(next);
      else {
        state.updateBannerOpen = false;
        $("updateBanner").classList.add("hidden");
        syncOverlayToMain();
      }
    });

    // Quick Capture Modal
    $("quickCaptureCloseBtn").addEventListener("click", () => {
      state.modalOpen = false;
      $("quickCaptureModal").classList.add("hidden");
      syncOverlayToMain();
    });
    $("quickCaptureSaveBtn").addEventListener("click", async () => {
      const note = $("quickCaptureText").value.trim();
      if (!note) return;
      await window.pineplay.saveSyncItem("ideas", `idea_${Date.now()}`, { note }, false);
      $("quickCaptureText").value = "";
      state.modalOpen = false;
      $("quickCaptureModal").classList.add("hidden");
      syncOverlayToMain();
      showToast("Đã lưu nhanh ý tưởng.");
    });

    // Push events from Main process
    window.pineplay.onEvent("app:state-updated", (payload) => {
      state.route = payload.route || state.route;
      state.accounts = payload.accounts || [];
      state.activeAccount = payload.activeAccount || null;
      state.settings = payload.settings || {};
      state.unreadCounts = payload.unreadCounts || state.unreadCounts;
      state.hasAiCredential = Boolean(payload.hasAiCredential);
      state.gpuCompat = payload.gpuCompat || state.gpuCompat;
      updateSidebarNavActive();
      renderAccountHeaderAndList();
      applySettingsToInputs();
      renderUpdateState();
      updateUnreadBadges();
    });

    window.pineplay.onEvent("platform:unread-updated", (counts) => {
      state.unreadCounts = counts || state.unreadCounts;
      updateUnreadBadges();
    });

    window.pineplay.onEvent("media:now-playing", (info) => {
      if (!info || !info.title) return;
      state.hasActiveMedia = true;
      $("bottomMediaBar").classList.remove("hidden");
      $("bottomPlayTitle").textContent = info.title;
      $("bottomPlayAuthor").textContent = info.author ? `· ${info.author}` : "";
      $("bottomTimeLabel").textContent = `${formatDuration(info.currentTime)} / ${formatDuration(info.duration)}`;
      syncOverlayToMain();
    });

    window.pineplay.onEvent("download:progress", (p) => {
      $("dlProgressWrap").classList.remove("hidden");
      $("dlStatusText").textContent = `${p.stage} (${p.percent}%)`;
    });

    window.pineplay.onEvent("studio:progress", (p) => {
      $("studioProgressText").textContent = `${p.stage} (${p.percent}%)`;
    });

    window.pineplay.onEvent("studio:recordings-updated", () => {
      if (state.route === "studio") refreshStudioClips();
    });

    window.pineplay.onEvent("ai:progress", (p) => {
      setAiBusyState(Boolean(p && p.busy), p && p.chatBrainMode);
    });

    window.pineplay.onEvent("model:progress", (p) => {
      const el = $("modelStatusText");
      if (el && p && p.stage) {
        el.textContent = p.stage;
      }
    });

    window.pineplay.onEvent("remote-screen:status-changed", (rs) => {
      renderRemoteScreenStatus(rs);
    });

    window.pineplay.onEvent("ai:stream-delta", (p) => {
      if (p && p.text) {
        if (state.activeChatStreamIndex >= 0 && state.chatMessages[state.activeChatStreamIndex]) {
          state.chatMessages[state.activeChatStreamIndex].text = p.text;
          renderChatTimeline();
        } else {
          state.activeChatStreamIndex = appendChatMessage({
            role: "assistant",
            kind: "chat",
            sourceLabel: state.chatBrainMode === "cloud" ? "Trực tuyến" : "Trên máy",
            text: p.text,
          });
        }
        setDrawerContent(p.text);
        if (!state.drawerOpen) $("aiDoneDot").classList.remove("hidden");
      }
    });

    window.pineplay.onEvent("update:state", (u) => {
      renderUpdateState(u);
    });
    window.pineplay.onEvent("update:up-to-date", () => {
      if (state.route === "settings") showToast("Bạn đang dùng bản mới nhất.");
    });
    window.pineplay.onEvent("update:error", (e) => {
      if (state.route === "settings" && e && e.message) showToast(e.message);
    });

    window.pineplay.onEvent("ai:result", (res) => handleAiResultPayload(res));
    window.pineplay.onEvent("shortcut:voice", () => toggleVoiceRecording());
    window.pineplay.onEvent("shortcut:quick-capture", () => {
      state.modalOpen = true;
      $("quickCaptureModal").classList.remove("hidden");
      $("quickCaptureText").focus();
      syncOverlayToMain();
    });
    window.pineplay.onEvent("shortcut:focus-mode", () => {
      state.focusMode = !state.focusMode;
      if (state.focusMode) closeDrawer(true);
      syncOverlayToMain();
      showToast(state.focusMode ? "Đã bật chế độ tập trung." : "Đã tắt chế độ tập trung.");
    });
  }

  async function init() {
    wireEvents();
    try {
      const boot = await window.pineplay.getBootstrapState();
      state.route = boot.route || "youtube";
      state.accounts = boot.accounts || [];
      state.activeAccount = boot.activeAccount || null;
      state.settings = boot.settings || {};
      state.unreadCounts = boot.unreadCounts || state.unreadCounts;
      state.hasAiCredential = Boolean(boot.hasAiCredential);
      state.gpuCompat = boot.gpuCompat || null;
      if (boot.appVersion) {
        $("appVersionLabel").textContent = `Phiên bản ${boot.appVersion}`;
      }
      state.drawerOpen = false;
      state.drawerPinned = false;
      $("pinDrawerBtn").style.opacity = "0.6";
      $("pinDrawerBtn").setAttribute("aria-pressed", "false");
      $("aiDrawer").classList.remove("open");
      state.lastRouterLogId = null;
      state.pendingRouterAction = null;
      state.lastConfirmDetails = "";
      state.chatBrainMode = state.settings.chatBrainMode || "auto";
      state.chatMessages = [];
      state.activeChatStreamIndex = -1;
      renderChatTimeline();
      setDrawerContent("");
      syncRouterDrawerBars();
      refreshBrainStatus();
      refreshRemoteScreenStatus();
      updateSidebarNavActive();
      syncOverlayToMain();
      renderAccountHeaderAndList();
      applySettingsToInputs();
      if (boot.updateState) renderUpdateState(boot.updateState);
      updateUnreadBadges();
      renderStudioMasks();
    } catch (err) {
      updateSidebarNavActive();
      showToast("Khởi tạo một phần cấu hình bị chậm: " + (err && err.message ? err.message : ""));
    }
  }

  init();
})();
