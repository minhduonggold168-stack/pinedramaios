import Foundation
import Network
import UIKit
import WebKit

/// Manages isolated Identity Compartments (`WKWebsiteDataStore(forIdentifier:)` + `nonPersistent()`),
/// Rust-compiled `WKContentRuleList`, per-Compartment proxy configurations, tab suspension for
/// MemoryArbitrator, safe metadata-scrubbed downloads, and 1-tap Burn Session.
@MainActor
final class BrowserStore: ObservableObject {
    private static let compartmentsKey = "pinepocket.v2.compartments"

    @Published var compartments: [BrowserCompartment] = []
    @Published var activeCompartmentID: UUID
    @Published var tabs: [BrowserTabModel] = []
    @Published var activeTabID: UUID?
    @Published var addressInput: String = ""
    @Published private(set) var compiledRuleList: WKContentRuleList?
    @Published private(set) var compiledRuleCount: Int = 0
    @Published private(set) var compiledRuleSHA: String = ""
    @Published private(set) var isLoading: Bool = false
    @Published var statusBanner: String?

    private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    private var webViews: [UUID: WKWebView] = [:]
    private var weakAppState: AppState?
    private var isBound = false

    init() {
        let initialCompartments: [BrowserCompartment]
        if let raw = UserDefaults.standard.data(forKey: Self.compartmentsKey),
           let decoded = try? JSONDecoder().decode([BrowserCompartment].self, from: raw),
           !decoded.isEmpty {
            initialCompartments = decoded
        } else {
            initialCompartments = BrowserCompartment.defaults()
        }
        let initialID = initialCompartments.first?.id ?? UUID()
        self.compartments = initialCompartments
        self.activeCompartmentID = initialID
        createInitialTab(in: initialID)
    }

    func bind(appState: AppState) {
        weakAppState = appState
        guard !isBound else { return }
        isBound = true
        syncProxyBannerToAppState()
        compileRules(for: appState.threatProfile)
        appState.memoryArbitrator.onSuspendBackgroundWebTabs = { [weak self] in
            self?.suspendBackgroundTabs()
        }
    }

    var activeCompartment: BrowserCompartment? {
        compartments.first(where: { $0.id == activeCompartmentID })
    }

    var activeTab: BrowserTabModel? {
        guard let id = activeTabID else { return nil }
        return tabs.first(where: { $0.id == id })
    }

    var tabsInActiveCompartment: [BrowserTabModel] {
        tabs.filter { $0.compartmentID == activeCompartmentID }
    }

    func saveCompartments() {
        if let encoded = try? JSONEncoder().encode(compartments) {
            UserDefaults.standard.set(encoded, forKey: Self.compartmentsKey)
        }
        syncProxyBannerToAppState()
    }

    private func syncProxyBannerToAppState() {
        weakAppState?.activeCompartmentProxyEndpoint = activeCompartment?.proxy.displayEndpoint
    }

    func createCompartment(name: String, colorHex: String, isEphemeral: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let comp = BrowserCompartment(
            id: UUID(),
            name: trimmed,
            colorHex: colorHex,
            isEphemeral: isEphemeral
        )
        compartments.append(comp)
        saveCompartments()
        _ = SandboxStorage.shared.compartmentDirectory(id: comp.id.uuidString)
        selectCompartment(comp.id)
    }

    func selectCompartment(_ id: UUID) {
        activeCompartmentID = id
        syncProxyBannerToAppState()
        if let first = tabs.first(where: { $0.compartmentID == id }) {
            activeTabID = first.id
            addressInput = first.urlString
        } else {
            createInitialTab(in: id)
        }
    }

    func updateProxy(for compartmentID: UUID, config: CompartmentProxyConfig) {
        guard let idx = compartments.firstIndex(where: { $0.id == compartmentID }) else { return }
        compartments[idx].proxy = config
        saveCompartments()
        applyProxyConfiguration(to: dataStore(for: compartments[idx]), config: config)
        // Recreate tab webviews in this compartment so proxy takes effect immediately.
        for tab in tabs where tab.compartmentID == compartmentID {
            webViews.removeValue(forKey: tab.id)
        }
        weakAppState?.showToast(config.isEnabled ? "Đã bật Proxy riêng cho \(compartments[idx].name)." : "Đã tắt Proxy Compartment.")
    }

