import SwiftUI
import WebKit

/// Tab 1 — Hardened one-handed browser (`PineBrowser`) with Identity Compartments,
/// 1-tap Burn Session, per-tab JS toggle, Anti-Fingerprinting, per-Compartment Proxy,
/// HTTPS-Only warning, safe metadata-scrubbed downloads, and untrusted AI handoff.
struct BrowserView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var store: BrowserStore

    @State private var showCompartmentSheet = false
    @State private var showTabsSheet = false
    @State private var showProxySheet = false
    @State private var showBurnConfirm = false

    private var activeTab: BrowserTabModel? { store.activeTab }
    private var activeComp: BrowserCompartment? { store.activeCompartment }

    var body: some View {
        VStack(spacing: 0) {
            topStatusStrip

            if let comp = activeComp, comp.proxy.isEnabled, !appState.dohOrDotConfirmed {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PinePocketTheme.statusWarn)
                        .font(.caption)
                    Text("Proxy đang bật (\(comp.proxy.kind.rawValue.uppercased())). Hãy bật DoH/VPN hệ thống để tránh rò DNS.")
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.primaryText)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(PinePocketTheme.statusWarn.opacity(0.14))
            }

            if let banner = store.statusBanner {
                HStack {
                    Text(banner)
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.primaryText)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        store.statusBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(PinePocketTheme.surfaceElevated)
            }

            ZStack {
                PinePocketTheme.canvas.ignoresSafeArea()

                if let tab = activeTab {
                    if let blockedHost = tab.airGappedBlockedHost {
                        airGappedBlockedCard(host: blockedHost)
                    } else if let plainURL = tab.plainHTTPConfirmationURL {
                        plainHTTPConfirmCard(httpURL: plainURL)
                    } else if tab.urlString == "about:blank" {
                        startPageCard
                    } else {
                        HardenedWebViewContainer(store: store, tab: tab)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomAddressDock
        }
        .background(PinePocketTheme.canvas)
        .onAppear {
            store.bind(appState: appState)
        }
        .onChange(of: appState.threatProfile) { _, newProfile in
            store.compileRules(for: newProfile)
        }
        .sheet(isPresented: $showCompartmentSheet) {
            CompartmentPickerSheet(store: store)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showTabsSheet) {
            TabsSheet(store: store)
                .presentationDetents([.medium])
        }
        .sheet(isPresented: $showProxySheet) {
            if let comp = activeComp {
                ProxyConfigSheet(store: store, compartment: comp)
                    .presentationDetents([.medium])
            }
        }
        .confirmationDialog(
            "Đốt phiên '\(activeComp?.name ?? "")'?",
            isPresented: $showBurnConfirm,
            titleVisibility: .visible
        ) {
            Button("Đốt sạch ngay", role: .destructive) {
                store.burnActiveCompartment()
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Xóa tức thì toàn bộ tab, cookie, cache, localStorage, IndexedDB và tệp tải về của Compartment này.")
        }
    }

    private var topStatusStrip: some View {
        HStack(spacing: 8) {
            Button {
                showCompartmentSheet = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(activeComp?.badgeColor ?? PinePocketTheme.accent)
                        .frame(width: 8, height: 8)
                    Text(activeComp?.name ?? "Hàng ngày")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.primaryText)
                    if activeComp?.isEphemeral == true {
                        Text("TẠM")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(PinePocketTheme.statusWarn)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(PinePocketTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(PinePocketTheme.hairline, lineWidth: 0.6))
            }

            StatusBadge(
                text: "Chặn \(activeTab?.blockedTrackerCount ?? 0) · \(store.compiledRuleCount) luật",
                color: PinePocketTheme.statusOK
            )
            .monospacedDigit()

            Spacer()

            Button {
                showProxySheet = true
            } label: {
                Image(systemName: activeComp?.proxy.isEnabled == true ? "network.badge.shield.half.filled" : "network")
                    .font(.subheadline)
                    .foregroundStyle(activeComp?.proxy.isEnabled == true ? PinePocketTheme.accent : PinePocketTheme.secondaryText)
            }
            .accessibilityLabel("Cấu hình Proxy Compartment")

            Button {
                store.sendActivePageToAI()
            } label: {
                Image(systemName: "arrow.right.doc.on.clipboard")
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.primaryText)
            }
            .accessibilityLabel("Đưa trang vào AI an toàn")

            Button {
                showBurnConfirm = true
            } label: {
                Image(systemName: "flame.fill")
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.statusDanger)
            }
            .accessibilityLabel("Đốt phiên 1 chạm")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PinePocketTheme.canvas)
    }

    private var startPageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("PineBrowser")
                .font(.title3.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)

            Text("Hồ sơ bảo vệ: \(appState.threatProfile.labelVI). Mọi URL được lọc tham số truy vết và nâng HTTPS-Only bởi lõi Rust trước khi tải.")
                .font(.footnote)
                .foregroundStyle(PinePocketTheme.secondaryText)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("JS mặc định")
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.tertiaryText)
                    Text(activeTab?.jsEnabled == true ? "BẬT" : "TẮT")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(activeTab?.jsEnabled == true ? PinePocketTheme.statusWarn : PinePocketTheme.statusOK)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .technicalCard()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Anti-Fingerprint")
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.tertiaryText)
                    Text(activeTab?.antiFingerprintEnabled == true ? "BẬT" : "TẮT")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(activeTab?.antiFingerprintEnabled == true ? PinePocketTheme.statusOK : PinePocketTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .technicalCard()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Rule list SHA-256: \(store.compiledRuleSHA.prefix(16))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(PinePocketTheme.tertiaryText)
                Text("Lưu trữ cô lập Compartment: isExcludedFromBackup = true")
                    .font(.caption2)
                    .foregroundStyle(PinePocketTheme.tertiaryText)
            }

            Button {
                store.sendActivePageToAI()
            } label: {
                Label("Đưa trang vào AI (An toàn)", systemImage: "shield.lefthalf.filled")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(PinePocketTheme.hairline, lineWidth: 0.6))
            }
            .foregroundStyle(PinePocketTheme.primaryText)

            Spacer()
        }
        .padding(16)
    }

    private func airGappedBlockedCard(host: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "airplane")
                .font(.largeTitle)
                .foregroundStyle(PinePocketTheme.statusWarn)
            Text("Đã chặn bởi chế độ Air-Gapped")
                .font(.headline)
                .foregroundStyle(PinePocketTheme.primaryText)
            Text("Không cho phép tải '\(host)'. Chỉ tệp/HTML cục bộ hoặc miền trong allowlist mới được mở.")
                .font(.footnote)
                .foregroundStyle(PinePocketTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .technicalCard()
        .padding(16)
    }

    private func plainHTTPConfirmCard(httpURL: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.slash")
                .font(.largeTitle)
                .foregroundStyle(PinePocketTheme.statusWarn)
            Text("Kết nối HTTP không mã hóa")
                .font(.headline)
                .foregroundStyle(PinePocketTheme.primaryText)
            Text("Máy chủ không hỗ trợ HTTPS cho:\n\(httpURL)")
                .font(.caption.monospaced())
                .foregroundStyle(PinePocketTheme.secondaryText)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Quay lại an toàn") {
                    store.addressInput = ""
                    store.navigateActiveTab(to: "about:blank")
                }
                .buttonStyle(.borderedProminent)
                Button("Vẫn mở HTTP") {
                    store.navigateActiveTab(to: httpURL, allowHTTPOverride: true, httpsFailed: true)
                }
                .buttonStyle(.bordered)
                .tint(PinePocketTheme.statusWarn)
            }
        }
        .padding(20)
        .technicalCard()
        .padding(16)
    }

    private var bottomAddressDock: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    store.toggleJSForActiveTab()
                } label: {
                    Text(activeTab?.jsEnabled == true ? "JS" : "NO-JS")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(activeTab?.jsEnabled == true ? PinePocketTheme.statusWarn : PinePocketTheme.statusOK)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 6)
                        .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7))
                }
                .accessibilityLabel("Bật tắt JavaScript cho tab")

                TextField("Nhập URL (tự lọc tracker & HTTPS-Only)...", text: $store.addressInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(PinePocketTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(PinePocketTheme.hairline, lineWidth: 0.6))
                    .onSubmit {
                        store.navigateActiveTab(to: store.addressInput)
                    }

                Button {
                    store.toggleAntiFPForActiveTab()
                } label: {
                    Image(systemName: activeTab?.antiFingerprintEnabled == true ? "hand.raised.shield.fill" : "hand.raised.slash")
                        .font(.subheadline)
                        .foregroundStyle(activeTab?.antiFingerprintEnabled == true ? PinePocketTheme.statusOK : PinePocketTheme.tertiaryText)
                }
                .accessibilityLabel("Bật tắt Anti-Fingerprinting")

                Button {
                    showTabsSheet = true
                } label: {
                    Text("\(store.tabsInActiveCompartment.count)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(PinePocketTheme.primaryText)
                        .frame(width: 24, height: 24)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PinePocketTheme.secondaryText, lineWidth: 1.2))
                }
                .accessibilityLabel("Danh sách tab")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PinePocketTheme.surface.opacity(0.96))
        .overlay(alignment: .top) {
            Divider().background(PinePocketTheme.hairline)
        }
    }
}

