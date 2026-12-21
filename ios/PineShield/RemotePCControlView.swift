import SwiftUI
import WebKit

private struct RemoteScreenWebView: UIViewRepresentable {
    let sessionId: String
    let refreshToken: Int
    let iceServersJSON: String
    let isIceReady: Bool
    let refreshIce: Bool
    let onSignalOut: (String, [String: Any]) -> Void
    let onStateChange: (String) -> Void
    let onConnectionPathChange: (String) -> Void
    let onReady: (@escaping (String) -> Void) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSignalOut: onSignalOut,
            onStateChange: onStateChange,
            onConnectionPathChange: onConnectionPathChange
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "pineRemote")

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.backgroundColor = UIColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1.0)
        webView.isOpaque = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        context.coordinator.webView = webView

        let html = Self.viewerHTML
        webView.loadHTMLString(html, baseURL: AppConfig.bridgeBaseURL)

        onReady { js in
            DispatchQueue.main.async {
                context.coordinator.enqueueJS(js)
            }
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onSignalOut = onSignalOut
        context.coordinator.onStateChange = onStateChange
        context.coordinator.onConnectionPathChange = onConnectionPathChange
        if isIceReady && (context.coordinator.lastSessionId != sessionId || context.coordinator.lastRefreshToken != refreshToken) {
            context.coordinator.lastSessionId = sessionId
            context.coordinator.lastRefreshToken = refreshToken
            let refreshFlag = refreshIce ? "true" : "false"
            context.coordinator.enqueueJS("window.pineRemoteStartSession(\(Self.jsonString(sessionId)), \(iceServersJSON), \(refreshFlag));")
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.evaluateJavaScript("if(window.pineRemoteStop) window.pineRemoteStop();", completionHandler: nil)
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "pineRemote")
        coordinator.webView = nil
    }

    static func jsonString(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let str = String(data: data, encoding: .utf8),
              str.count >= 2 else {
            return "\"\""
        }
        return String(str.dropFirst().dropLast())
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onSignalOut: (String, [String: Any]) -> Void
        var onStateChange: (String) -> Void
        var onConnectionPathChange: (String) -> Void
        var lastSessionId: String = ""
        var lastRefreshToken: Int = -1
        private var pageReady = false
        private var pendingScripts: [String] = []

        init(
            onSignalOut: @escaping (String, [String: Any]) -> Void,
            onStateChange: @escaping (String) -> Void,
            onConnectionPathChange: @escaping (String) -> Void
        ) {
            self.onSignalOut = onSignalOut
            self.onStateChange = onStateChange
            self.onConnectionPathChange = onConnectionPathChange
        }

        func enqueueJS(_ js: String) {
            if !pageReady || webView == nil {
                pendingScripts.append(js)
                return
            }
            webView?.evaluateJavaScript(js, completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "pineRemote",
                  let body = message.body as? [String: Any],
                  let eventType = body["type"] as? String else { return }

            if eventType == "ready" {
                pageReady = true
                let scripts = pendingScripts
                pendingScripts.removeAll()
                for js in scripts {
                    webView?.evaluateJavaScript(js, completionHandler: nil)
                }
            } else if eventType == "signal",
                      let kind = body["kind"] as? String {
                let payload = (body["payload"] as? [String: Any]) ?? [:]
                onSignalOut(kind, payload)
            } else if eventType == "state",
                      let text = body["text"] as? String {
                onStateChange(text)
            } else if eventType == "path",
                      let mode = body["mode"] as? String {
                onConnectionPathChange(mode)
            }
        }
    }

    private static let viewerHTML = """
    <!doctype html>
    <html lang="vi">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no" />
      <style>
        html, body { margin:0; padding:0; width:100%; height:100%; background:#050507; overflow:hidden; }
        video { width:100%; height:100%; object-fit:contain; background:#050507; }
      </style>
    </head>
    <body>
      <video id="remoteVideo" autoplay playsinline muted></video>
      <script>
        (() => {
          const video = document.getElementById("remoteVideo");
          const DEFAULT_ICE_SERVERS = [
            { urls: "stun:stun.cloudflare.com:3478" },
            { urls: "stun:stun.l.google.com:19302" }
          ];
          let activeIceServers = DEFAULT_ICE_SERVERS.slice();
          let peer = null;
          let activeSessionId = "";
          let pendingCandidates = [];
          let remoteDescSet = false;
          let pathTimer = null;

          function post(msg) {
            try {
              window.webkit.messageHandlers.pineRemote.postMessage(msg);
            } catch {}
          }

          function clearPathTimer() {
            if (pathTimer) {
              clearTimeout(pathTimer);
              pathTimer = null;
            }
          }

          async function detectAndPostConnectionPath() {
            if (!peer || typeof peer.getStats !== "function") return;
            try {
              const stats = await peer.getStats();
              const byId = new Map();
              let selectedPair = null;
              stats.forEach((entry) => {
                if (entry && entry.id) byId.set(entry.id, entry);
              });
              stats.forEach((entry) => {
                if (!selectedPair && entry && entry.type === "transport" && entry.selectedCandidatePairId) {
                  selectedPair = byId.get(entry.selectedCandidatePairId) || null;
                }
              });
              if (!selectedPair) {
                stats.forEach((entry) => {
                  if (!selectedPair && entry && entry.type === "candidate-pair" && entry.state === "succeeded" && (entry.selected || entry.nominated)) {
                    selectedPair = entry;
                  }
                });
              }
              if (!selectedPair) return;
              const localCand = byId.get(selectedPair.localCandidateId);
              const remoteCand = byId.get(selectedPair.remoteCandidateId);
              if ((localCand && localCand.candidateType === "relay") || (remoteCand && remoteCand.candidateType === "relay")) {
                post({ type: "path", mode: "relay" });
              } else if (localCand || remoteCand) {
                post({ type: "path", mode: "direct" });
              }
            } catch {}
          }

          function schedulePathDetection() {
            clearPathTimer();
            detectAndPostConnectionPath();
            pathTimer = setTimeout(() => {
              detectAndPostConnectionPath();
            }, 600);
          }

          function closePeer() {
            clearPathTimer();
            pendingCandidates = [];
            remoteDescSet = false;
            if (peer) {
              try {
                peer.onicecandidate = null;
                peer.ontrack = null;
                peer.oniceconnectionstatechange = null;
                peer.onconnectionstatechange = null;
                peer.close();
              } catch {}
              peer = null;
            }
            if (video.srcObject) {
              video.srcObject = null;
            }
            post({ type: "path", mode: "unknown" });
          }

          function createViewerPeer() {
            const pc = new RTCPeerConnection({
              iceServers: activeIceServers,
              iceTransportPolicy: "all"
            });
            pc.ontrack = (ev) => {
              if (ev.streams && ev.streams[0]) {
                video.srcObject = ev.streams[0];
                video.play().catch(() => {});
                post({ type: "state", text: "Đã kết nối toàn màn hình PC" });
                schedulePathDetection();
              }
            };
            pc.onicecandidate = (ev) => {
              if (ev && ev.candidate) {
                const cand = ev.candidate.toJSON ? ev.candidate.toJSON() : ev.candidate;
                post({ type: "signal", kind: "ice", payload: { candidate: cand } });
              }
            };
            const handleState = (st) => {
              if (!peer || peer !== pc) return;
              if (st === "connected" || st === "completed") {
                post({ type: "state", text: "Đã kết nối toàn màn hình PC" });
                schedulePathDetection();
              } else if (st === "checking" || st === "connecting") {
                post({ type: "state", text: "Đang thiết lập kết nối..." });
              } else if (st === "disconnected") {
                post({ type: "path", mode: "unknown" });
                post({ type: "state", text: "Tín hiệu tạm gián đoạn — đang chờ khôi phục..." });
              } else if (st === "failed") {
                post({ type: "path", mode: "unknown" });
                post({ type: "state", text: "Mất kết nối — bấm Làm mới kết nối" });
              }
            };
            pc.oniceconnectionstatechange = () => {
              if (!peer || peer !== pc) return;
              handleState(pc.iceConnectionState);
            };
            pc.onconnectionstatechange = () => {
              if (!peer || peer !== pc) return;
              handleState(pc.connectionState);
            };
            return pc;
          }

          window.pineRemoteStop = () => {
            closePeer();
            activeSessionId = "";
          };

          window.pineRemoteStartSession = (sessionId, iceServers, refreshIce) => {
            closePeer();
            activeSessionId = sessionId || "";
            if (Array.isArray(iceServers) && iceServers.length > 0) {
              activeIceServers = iceServers;
            } else {
              activeIceServers = DEFAULT_ICE_SERVERS.slice();
            }
            if (!activeSessionId) return;
            post({ type: "path", mode: "unknown" });
            post({ type: "state", text: "Đang chờ màn hình từ PC..." });
            post({ type: "signal", kind: "request_offer", payload: { refresh_ice: Boolean(refreshIce) } });
          };

          window.pineRemoteHandleSignal = async (sig) => {
            try {
              if (!sig || !sig.kind) return;
              if (sig.kind === "pc_ready") {
                const isConnected = Boolean(peer && (peer.connectionState === "connected" || peer.iceConnectionState === "connected" || peer.iceConnectionState === "completed"));
                if (!isConnected && activeSessionId) {
                  post({ type: "state", text: "PC vừa sẵn sàng — đang kết nối..." });
                  post({ type: "signal", kind: "request_offer", payload: { refresh_ice: false } });
                }
                return;
              }
              if (sig.session_id && activeSessionId && sig.session_id !== activeSessionId) return;

              if (sig.kind === "offer" && sig.payload && sig.payload.sdp) {
                const isIceRestartOffer = Boolean(sig.payload.iceRestart);
                let reused = false;
                if (isIceRestartOffer && peer) {
                  try {
                    await peer.setRemoteDescription(new RTCSessionDescription({ type: sig.payload.type || "offer", sdp: sig.payload.sdp }));
                    remoteDescSet = true;
                    for (const c of pendingCandidates) {
                      try { await peer.addIceCandidate(new RTCIceCandidate(c)); } catch {}
                    }
                    pendingCandidates = [];
                    const restartAnswer = await peer.createAnswer();
                    await peer.setLocalDescription(restartAnswer);
                    post({ type: "signal", kind: "answer", payload: { sdp: restartAnswer.sdp, type: restartAnswer.type } });
                    reused = true;
                  } catch {
                    reused = false;
                  }
                }
                if (!reused) {
                  closePeer();
                  peer = createViewerPeer();
                  await peer.setRemoteDescription(new RTCSessionDescription({ type: sig.payload.type || "offer", sdp: sig.payload.sdp }));
                  remoteDescSet = true;
                  for (const c of pendingCandidates) {
                    try { await peer.addIceCandidate(new RTCIceCandidate(c)); } catch {}
                  }
                  pendingCandidates = [];

                  const answer = await peer.createAnswer();
                  await peer.setLocalDescription(answer);
                  post({ type: "signal", kind: "answer", payload: { sdp: answer.sdp, type: answer.type } });
                }
              } else if (sig.kind === "ice" && sig.payload && sig.payload.candidate) {
                if (!peer || !remoteDescSet) {
                  pendingCandidates.push(sig.payload.candidate);
                } else {
                  try { await peer.addIceCandidate(new RTCIceCandidate(sig.payload.candidate)); } catch {}
                }
              } else if (sig.kind === "hangup") {
                closePeer();
                post({ type: "state", text: "PC đã tạm dừng chia sẻ màn hình." });
              }
            } catch (err) {
              post({ type: "state", text: "Lỗi kết nối hình ảnh: " + (err && err.message ? err.message : "unknown") });
            }
          };

          post({ type: "ready" });
        })();
      </script>
    </body>
    </html>
    """
}

