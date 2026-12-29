import SwiftUI
import UIKit
import WebKit

/// Fullscreen landscape `PineDesk` remote PC control tab connecting directly over Tailscale/LAN.
/// Includes quick hotkey bar (`Ctrl`, `Alt`, `Esc`, `Win`, `Chuột phải`, keyboard), exit button,
/// and a `Mở bằng RustDesk` deep-link fallback for absolute 60 FPS sessions.
struct PineDeskRemoteView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var pineDeskClient: PineDeskClient
    @ObservedObject var orientationManager: OrientationManager

    @StateObject private var stream = PineDeskStreamController()
    @State private var showKeyboardSheet = false
    @State private var showToolbar = true
    @State private var textBuffer = ""
    @State private var quickHost = ""
    @State private var quickPort = "8765"
    @State private var quickRustDeskID = ""
    @State private var quickToken = ""
    @State private var lastDragLocation: CGPoint?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if pineDeskClient.isConfigured {
                remoteCanvas
            } else {
                quickConnectPanel
            }

            // Top & bottom floating control bars strictly inside landscape safe area (no notch overlap/clipping).
            VStack {
                if showToolbar {
                    HStack(spacing: 8) {
                        Button {
                            stream.disconnect()
                            orientationManager.unlockPortrait()
                            appState.selectedTab = appState.previousNonPCTab
                        } label: {
                            Label("Thoát", systemImage: "chevron.left")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.72), in: Capsule())
                        }
                        .foregroundStyle(.white)

                        if pineDeskClient.isConfigured {
                            Picker("", selection: $stream.streamMode) {
                                ForEach(PineDeskStreamMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 132)
                            .fixedSize()
                            .onChange(of: stream.streamMode) { _, _ in
                                stream.connect(client: pineDeskClient)
                            }
                        }

                        Spacer(minLength: 8)

                        Button {
                            openInRustDesk()
                        } label: {
                            Label("RustDesk", systemImage: "arrow.up.forward.app")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PinePocketTheme.accent.opacity(0.92), in: Capsule())
                        }
                        .foregroundStyle(.white)

                        Button {
                            withAnimation { showToolbar = false }
                        } label: {
                            Image(systemName: "eye.slash")
                                .font(.caption)
                                .padding(7)
                                .background(Color.black.opacity(0.72), in: Circle())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                } else {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation { showToolbar = true }
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption)
                                .padding(8)
                                .background(Color.black.opacity(0.5), in: Circle())
                                .foregroundStyle(.white)
                        }
                        .padding(10)
                    }
                }

                Spacer()

                // Bottom quick hotkey bar.
                if pineDeskClient.isConfigured && showToolbar {
                    HStack(spacing: 8) {
                        quickKeyButton("Ctrl", key: "Control")
                        quickKeyButton("Alt", key: "Alt")
                        quickKeyButton("Esc", key: "Escape")
                        quickKeyButton("Win", key: "Meta")
                        Button {
                            stream.sendMouseEvent(type: "right_click", x: 0.5, y: 0.5, button: "right")
                        } label: {
                            Text("Chuột phải")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .foregroundStyle(.white)

                        Button {
                            showKeyboardSheet = true
                        } label: {
                            Label("Bàn phím", systemImage: "keyboard")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(PinePocketTheme.geminiAccent.opacity(0.26), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(.bottom, 8)
                }
            }
            .safeAreaPadding(.horizontal)
            .safeAreaPadding(.vertical, 4)
            .zIndex(10)
        }
        .statusBarHidden(true)
        .onAppear {
            orientationManager.lockLandscape()
            quickHost = pineDeskClient.host
            quickPort = String(pineDeskClient.port)
            quickRustDeskID = pineDeskClient.rustDeskID
            if pineDeskClient.isConfigured {
                stream.connect(client: pineDeskClient)
            }
        }
        .onDisappear {
            stream.disconnect()
            orientationManager.unlockPortrait()
        }
        .sheet(isPresented: $showKeyboardSheet) {
            NavigationStack {
                VStack(spacing: 14) {
                    TextField("Gõ chữ hoặc lệnh để gửi sang PC...", text: $textBuffer)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit {
                            sendBufferedText()
                        }
                    Button("Gửi sang máy tính") {
                        sendBufferedText()
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .padding()
                .navigationTitle("Nhập phím từ xa")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Đóng") { showKeyboardSheet = false }
                    }
                }
            }
            .presentationDetents([.height(220)])
            .preferredColorScheme(.dark)
        }
    }

    private var remoteCanvas: some View {
        GeometryReader { geo in
            ZStack {
                if stream.streamMode == .webRTC, let url = stream.webRTCURL {
                    RemoteWebRTCPlayer(
                        url: url,
                        token: pineDeskClient.currentToken(),
                        onLoaded: { stream.markWebRTCConnected() },
                        onFailed: { detail in stream.markWebRTCFailed(detail) }
                    )
                    .ignoresSafeArea()
                } else if let frame = stream.latestFrame {
                    Image(uiImage: frame)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    VStack(spacing: 12) {
                        if stream.isConnecting {
                            ProgressView()
                                .controlSize(.large)
                                .tint(.white)
                        } else {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(PinePocketTheme.statusWarn)
                        }

                        if !stream.targetEndpoint.isEmpty {
                            Text(stream.targetEndpoint)
                                .font(.caption.monospaced())
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                        }

                        Text(stream.errorSummary ?? stream.statusText)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                            .padding(.horizontal, 28)

                        Button("Kết nối lại") {
                            stream.connect(client: pineDeskClient)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PinePocketTheme.geminiAccent)
                        .padding(.top, 2)
                    }
                    .padding(.top, 44)
                    .padding(.bottom, 44)
                    .frame(maxWidth: 520)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let nx = value.location.x / max(1, geo.size.width)
                        let ny = value.location.y / max(1, geo.size.height)
                        stream.sendMouseEvent(type: "click", x: nx, y: ny)
                    }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45)
                    .onEnded { _ in
                        stream.sendMouseEvent(type: "right_click", x: 0.5, y: 0.5, button: "right")
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        let nx = value.location.x / max(1, geo.size.width)
                        let ny = value.location.y / max(1, geo.size.height)
                        stream.sendMouseEvent(type: "mouse_move", x: nx, y: ny)
                        lastDragLocation = value.location
                    }
                    .onEnded { _ in
                        lastDragLocation = nil
                    }
            )
        }
        .ignoresSafeArea()
    }

    private var quickConnectPanel: some View {
        VStack(spacing: 12) {
            Text("Kết nối PineDesk PC")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Nhập địa chỉ Tailscale (100.x.y.z) hoặc IP mạng nội bộ để điều khiển ngang toàn màn hình.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("IP / Tailscale")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    TextField("100.x.y.z hoặc IP LAN", text: $quickHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Cổng")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    TextField("8765", text: $quickPort)
                        .keyboardType(.numberPad)
                        .frame(width: 84)
                        .padding(10)
                        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ID RustDesk (tùy chọn)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    TextField("VD: 123 456 789", text: $quickRustDeskID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Mã kết nối")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    SecureField("PD-XXXX-XXXX-XXXX", text: $quickToken)
                        .padding(10)
                        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
            }

            Button("Kết nối ngay") {
                pineDeskClient.saveConfiguration(
                    host: quickHost,
                    port: Int(quickPort) ?? 8765,
                    rustDeskID: quickRustDeskID,
                    tokenInput: quickToken
                )
                quickToken = ""
                stream.connect(client: pineDeskClient)
            }
            .buttonStyle(.borderedProminent)
            .tint(PinePocketTheme.geminiAccent)
            .disabled(quickHost.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(24)
        .frame(maxWidth: 540)
    }

    private func quickKeyButton(_ title: String, key: String) -> some View {
        Button {
            stream.sendKey(key, down: true)
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
        }
        .foregroundStyle(.white)
    }

    private func sendBufferedText() {
        let trimmed = textBuffer
        textBuffer = ""
        showKeyboardSheet = false
        stream.sendText(trimmed)
    }

    private func openInRustDesk() {
        let cleanID = pineDeskClient.rustDeskID.replacingOccurrences(of: " ", with: "")
        let urlString = cleanID.isEmpty ? "rustdesk://" : "rustdesk://connection/new/\(cleanID)"
        guard let url = URL(string: urlString) else { return }
        UIApplication.shared.open(url)
    }
}

private struct RemoteWebRTCPlayer: UIViewRepresentable {
    let url: URL
    let token: String?
    let onLoaded: () -> Void
    let onFailed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoaded: onLoaded, onFailed: onFailed)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.backgroundColor = .black
        wv.isOpaque = false
        wv.scrollView.isScrollEnabled = false
        var req = URLRequest(url: url)
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        wv.load(req)
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onLoaded: () -> Void
        let onFailed: (String) -> Void

        init(onLoaded: @escaping () -> Void, onFailed: @escaping (String) -> Void) {
            self.onLoaded = onLoaded
            self.onFailed = onFailed
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in onLoaded() }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in onFailed(error.localizedDescription) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in onFailed(error.localizedDescription) }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 400 {
                let code = http.statusCode
                Task { @MainActor in onFailed("HTTP \(code)") }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