private struct HardenedWebViewContainer: UIViewRepresentable {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTabModel

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, tabID: tab.id)
    }

    func makeUIView(context: Context) -> WKWebView {
        let wv = store.webView(for: tab, delegate: context.coordinator)
        if wv.url == nil, let url = URL(string: tab.urlString), tab.urlString != "about:blank" {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.tabID = tab.id
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        let store: BrowserStore
        var tabID: UUID

        init(store: BrowserStore, tabID: UUID) {
            self.store = store
            self.tabID = tabID
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let raw = url.absoluteString
            if raw == "about:blank" || raw.hasPrefix("file://") {
                decisionHandler(.allow)
                return
            }
            if navigationAction.targetFrame?.isMainFrame == true {
                if let clean = try? PinePocketCoreBridge.shared.sanitizeURL(raw),
                   clean.sanitizedUrl != raw,
                   let nextURL = URL(string: clean.sanitizedUrl) {
                    Task { @MainActor in
                        self.store.incrementBlockedTracker(tabID: self.tabID, by: clean.removedParams.count)
                        webView.load(URLRequest(url: nextURL))
                    }
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                self.store.updateTabMetadata(
                    tabID: self.tabID,
                    title: webView.title,
                    urlString: webView.url?.absoluteString
                )
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if let failingURL = webView.url?.absoluteString,
               failingURL.hasPrefix("https://"),
               nsErr.code == NSURLErrorSecureConnectionFailed || nsErr.code == NSURLErrorCannotConnectToHost {
                let httpCandidate = "http://" + failingURL.dropFirst("https://".count)
                Task { @MainActor in
                    self.store.navigateActiveTab(to: httpCandidate, allowHTTPOverride: false, httpsFailed: true)
                }
            }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping (URL?) -> Void
        ) {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("pp_dl_\(UUID().uuidString)_\((suggestedFilename as NSString).lastPathComponent)")
            completionHandler(tmp)
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let url = download.originalRequest?.url else { return }
            let guessedName = url.lastPathComponent.isEmpty ? "download.bin" : url.lastPathComponent
            let fm = FileManager.default
            if let latest = try? fm.contentsOfDirectory(
                at: fm.temporaryDirectory,
                includingPropertiesForKeys: [.creationDateKey]
            )
                .filter({ $0.lastPathComponent.hasPrefix("pp_dl_") })
                .sorted(by: { $0.lastPathComponent > $1.lastPathComponent })
                .first {
                Task { @MainActor in
                    self.store.handleDownloadedFile(at: latest, suggestedFilename: guessedName)
                }
            }
        }
    }
}

private struct CompartmentPickerSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var colorHex = "blue"
    @State private var isEphemeral = false

    var body: some View {
        NavigationStack {
            List {
                Section("Hồ sơ phân vùng danh tính") {
                    ForEach(store.compartments) { comp in
                        Button {
                            store.selectCompartment(comp.id)
                            dismiss()
                        } label: {
                            HStack {
                                Circle().fill(comp.badgeColor).frame(width: 10, height: 10)
                                VStack(alignment: .leading) {
                                    Text(comp.name).foregroundStyle(PinePocketTheme.primaryText)
                                    Text(comp.isEphemeral ? "nonPersistent() — không lưu đĩa" : "WKWebsiteDataStore cô lập riêng")
                                        .font(.caption2)
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                }
                                Spacer()
                                if comp.id == store.activeCompartmentID {
                                    Image(systemName: "checkmark").foregroundStyle(PinePocketTheme.accent)
                                }
                            }
                        }
                    }
                }
                Section("Tạo Compartment mới") {
                    TextField("Tên hồ sơ (vd: Đọc tin, Công việc)", text: $newName)
                    Picker("Màu phân biệt", selection: $colorHex) {
                        Text("Xanh dương").tag("blue")
                        Text("Xanh lá").tag("green")
                        Text("Vàng hổ phách").tag("amber")
                        Text("Đỏ").tag("red")
                    }
                    Toggle("Tạm thời / Đốt ngay (nonPersistent)", isOn: $isEphemeral)
                    Button("Tạo hồ sơ tách biệt") {
                        store.createCompartment(name: newName, colorHex: colorHex, isEphemeral: isEphemeral)
                        newName = ""
                        dismiss()
                    }
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Compartments")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct TabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.tabsInActiveCompartment) { tab in
                    HStack {
                        Button {
                            store.activeTabID = tab.id
                            store.addressInput = tab.urlString
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tab.title)
                                    .font(.subheadline)
                                    .foregroundStyle(PinePocketTheme.primaryText)
                                    .lineLimit(1)
                                Text(tab.isSuspended ? "Đã ngủ (tiết kiệm RAM)" : tab.urlString)
                                    .font(.caption2)
                                    .foregroundStyle(PinePocketTheme.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button {
                            store.closeTab(tab.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(PinePocketTheme.tertiaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Tab (\(store.activeCompartment?.name ?? ""))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        _ = store.createNewTab()
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
    }
}

private struct ProxyConfigSheet: View {
    @ObservedObject var store: BrowserStore
    let compartment: BrowserCompartment
    @Environment(\.dismiss) private var dismiss

    @State private var kind: ProxyKind = .none
    @State private var host: String = "127.0.0.1"
    @State private var portText: String = "9050"

    var body: some View {
        NavigationStack {
            Form {
                Section("Proxy riêng cho '\(compartment.name)' (iOS 17+)") {
                    Picker("Giao thức", selection: $kind) {
                        ForEach(ProxyKind.allCases) { k in
                            Text(k.label).tag(k)
                        }
                    }
                    if kind != .none {
                        TextField("Host (vd: 127.0.0.1 hoặc 10.0.0.1)", text: $host)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Cổng", text: $portText)
                            .keyboardType(.numberPad)
                    }
                }
                Section {
                    Text("Sử dụng WKWebsiteDataStore.proxyConfigurations. Nếu chưa bật VPN WireGuard hoặc DoH hệ thống, cảnh báo rò DNS sẽ hiển thị tự động.")
                        .font(.caption)
                        .foregroundStyle(PinePocketTheme.secondaryText)
                }
            }
            .navigationTitle("Proxy Compartment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Lưu") {
                        let cfg = CompartmentProxyConfig(
                            kind: kind,
                            host: host.trimmingCharacters(in: .whitespaces),
                            port: Int(portText) ?? 9050
                        )
                        store.updateProxy(for: compartment.id, config: cfg)
                        dismiss()
                    }
                }
            }
            .onAppear {
                kind = compartment.proxy.kind
                host = compartment.proxy.host
                portText = String(compartment.proxy.port)
            }
        }
    }
}