struct RemotePCControlView: View {
    @ObservedObject var vault: VaultService
    @Environment(\.dismiss) private var dismiss

    @State private var sessionId: String = "mob_\(UUID().uuidString.prefix(8))"
    @State private var refreshToken: Int = 0
    @State private var iceServersJSON: String = RemoteIceServersBundle.defaultStunFallback.iceServersJSONString()
    @State private var isIceReady: Bool = false
    @State private var lastStartWasRefresh: Bool = false
    @State private var connectionPath: String = "unknown"
    @State private var connectionStatusText: String = "Sẵn sàng kết nối tới PC"
    @State private var isFullscreenScreen: Bool = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    @State private var commandInput: String = ""
    @State private var isSending: Bool = false
    @State private var sendErrorText: String? = nil
    @State private var showAccountSwitcher: Bool = false
    @State private var commands: [RemoteCommandRecord] = []
    @State private var pollTask: Task<Void, Never>? = nil
    @State private var connectTask: Task<Void, Never>? = nil
    @State private var evalJSHandler: ((String) -> Void)? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !vault.isSignedIn {
                    unsignedPlaceholder
                } else {
                    if !isFullscreenScreen {
                        pairedAccountBar
                    }
                    screenViewerSection
                    if !isFullscreenScreen {
                        Divider().background(Color.white.opacity(0.08))
                        commandFeedSection
                        if let err = sendErrorText, !err.isEmpty {
                            Text(err)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.orange)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange.opacity(0.12))
                        }
                        commandInputBar
                    }
                }
            }
            .background(PineTheme.bg.ignoresSafeArea())
            .navigationTitle(isFullscreenScreen ? "" : "Điều khiển PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(isFullscreenScreen ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reconnectScreen()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Làm mới kết nối")
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if vault.isSignedIn {
                prepareAndStartSession(forceRefresh: false)
                startPollingLoops()
            }
        }
        .onDisappear {
            connectTask?.cancel()
            connectTask = nil
            pollTask?.cancel()
            pollTask = nil
            let sid = sessionId
            Task {
                _ = await vault.postRemoteWebRTCSignal(sessionId: sid, kind: "hangup", payload: ["reason": "ios_closed"])
            }
        }
        .sheet(isPresented: $showAccountSwitcher) {
            AccountSetupSheet(vault: vault)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var pairedAccountBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle.fill")
                .font(.caption)
                .foregroundStyle(Color.green)
            Text(vault.currentUser?.email ?? "Chưa rõ email")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer()
            Button("Đổi TK") {
                showAccountSwitcher = true
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(PineTheme.surface.opacity(0.95))
    }

    private var unsignedPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(Color.orange)
            Text("Chưa đăng nhập tài khoản Google đồng bộ")
                .font(.headline)
                .foregroundStyle(.white)
            Text("Hãy đăng nhập cùng tài khoản Google (G1) trên cả PC và iPhone trong mục Tài khoản Google để xem màn hình và gửi lệnh.")
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var screenViewerSection: some View {
        GeometryReader { geo in
            ZStack {
                RemoteScreenWebView(
                    sessionId: sessionId,
                    refreshToken: refreshToken,
                    iceServersJSON: iceServersJSON,
                    isIceReady: isIceReady,
                    refreshIce: lastStartWasRefresh,
                    onSignalOut: { kind, payload in
                        let sid = sessionId
                        Task {
                            _ = await vault.postRemoteWebRTCSignal(sessionId: sid, kind: kind, payload: payload)
                        }
                    },
                    onStateChange: { text in
                        connectionStatusText = text
                    },
                    onConnectionPathChange: { mode in
                        connectionPath = mode
                    },
                    onReady: { evalFn in
                        evalJSHandler = evalFn
                    }
                )
                .scaleEffect(zoomScale)
                .offset(panOffset)
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let next = max(1.0, min(3.5, lastZoomScale * value))
                            zoomScale = next
                        }
                        .onEnded { _ in
                            lastZoomScale = zoomScale
                            if zoomScale <= 1.02 {
                                resetZoom()
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            guard zoomScale > 1.02 else { return }
                            panOffset = CGSize(
                                width: lastPanOffset.width + value.translation.width,
                                height: lastPanOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            lastPanOffset = panOffset
                        }
                )

                VStack {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(connectionStatusText)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.62), in: Capsule())

                            if connectionPath == "direct" {
                                Label("Trực tiếp", systemImage: "bolt.horizontal.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.green)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.16), in: Capsule())
                                    .overlay(Capsule().stroke(Color.green.opacity(0.4), lineWidth: 0.75))
                            } else if connectionPath == "relay" {
                                Label("Chuyển tiếp", systemImage: "globe")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.cyan)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.cyan.opacity(0.16), in: Capsule())
                                    .overlay(Capsule().stroke(Color.cyan.opacity(0.4), lineWidth: 0.75))
                            }
                        }

                        Spacer()

                        if zoomScale > 1.05 {
                            Button("1x") {
                                resetZoom()
                            }
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: Capsule())
                            .foregroundStyle(.white)
                        }

                        Button {
                            reconnectScreen()
                        } label: {
                            Label("Làm mới", systemImage: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.65), in: Capsule())
                                .foregroundStyle(.white)
                        }

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                isFullscreenScreen.toggle()
                                resetZoom()
                            }
                        } label: {
                            Image(systemName: isFullscreenScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.caption.weight(.bold))
                                .padding(7)
                                .background(.black.opacity(0.65), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel(isFullscreenScreen ? "Thu gọn" : "Toàn màn hình")
                    }
                    .padding(10)
                    Spacer()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .background(Color(red: 0.02, green: 0.02, blue: 0.03))
        }
        .frame(maxWidth: .infinity)
        .frame(height: isFullscreenScreen ? nil : 240)
        .frame(maxHeight: isFullscreenScreen ? .infinity : 260)
    }

    private var commandFeedSection: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if commands.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.title2)
                                .foregroundStyle(Color.secondary)
                            Text("Gửi lệnh tiếng Việt tới máy tính")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Lệnh an toàn (Xanh) tự chạy. Lệnh sửa tệp/Git (Vàng) luôn đợi bạn bấm Thực hiện. Lệnh nguy hiểm (Đỏ) bị chặn cứng.")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    } else {
                        ForEach(commands) { cmd in
                            remoteCommandCard(cmd)
                                .id(cmd.commandId)
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: commands.count) { _, _ in
                if let lastId = commands.last?.commandId {
                    withAnimation {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func remoteCommandCard(_ cmd: RemoteCommandRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let text = cmd.userText, !text.isEmpty {
                HStack {
                    Spacer()
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }
            }

            if cmd.status == "blocked" || cmd.riskTier == "red" {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Đã chặn cứng vì an toàn", systemImage: "xmark.shield.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.red)
                    Text(cmd.resultText ?? "Lệnh nằm ngoài vùng cho phép.")
                        .font(.caption)
                        .foregroundStyle(.white)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.red.opacity(0.45), lineWidth: 1))
            } else if cmd.status == "pending_confirm" {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Cần xác nhận: \(cmd.resolvedAction ?? cmd.action)", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.orange)

                    if let details = cmd.confirmDetails ?? cmd.resultText, !details.isEmpty {
                        Text(details)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 10) {
                        Button("Thực hiện") {
                            Task {
                                if let updated = await vault.ackRemoteCommand(commandId: cmd.commandId, approved: true) {
                                    replaceCommand(updated)
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.green)
                        .font(.caption.weight(.semibold))

                        Button("Hủy", role: .destructive) {
                            Task {
                                if let updated = await vault.ackRemoteCommand(commandId: cmd.commandId, approved: false) {
                                    replaceCommand(updated)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .font(.caption.weight(.semibold))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.45), lineWidth: 1))
            } else if cmd.status == "queued" || cmd.status == "confirmed" {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(cmd.status == "confirmed" ? "Đã duyệt — đang chờ PC thực hiện..." : "Đang gửi tới PC...")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Label(
                            cmd.status == "cancelled" ? "Đã hủy thao tác" : "Hoàn tất trên PC",
                            systemImage: cmd.status == "cancelled" ? "minus.circle" : "checkmark.circle.fill"
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(cmd.status == "cancelled" ? Color.secondary : Color.green)

                        if cmd.downgradedReason == "read_before_edit" {
                            Text("Đọc trước khi sửa")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.1), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }

                    Text(cmd.resultText ?? "Đã xử lý.")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(cmd.status == "cancelled" ? 0.08 : 0.3), lineWidth: 1))
            }
        }
    }

    private var commandInputBar: some View {
        HStack(spacing: 8) {
            TextField(
                "",
                text: $commandInput,
                prompt: Text("Ra lệnh tiếng Việt cho PC...").foregroundStyle(Color.secondary)
            )
            .textFieldStyle(.roundedBorder)
            .foregroundStyle(.white)
            .submitLabel(.send)
            .onSubmit { sendCommand() }

            Button {
                sendCommand()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending ? Color.secondary : PineTheme.lavenderButton)
            }
            .disabled(commandInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSending)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(PineTheme.surface)
    }

    private func resetZoom() {
        zoomScale = 1.0
        lastZoomScale = 1.0
        panOffset = .zero
        lastPanOffset = .zero
    }

    private func prepareAndStartSession(forceRefresh: Bool) {
        connectTask?.cancel()
        connectionPath = "unknown"
        connectionStatusText = forceRefresh ? "Đang cấp lại kết nối..." : "Đang chuẩn bị kết nối..."
        connectTask = Task {
            let bundle = await vault.fetchRemoteIceServers(forceRefresh: forceRefresh)
            guard !Task.isCancelled else { return }
            iceServersJSON = bundle.iceServersJSONString()
            lastStartWasRefresh = forceRefresh
            isIceReady = true
            refreshToken += 1
        }
    }

    private func reconnectScreen() {
        let oldSid = sessionId
        let newSid = "mob_\(UUID().uuidString.prefix(8))"
        connectTask?.cancel()
        resetZoom()
        connectionPath = "unknown"
        connectionStatusText = "Đang cấp lại kết nối..."
        isIceReady = false
        connectTask = Task {
            _ = await vault.postRemoteWebRTCSignal(sessionId: oldSid, kind: "hangup", payload: ["reason": "reconnect"])
            let bundle = await vault.fetchRemoteIceServers(forceRefresh: true)
            guard !Task.isCancelled else { return }
            iceServersJSON = bundle.iceServersJSONString()
            sessionId = newSid
            lastStartWasRefresh = true
            isIceReady = true
            refreshToken += 1
        }
    }

    private func sendCommand() {
        let text = commandInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        commandInput = ""
        sendErrorText = nil
        isSending = true
        Task {
            defer { isSending = false }
            if let created = await vault.sendRemoteCommandText(text, chatBrainMode: "auto") {
                replaceCommand(created)
            } else {
                commandInput = text
                sendErrorText = "Không gửi được lệnh tới máy chủ. Kiểm tra mạng hoặc đăng nhập lại đúng email trên cả PC và iPhone."
            }
        }
    }

    private func replaceCommand(_ item: RemoteCommandRecord) {
        if let idx = commands.firstIndex(where: { $0.commandId == item.commandId }) {
            commands[idx] = item
        } else {
            commands.append(item)
        }
    }

    private func startPollingLoops() {
        pollTask?.cancel()
        pollTask = Task {
            let initial = await vault.fetchAllRemoteCommands()
            if !Task.isCancelled {
                commands = initial
            }
            var tick = 0
            while !Task.isCancelled {
                // Poll without strict session_id filter so iPhone catches pc_ready ("ready_*") signals too
                let sigs = await vault.pollRemoteWebRTCSignals(sessionId: "")
                if !sigs.isEmpty, let evalJS = evalJSHandler {
                    for sig in sigs {
                        if let data = try? JSONSerialization.data(withJSONObject: sig),
                           let raw = String(data: data, encoding: .utf8) {
                            evalJS("if(window.pineRemoteHandleSignal) window.pineRemoteHandleSignal(\(raw));")
                        }
                    }
                }
                if tick > 0 && tick % 5 == 0 && isIceReady && connectionPath == "unknown" &&
                    (connectionStatusText.contains("Đang chờ") || connectionStatusText.contains("Sẵn sàng") || connectionStatusText.contains("Mất kết nối")) {
                    _ = await vault.postRemoteWebRTCSignal(
                        sessionId: sessionId,
                        kind: "request_offer",
                        payload: ["refresh_ice": false]
                    )
                }
                if tick % 2 == 0 {
                    let latest = await vault.fetchAllRemoteCommands()
                    if !Task.isCancelled && !latest.isEmpty {
                        commands = latest
                    }
                }
                tick += 1
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        }
    }
}
