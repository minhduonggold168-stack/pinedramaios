import Foundation
import Network
import UIKit
import WebKit

/// Full Safari-like `WKWebView` browser store (`PineBrowser`) with JavaScript ON by default,
/// optional ad-blocking content rules, multi-tab management, persistent bookmarks & history,
/// live page handoff to PineRing AI, and safe `AIWebBridge` access.
@MainActor
final class BrowserStore: ObservableObject {
    private static let bookmarksFile = "browser_bookmarks.json"
    private static let historyFile = "browser_history.json"
    private static let adBlockKey = "pinering.v3.adblock_enabled"

    @Published var compartments: [BrowserCompartment] = BrowserCompartment.defaults()
    @Published var activeCompartmentID: UUID
    @Published var tabs: [BrowserTabModel] = []
    @Published var activeTabID: UUID?
    @Published var addressInput: String = ""
    @Published var bookmarks: [BrowserBookmark] = BrowserBookmark.defaults()
    @Published var history: [BrowserHistoryEntry] = []
    @Published var adBlockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(adBlockEnabled, forKey: Self.adBlockKey)
            applyAdBlockStateToAllWebViews()
        }
    }
    @Published private(set) var compiledRuleList: WKContentRuleList?
    @Published private(set) var isLoading: Bool = false
    @Published var statusBanner: String?

    private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    private var webViews: [UUID: WKWebView] = [:]
    private weak var weakAppState: AppState?
    private var isBound = false

    init() {
        let initialCompartments = BrowserCompartment.defaults()
        let initialID = initialCompartments.first?.id ?? UUID()
        self.compartments = initialCompartments
        self.activeCompartmentID = initialID
        if UserDefaults.standard.object(forKey: Self.adBlockKey) == nil {
            self.adBlockEnabled = true
        } else {
            self.adBlockEnabled = UserDefaults.standard.bool(forKey: Self.adBlockKey)
        }
        createInitialTab(in: initialID)
        Task { [weak self] in
            await self?.loadBookmarksAndHistoryAsync()
        }
    }

    func bind(appState: AppState) {
        weakAppState = appState
        guard !isBound else { return }
        isBound = true
        if adBlockEnabled {
            compileRules(for: appState.threatProfile)
        }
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

    func activeWebView() -> WKWebView? {
        guard let id = activeTabID else { return nil }
        return webViews[id]
    }

    func registerWebView(_ webView: WKWebView, for tabID: UUID) {
        webViews[tabID] = webView
        if adBlockEnabled, let rules = compiledRuleList {
            webView.configuration.userContentController.add(rules)
        }
    }

    func unregisterWebView(for tabID: UUID) {
        webViews.removeValue(forKey: tabID)
    }

    func webView(for tabID: UUID) -> WKWebView? {
        webViews[tabID]
    }

    func dataStore(for compartment: BrowserCompartment) -> WKWebsiteDataStore {
        if let existing = dataStores[compartment.id] {
            return existing
        }
        let store = WKWebsiteDataStore.default()
        dataStores[compartment.id] = store
        return store
    }

    private func createInitialTab(in compartmentID: UUID) {
        let tab = BrowserTabModel(
            id: UUID(),
            compartmentID: compartmentID,
            title: "Trang mới",
            urlString: "about:blank",
            jsEnabled: true,
            antiFingerprintEnabled: false
        )
        tabs.append(tab)
        activeTabID = tab.id
        addressInput = ""
    }

    @discardableResult
    func createNewTab(initialURL: String = "about:blank") -> BrowserTabModel {
        let tab = BrowserTabModel(
            id: UUID(),
            compartmentID: activeCompartmentID,
            title: initialURL == "about:blank" ? "Trang mới" : initialURL,
            urlString: initialURL,
            jsEnabled: true,
            antiFingerprintEnabled: false
        )
        tabs.append(tab)
        activeTabID = tab.id
        addressInput = initialURL == "about:blank" ? "" : initialURL
        return tab
    }

    func selectTab(_ tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        activeTabID = tab.id
        addressInput = tab.urlString == "about:blank" ? "" : tab.urlString
    }

    func closeTab(_ tabID: UUID) {
        webViews.removeValue(forKey: tabID)
        tabs.removeAll { $0.id == tabID }
        if activeTabID == tabID {
            if let next = tabs.last {
                activeTabID = next.id
                addressInput = next.urlString == "about:blank" ? "" : next.urlString
            } else {
                createInitialTab(in: activeCompartmentID)
            }
        }
    }

    func compileRules(for profile: ThreatProfileID) {
        guard adBlockEnabled else {
            compiledRuleList = nil
            applyAdBlockStateToAllWebViews()
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let compiled = try? PinePocketCoreBridge.shared.compileContentRules(profile: profile) else {
                return
            }
            await MainActor.run { [weak self] in
                WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "pinering.adblock.\(profile.rawValue)",
                    encodedContentRuleList: compiled.rulesJson
                ) { [weak self] list, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.adBlockEnabled else { return }
                        self.compiledRuleList = list
                        self.applyAdBlockStateToAllWebViews()
                    }
                }
            }
        }
    }

    private func applyAdBlockStateToAllWebViews() {
        for (_, wv) in webViews {
            let ucc = wv.configuration.userContentController
            ucc.removeAllContentRuleLists()
            if adBlockEnabled, let rules = compiledRuleList {
                ucc.add(rules)
            }
        }
    }

    func navigateActiveTab(to rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if activeTabID == nil {
            createInitialTab(in: activeCompartmentID)
        }
        guard let id = activeTabID, let idx = tabs.firstIndex(where: { $0.id == id }) else { return }

        let resolved = resolveAddressOrSearch(trimmed)
        let finalURLString: String
        if let sanitized = try? PinePocketCoreBridge.shared.sanitizeURL(resolved) {
            finalURLString = sanitized.sanitizedUrl
        } else {
            finalURLString = resolved
        }

        tabs[idx].urlString = finalURLString
        tabs[idx].isSuspended = false
        tabs[idx].jsEnabled = true
        tabs[idx].plainHTTPConfirmationURL = nil
        tabs[idx].airGappedBlockedHost = nil
        addressInput = finalURLString
        isLoading = true

        if let url = URL(string: finalURLString), let wv = webViews[id] {
            wv.load(URLRequest(url: url))
        }
    }

    private func resolveAddressOrSearch(_ input: String) -> String {
        if input.lowercased().hasPrefix("http://") || input.lowercased().hasPrefix("https://") {
            return input
        }
        if !input.contains(" ") && input.contains(".") {
            return "https://\(input)"
        }
        let encoded = input.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? input
        return "https://www.google.com/search?q=\(encoded)"
    }

    func goBack() {
        guard let id = activeTabID, let wv = webViews[id], wv.canGoBack else { return }
        wv.goBack()
    }

    func goForward() {
        guard let id = activeTabID, let wv = webViews[id], wv.canGoForward else { return }
        wv.goForward()
    }

    func reloadOrStop() {
        guard let id = activeTabID, let wv = webViews[id] else { return }
        if isLoading {
            wv.stopLoading()
            isLoading = false
        } else {
            wv.reload()
        }
    }

    func setLoading(_ loading: Bool, tabID: UUID) {
        if activeTabID == tabID {
            isLoading = loading
        }
    }

    func updateNavigationState(tabID: UUID, canGoBack: Bool, canGoForward: Bool, progress: Double) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if tabs[idx].canGoBack != canGoBack { tabs[idx].canGoBack = canGoBack }
        if tabs[idx].canGoForward != canGoForward { tabs[idx].canGoForward = canGoForward }
        if abs(tabs[idx].estimatedProgress - progress) > 0.01 || progress == 0 || progress == 1 {
            tabs[idx].estimatedProgress = progress
        }
    }

    func updateTabMetadata(tabID: UUID, title: String?, urlString: String?, recordHistory: Bool = false) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if let title, !title.isEmpty {
            tabs[idx].title = title
        }
        if let urlString, !urlString.isEmpty {
            tabs[idx].urlString = urlString
            if activeTabID == tabID && urlString != "about:blank" {
                addressInput = urlString
            }
            if recordHistory && urlString.hasPrefix("http") {
                addHistoryEntry(title: tabs[idx].title, urlString: urlString)
            }
        }
    }

    func toggleBookmarkForActiveTab() {
        guard let tab = activeTab, tab.urlString.hasPrefix("http") else { return }
        if let idx = bookmarks.firstIndex(where: { $0.urlString == tab.urlString }) {
            bookmarks.remove(at: idx)
            weakAppState?.showToast("Đã bỏ dấu trang.")
        } else {
            bookmarks.insert(BrowserBookmark(title: tab.title, urlString: tab.urlString, iconName: "bookmark.fill"), at: 0)
            weakAppState?.showToast("Đã lưu dấu trang.")
        }
        persistBookmarks()
    }

    func isBookmarked(_ urlString: String) -> Bool {
        bookmarks.contains(where: { $0.urlString == urlString })
    }

    func addBookmark(title: String, urlString: String) {
        let cleanURL = resolveAddressOrSearch(urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleanURL.isEmpty else { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks.insert(
            BrowserBookmark(title: cleanTitle.isEmpty ? cleanURL : cleanTitle, urlString: cleanURL),
            at: 0
        )
        persistBookmarks()
    }

    func removeBookmark(_ id: UUID) {
        bookmarks.removeAll { $0.id == id }
        persistBookmarks()
    }

    func addHistoryEntry(title: String, urlString: String) {
        history.removeAll { $0.urlString == urlString }
        history.insert(BrowserHistoryEntry(title: title.isEmpty ? urlString : title, urlString: urlString), at: 0)
        if history.count > 120 {
            history = Array(history.prefix(120))
        }
        persistHistory()
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
        weakAppState?.showToast("Đã xóa lịch sử duyệt web.")
    }

    /// Suspends inactive background WebViews to keep memory under control on 4 GB RAM devices.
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

    func captureActivePageContext() async -> (url: String, title: String, content: String)? {
        guard let id = activeTabID, let tab = activeTab, tab.urlString != "about:blank" else { return nil }
        guard let wv = webViews[id] else {
            return (tab.urlString, tab.title, tab.title)
        }
        let script = """
        const root = document.querySelector('article') || document.querySelector('main') || document.body;
        if (!root) return '';
        const clone = root.cloneNode(true);
        clone.querySelectorAll('script, style, noscript, svg, iframe, [hidden]').forEach(n => n.remove());
        return (clone.innerText || clone.textContent || '').trim().slice(0, 3200);
        """
        let raw = try? await wv.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let text = (raw as? String) ?? ""
        return (tab.urlString, tab.title, text.isEmpty ? tab.title : text)
    }

    func sendActivePageToAI() {
        Task { [weak self] in
            guard let self, let ctx = await self.captureActivePageContext() else { return }
            self.weakAppState?.sendBrowserContentToBrain(sourceURL: ctx.url, rawHTMLOrText: ctx.content)
        }
    }

    private func loadBookmarksAndHistoryAsync() async {
        let bmURL = SandboxStorage.shared.appSupportRoot.appendingPathComponent(Self.bookmarksFile)
        let histURL = SandboxStorage.shared.appSupportRoot.appendingPathComponent(Self.historyFile)
        let loaded = await Task.detached(priority: .utility) { () -> ([BrowserBookmark]?, [BrowserHistoryEntry]?) in
            let decoder = JSONDecoder()
            let bm = (try? Data(contentsOf: bmURL)).flatMap { try? decoder.decode([BrowserBookmark].self, from: $0) }
            let hist = (try? Data(contentsOf: histURL)).flatMap { try? decoder.decode([BrowserHistoryEntry].self, from: $0) }
            return (bm, hist)
        }.value
        if let bm = loaded.0, !bm.isEmpty {
            bookmarks = bm
        }
        if let hist = loaded.1 {
            history = hist
        }
    }

    private func persistBookmarks() {
        let snapshot = bookmarks
        let dest = SandboxStorage.shared.appSupportRoot.appendingPathComponent(Self.bookmarksFile)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: dest, options: .atomic)
                SandboxStorage.shared.markExcludedFromBackup(dest)
            }
        }
    }

    private func persistHistory() {
        let snapshot = history
        let dest = SandboxStorage.shared.appSupportRoot.appendingPathComponent(Self.historyFile)
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: dest, options: .atomic)
                SandboxStorage.shared.markExcludedFromBackup(dest)
            }
        }
    }
}