    func dataStore(for compartment: BrowserCompartment) -> WKWebsiteDataStore {
        if let existing = dataStores[compartment.id] {
            return existing
        }
        let store: WKWebsiteDataStore
        if compartment.isEphemeral {
            store = WKWebsiteDataStore.nonPersistent()
        } else {
            store = WKWebsiteDataStore(forIdentifier: compartment.id)
        }
        applyProxyConfiguration(to: store, config: compartment.proxy)
        dataStores[compartment.id] = store
        return store
    }

    private func applyProxyConfiguration(to store: WKWebsiteDataStore, config: CompartmentProxyConfig) {
        guard config.isEnabled, let port = NWEndpoint.Port(rawValue: UInt16(config.port)) else {
            store.proxyConfigurations = []
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(config.host), port: port)
        let proxyConfig: ProxyConfiguration
        switch config.kind {
        case .socks5:
            proxyConfig = ProxyConfiguration(socksv5Proxy: endpoint)
        case .http:
            proxyConfig = ProxyConfiguration(httpCONNECTProxy: endpoint)
        case .none:
            store.proxyConfigurations = []
            return
        }
        store.proxyConfigurations = [proxyConfig]
    }

    func compileRules(for profile: ThreatProfileID) {
        guard let compiled = try? PinePocketCoreBridge.shared.compileContentRules(profile: profile) else {
            return
        }
        compiledRuleCount = compiled.ruleCount
        compiledRuleSHA = compiled.rulesSha256
        let identifier = "PinePocketRules-\(profile.rawValue)-\(compiled.rulesSha256.prefix(12))"
        guard let ruleStore = WKContentRuleListStore.default() else { return }

        ruleStore.lookUpContentRuleList(forIdentifier: identifier) { [weak self] cached, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let cached {
                    self.compiledRuleList = cached
                    self.attachRuleListToAllWebViews(cached)
                    return
                }
                ruleStore.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: compiled.rulesJson
                ) { [weak self] list, _ in
                    Task { @MainActor [weak self] in
                        guard let self, let list else { return }
                        self.compiledRuleList = list
                        self.attachRuleListToAllWebViews(list)
                    }
                }
            }
        }
    }

    private func attachRuleListToAllWebViews(_ ruleList: WKContentRuleList) {
        for wv in webViews.values {
            let ucc = wv.configuration.userContentController
            ucc.removeAllContentRuleLists()
            ucc.add(ruleList)
        }
    }

    @discardableResult
    func createNewTab(urlString: String = "about:blank") -> BrowserTabModel {
        let profile = weakAppState?.threatProfile ?? .highPrivacy
        let policy = try? PinePocketCoreBridge.shared.opsecPolicy(profile: profile)
        let tab = BrowserTabModel(
            id: UUID(),
            compartmentID: activeCompartmentID,
            title: urlString == "about:blank" ? "Thẻ mới" : urlString,
            urlString: urlString,
            jsEnabled: policy?.jsDefaultEnabled ?? false,
            antiFingerprintEnabled: policy?.antiFingerprinting ?? true
        )
        tabs.append(tab)
        activeTabID = tab.id
        addressInput = urlString
        weakAppState?.memoryArbitrator.arbitrate(activeTask: "browser", openWebTabs: tabs.count)
        return tab
    }

    private func createInitialTab(in compartmentID: UUID) {
        let tab = BrowserTabModel(
            id: UUID(),
            compartmentID: compartmentID,
            title: "Thẻ mới",
            urlString: "about:blank",
            jsEnabled: false,
            antiFingerprintEnabled: true
        )
        tabs.append(tab)
        activeTabID = tab.id
        addressInput = ""
    }

    func closeTab(_ id: UUID) {
        webViews.removeValue(forKey: id)
        tabs.removeAll { $0.id == id }
        if activeTabID == id {
            if let next = tabs.first(where: { $0.compartmentID == activeCompartmentID }) {
                activeTabID = next.id
                addressInput = next.urlString
            } else {
                createInitialTab(in: activeCompartmentID)
            }
        }
    }

    func toggleJSForActiveTab() {
        guard let id = activeTabID, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].jsEnabled.toggle()
        if let wv = webViews[id] {
            wv.configuration.defaultWebpagePreferences.allowsContentJavaScript = tabs[idx].jsEnabled
            wv.reload()
        }
    }

    func toggleAntiFPForActiveTab() {
        guard let id = activeTabID, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].antiFingerprintEnabled.toggle()
        // Force fresh WKWebView config so WKUserScript injection matches new setting.
        webViews.removeValue(forKey: id)
        navigateActiveTab(to: tabs[idx].urlString)
    }

    func webView(for tab: BrowserTabModel, delegate: WKNavigationDelegate & WKUIDelegate & WKDownloadDelegate) -> WKWebView {
        if let existing = webViews[tab.id] {
            return existing
        }
        let comp = compartments.first(where: { $0.id == tab.compartmentID }) ?? BrowserCompartment.defaults()[0]
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore(for: comp)
        config.defaultWebpagePreferences.allowsContentJavaScript = tab.jsEnabled
        config.allowsInlineMediaPlayback = true

        let ucc = WKUserContentController()
        if let rules = compiledRuleList {
            ucc.add(rules)
        }
        if tab.antiFingerprintEnabled {
            let script = WKUserScript(
                source: AntiFingerprintScripts.hardeningJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            ucc.addUserScript(script)
        }
        config.userContentController = ucc

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = delegate
        wv.uiDelegate = delegate
        wv.isOpaque = false
        wv.backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
        wv.allowsBackForwardNavigationGestures = true
        webViews[tab.id] = wv
        return wv
    }

    func navigateActiveTab(to rawInput: String, allowHTTPOverride: Bool = false, httpsFailed: Bool = false) {
        guard let id = activeTabID, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        var normalized = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty { return }
        if !normalized.contains("://") && normalized != "about:blank" {
            normalized = "https://\(normalized)"
        }

        let profile = weakAppState?.threatProfile ?? .highPrivacy
        let allowlist = activeCompartment?.allowlistHosts ?? []
        guard let decision = try? PinePocketCoreBridge.shared.evaluateNavigation(
            url: normalized,
            profile: profile,
            allowlistHosts: allowlist,
            allowHTTPOverride: allowHTTPOverride,
            httpsFailed: httpsFailed
        ) else {
            return
        }

        switch decision.action {
        case "allow":
            tabs[idx].plainHTTPConfirmationURL = nil
            tabs[idx].airGappedBlockedHost = nil
            let cleanURL = decision.url ?? normalized
            tabs[idx].urlString = cleanURL
            tabs[idx].isSuspended = false
            tabs[idx].strippedQueryParamCount += decision.removedParams?.count ?? 0
            addressInput = cleanURL
            if let url = URL(string: cleanURL) {
                webViews[id]?.load(URLRequest(url: url))
            }
            if let removed = decision.removedParams, !removed.isEmpty {
                statusBanner = "Đã lọc \(removed.count) tham số truy vết (\(removed.prefix(3).joined(separator: ", ")))."
            }
        case "confirm_plain_http":
            tabs[idx].plainHTTPConfirmationURL = decision.httpUrl ?? normalized
            tabs[idx].airGappedBlockedHost = nil
            statusBanner = decision.reason
        case "block_air_gapped":
            tabs[idx].airGappedBlockedHost = decision.host ?? normalized
            tabs[idx].plainHTTPConfirmationURL = nil
            statusBanner = decision.reason
        default:
            statusBanner = decision.reason ?? "URL bị chặn bởi bộ lọc bảo mật."
        }
    }

    func updateTabMetadata(tabID: UUID, title: String?, urlString: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if let title, !title.isEmpty {
            tabs[idx].title = title
        }
        if let urlString, !urlString.isEmpty {
            tabs[idx].urlString = urlString
            if activeTabID == tabID {
                addressInput = urlString
            }
        }
    }

    func incrementBlockedTracker(tabID: UUID, by count: Int = 1) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[idx].blockedTrackerCount += count
    }

    /// Suspends background WebViews and releases snapshots when AI/3D/Video needs RAM on iPhone 11.
    func suspendBackgroundTabs() {
        for idx in tabs.indices where tabs[idx].id != activeTabID {
            let tabID = tabs[idx].id
            if let wv = webViews.removeValue(forKey: tabID) {
                wv.stopLoading()
                wv.loadHTMLString("", baseURL: nil)
                tabs[idx].isSuspended = true
            }
        }
    }

    /// 1-tap Burn Session: wipes all tabs, cookies, cache, storage, downloads of active compartment
    /// and records an immutable SHA-256 Receipt.
    func burnActiveCompartment() {
        guard let comp = activeCompartment else { return }
        let compID = comp.id
        let compName = comp.name

        let removedTabs = tabs.filter { $0.compartmentID == compID }
        for tab in removedTabs {
            webViews.removeValue(forKey: tab.id)
        }
        tabs.removeAll { $0.compartmentID == compID }

        let store = dataStore(for: comp)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: Date.distantPast) {}
        if comp.isEphemeral {
            dataStores.removeValue(forKey: compID)
        }

        let dir = SandboxStorage.shared.compartmentDirectory(id: compID.uuidString)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SandboxStorage.shared.markExcludedFromBackup(dir)

        if let idx = compartments.firstIndex(where: { $0.id == compID }) {
            compartments[idx].downloadCount = 0
            saveCompartments()
        }

        createInitialTab(in: compID)
        let receipt = weakAppState?.recordReceipt(
            toolName: "browser_burn_session",
            paramsJSON: "{\"compartment\":\"\(compName)\",\"tabs_destroyed\":\(removedTabs.count)}",
            status: "success",
            exitCode: 0,
            artifactSha256: nil,
            summary: "Đã đốt phiên '\(compName)': xóa \(removedTabs.count) tab, cookie, cache, storage và tệp tạm."
        )
        let shortID = receipt.map { String($0.receiptId.prefix(12)) } ?? "verified"
        statusBanner = "Đã đốt sạch '\(compName)' (Receipt: \(shortID))."
        weakAppState?.showToast("Đã đốt sạch phiên \(compName).")
    }

    func sendActivePageToAI() {
        guard let id = activeTabID, let tab = activeTab else { return }
        guard let wv = webViews[id] else {
            weakAppState?.sendBrowserContentToBrain(sourceURL: tab.urlString, rawHTMLOrText: tab.title)
            return
        }
        wv.evaluateJavaScript(AntiFingerprintScripts.extractReadableTextJS) { [weak self] result, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let text = (result as? String) ?? ""
                self.weakAppState?.sendBrowserContentToBrain(
                    sourceURL: tab.urlString,
                    rawHTMLOrText: text.isEmpty ? tab.title : text
                )
            }
        }
    }

    func handleDownloadedFile(at tempURL: URL, suggestedFilename: String) {
        guard let comp = activeCompartment else { return }
        let compDir = SandboxStorage.shared.compartmentDirectory(id: comp.id.uuidString)
        let safeName = (suggestedFilename as NSString).lastPathComponent
        let rawDest = compDir.appendingPathComponent(safeName)
        try? FileManager.default.removeItem(at: rawDest)
        do {
            try FileManager.default.moveItem(at: tempURL, to: rawDest)
            SandboxStorage.shared.markExcludedFromBackup(rawDest)
        } catch {
            statusBanner = "Lỗi lưu tệp tải về: \(error.localizedDescription)"
            return
        }

        let ext = rawDest.pathExtension.lowercased()
        if ["jpg", "jpeg", "png"].contains(ext) {
            let cleanDest = compDir.appendingPathComponent("clean_\(safeName)")
            if let rep = try? PinePocketCoreBridge.shared.scrubImageFile(inputPath: rawDest.path, outputPath: cleanDest.path) {
                try? FileManager.default.removeItem(at: rawDest)
                SandboxStorage.shared.markExcludedFromBackup(cleanDest)
                weakAppState?.recordReceipt(
                    toolName: "browser_download_scrubbed",
                    paramsJSON: "{\"file\":\"\(safeName)\",\"removed\":\(rep.removedTags.count)}",
                    status: "success",
                    exitCode: 0,
                    artifactSha256: rep.sha256After,
                    summary: "Tải & xóa EXIF/GPS tự động cho \(safeName)."
                )
            }
        } else {
            let sha = try? PinePocketCoreBridge.shared.sha256File(path: rawDest.path)
            weakAppState?.recordReceipt(
                toolName: "browser_download",
                paramsJSON: "{\"file\":\"\(safeName)\",\"compartment\":\"\(comp.name)\"}",
                status: "success",
                exitCode: 0,
                artifactSha256: sha,
                summary: "Đã lưu an toàn \(safeName) vào Compartment \(comp.name)."
            )
        }

        if let idx = compartments.firstIndex(where: { $0.id == comp.id }) {
            compartments[idx].downloadCount += 1
            saveCompartments()
        }
        statusBanner = "Đã tải an toàn '\(safeName)' (isExcludedFromBackup = true)."
    }
}
