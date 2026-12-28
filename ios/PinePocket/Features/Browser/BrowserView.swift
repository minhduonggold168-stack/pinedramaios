import SwiftUI
import WebKit

/// Safari-style real `WKWebView` browser (`PineBrowser`) with JavaScript ON by default,
/// floating bottom address/search bar, multi-tab management, bookmarks & history,
/// optional ad-blocker toggle in menu, and `AIWebBridge` confirmation alerts.
struct BrowserView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var store: BrowserStore
    @ObservedObject var aiWebBridge: AIWebBridge

    @State private var showTabsSheet = false
    @State private var showBookmarksSheet = false
    @FocusState private var isAddressFocused: Bool

    private var activeTab: BrowserTabModel? { store.activeTab }

    var body: some View {
        ZStack(alignment: .bottom) {
            PinePocketTheme.geminiCanvas.ignoresSafeArea()

            VStack(spacing: 0) {
                if let tab = activeTab {
                    if tab.urlString != "about:blank" && tab.estimatedProgress > 0.02 && tab.estimatedProgress < 0.99 {
                        ProgressView(value: tab.estimatedProgress)
                            .progressViewStyle(.linear)
                            .tint(PinePocketTheme.geminiAccent)
                            .frame(height: 2)
                    }

                    if tab.urlString == "about:blank" {
                        startPage
                    } else {
                        PineWebViewContainer(store: store, tab: tab)
                            .id(tab.id)
                            .ignoresSafeArea(edges: .horizontal)
                    }
                } else {
                    startPage
                }
            }
            .padding(.bottom, 108)

            floatingBottomBar
        }
        .background(PinePocketTheme.geminiCanvas)
        .onAppear {
            store.bind(appState: appState)
            aiWebBridge.bind(browserStore: store)
        }
        .onChange(of: appState.threatProfile) { _, newProfile in
            store.compileRules(for: newProfile)
        }
        .sheet(isPresented: $showTabsSheet) {
            BrowserTabsSheet(store: store)
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showBookmarksSheet) {
            BookmarksHistorySheet(store: store)
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
        .alert(
            "Xác nhận thao tác nhạy cảm",
            isPresented: Binding(
                get: { aiWebBridge.pendingConfirmation != nil },
                set: { if !$0 { aiWebBridge.resolveConfirmation(approved: false) } }
            ),
            presenting: aiWebBridge.pendingConfirmation
        ) { _ in
            Button("Hủy", role: .cancel) {
                aiWebBridge.resolveConfirmation(approved: false)
            }
            Button("Cho phép", role: .destructive) {
                aiWebBridge.resolveConfirmation(approved: true)
            }
        } message: { info in
            Text("[\(info.riskCategory)]\n\(info.detail)\nTrang: \(info.urlString)")
        }
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PineRing")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(PinePocketTheme.primaryText)
                    Text("Duyệt web nhanh, mượt như Safari với trợ lý AI đi kèm.")
                        .font(.subheadline)
                        .foregroundStyle(PinePocketTheme.secondaryText)
                }
                .padding(.top, 28)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Yêu thích")
                        .font(.headline)
                        .foregroundStyle(PinePocketTheme.primaryText)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 12)], spacing: 14) {
                        ForEach(store.bookmarks.prefix(8)) { bm in
                            Button {
                                store.navigateActiveTab(to: bm.urlString)
                            } label: {
                                VStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .fill(PinePocketTheme.geminiSurface)
                                        .frame(width: 62, height: 62)
                                        .overlay(
                                            Image(systemName: bm.iconName)
                                                .font(.title3)
                                                .foregroundStyle(PinePocketTheme.geminiAccent)
                                        )
                                    Text(bm.title)
                                        .font(.caption)
                                        .foregroundStyle(PinePocketTheme.primaryText)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !store.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Gần đây")
                                .font(.headline)
                                .foregroundStyle(PinePocketTheme.primaryText)
                            Spacer()
                            Button("Xem tất cả") {
                                showBookmarksSheet = true
                            }
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.geminiAccent)
                        }

                        ForEach(store.history.prefix(5)) { item in
                            Button {
                                store.navigateActiveTab(to: item.urlString)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "clock")
                                        .font(.subheadline)
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.subheadline)
                                            .foregroundStyle(PinePocketTheme.primaryText)
                                            .lineLimit(1)
                                        Text(item.urlString)
                                            .font(.caption2)
                                            .foregroundStyle(PinePocketTheme.tertiaryText)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
    }

    private var floatingBottomBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.secondaryText)

                TextField("Tìm kiếm hoặc nhập địa chỉ web", text: $store.addressInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .focused($isAddressFocused)
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .onSubmit {
                        isAddressFocused = false
                        store.navigateActiveTab(to: store.addressInput)
                    }

                if !store.addressInput.isEmpty && isAddressFocused {
                    Button {
                        store.addressInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(PinePocketTheme.tertiaryText)
                    }
                } else if activeTab?.urlString != "about:blank" {
                    Button {
                        store.reloadOrStop()
                    } label: {
                        Image(systemName: store.isLoading ? "xmark" : "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(PinePocketTheme.primaryText)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(PinePocketTheme.geminiSurface, in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.42), radius: 10, y: 4)

            HStack {
                Button { store.goBack() } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 40, height: 32)
                }
                .disabled(!(activeTab?.canGoBack ?? false))

                Spacer()

                Button { store.goForward() } label: {
                    Image(systemName: "chevron.right")
                        .frame(width: 40, height: 32)
                }
                .disabled(!(activeTab?.canGoForward ?? false))

                Spacer()

                Button { showBookmarksSheet = true } label: {
                    Image(systemName: "book")
                        .frame(width: 40, height: 32)
                }

                Spacer()

                Button { showTabsSheet = true } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(PinePocketTheme.primaryText, lineWidth: 1.5)
                            .frame(width: 20, height: 20)
                        Text("\(store.tabs.count)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    .frame(width: 40, height: 32)
                }

                Spacer()

                Menu {
                    Button {
                        store.sendActivePageToAI()
                    } label: {
                        Label("Hỏi AI về trang này", systemImage: "sparkles")
                    }
                    .disabled(activeTab?.urlString == "about:blank")

                    Button {
                        store.toggleBookmarkForActiveTab()
                    } label: {
                        let saved = activeTab.map { store.isBookmarked($0.urlString) } ?? false
                        Label(saved ? "Bỏ dấu trang" : "Thêm dấu trang", systemImage: saved ? "bookmark.slash" : "bookmark")
                    }
                    .disabled(activeTab?.urlString == "about:blank")

                    Button {
                        store.adBlockEnabled.toggle()
                        if store.adBlockEnabled {
                            store.compileRules(for: appState.threatProfile)
                        }
                    } label: {
                        Label(
                            store.adBlockEnabled ? "Chặn quảng cáo: Bật" : "Chặn quảng cáo: Tắt",
                            systemImage: store.adBlockEnabled ? "shield.fill" : "shield"
                        )
                    }

                    Button {
                        store.createNewTab()
                    } label: {
                        Label("Tab mới", systemImage: "plus.square")
                    }

                    Divider()

                    Button(role: .destructive) {
                        store.clearHistory()
                    } label: {
                        Label("Xóa lịch sử", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 40, height: 32)
                }
            }
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(PinePocketTheme.primaryText)
            .padding(.horizontal, 8)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            PinePocketTheme.geminiCanvas.opacity(0.95)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}

private struct PineWebViewContainer: UIViewRepresentable {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTabModel

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, tabID: tab.id)
    }

    func makeUIView(context: Context) -> WKWebView {
        if let existing = store.webView(for: tab.id) {
            existing.navigationDelegate = context.coordinator
            existing.uiDelegate = context.coordinator
            context.coordinator.observe(existing)
            return existing
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        wv.backgroundColor = UIColor(red: 0.055, green: 0.059, blue: 0.071, alpha: 1.0)
        wv.isOpaque = false
        wv.scrollView.keyboardDismissMode = .onDrag

        store.registerWebView(wv, for: tab.id)
        context.coordinator.observe(wv)

        if let url = URL(string: tab.urlString), tab.urlString != "about:blank" {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        uiView.configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidateObservations()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let store: BrowserStore
        let tabID: UUID
        private var progressObs: NSKeyValueObservation?
        private var backObs: NSKeyValueObservation?
        private var forwardObs: NSKeyValueObservation?
        private var titleObs: NSKeyValueObservation?

        init(store: BrowserStore, tabID: UUID) {
            self.store = store
            self.tabID = tabID
        }

        func observe(_ webView: WKWebView) {
            invalidateObservations()
            progressObs = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.store.updateNavigationState(
                        tabID: self.tabID,
                        canGoBack: wv.canGoBack,
                        canGoForward: wv.canGoForward,
                        progress: wv.estimatedProgress
                    )
                }
            }
            backObs = webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.store.updateNavigationState(
                        tabID: self.tabID,
                        canGoBack: wv.canGoBack,
                        canGoForward: wv.canGoForward,
                        progress: wv.estimatedProgress
                    )
                }
            }
            forwardObs = webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.store.updateNavigationState(
                        tabID: self.tabID,
                        canGoBack: wv.canGoBack,
                        canGoForward: wv.canGoForward,
                        progress: wv.estimatedProgress
                    )
                }
            }
            titleObs = webView.observe(\.title, options: [.new]) { [weak self] wv, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.store.updateTabMetadata(
                        tabID: self.tabID,
                        title: wv.title,
                        urlString: wv.url?.absoluteString,
                        recordHistory: false
                    )
                }
            }
        }

        func invalidateObservations() {
            progressObs?.invalidate()
            backObs?.invalidate()
            forwardObs?.invalidate()
            titleObs?.invalidate()
            progressObs = nil
            backObs = nil
            forwardObs = nil
            titleObs = nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.setLoading(true, tabID: self.tabID)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.setLoading(false, tabID: self.tabID)
                self.store.updateNavigationState(
                    tabID: self.tabID,
                    canGoBack: webView.canGoBack,
                    canGoForward: webView.canGoForward,
                    progress: 1.0
                )
                self.store.updateTabMetadata(
                    tabID: self.tabID,
                    title: webView.title,
                    urlString: webView.url?.absoluteString,
                    recordHistory: true
                )
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.setLoading(false, tabID: self.tabID)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.store.setLoading(false, tabID: self.tabID)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}

private struct BrowserTabsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.tabs) { tab in
                    HStack(spacing: 12) {
                        Button {
                            store.selectTab(tab.id)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(tab.title)
                                    .font(.subheadline.weight(tab.id == store.activeTabID ? .semibold : .regular))
                                    .foregroundStyle(PinePocketTheme.primaryText)
                                    .lineLimit(1)
                                Text(tab.urlString == "about:blank" ? "Trang bắt đầu" : tab.urlString)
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
                    .listRowBackground(PinePocketTheme.geminiSurface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(PinePocketTheme.geminiCanvas)
            .navigationTitle("Các tab đang mở")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Xong") { dismiss() }
                }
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

private struct BookmarksHistorySheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSection = 0
    @State private var newTitle = ""
    @State private var newURL = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $selectedSection) {
                    Text("Dấu trang").tag(0)
                    Text("Lịch sử").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if selectedSection == 0 {
                    List {
                        Section("Thêm dấu trang") {
                            TextField("Tên trang", text: $newTitle)
                            TextField("https://...", text: $newURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Lưu dấu trang") {
                                store.addBookmark(title: newTitle, urlString: newURL)
                                newTitle = ""
                                newURL = ""
                            }
                            .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .listRowBackground(PinePocketTheme.geminiSurface)

                        Section("Đã lưu") {
                            ForEach(store.bookmarks) { bm in
                                Button {
                                    store.navigateActiveTab(to: bm.urlString)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Image(systemName: bm.iconName)
                                            .foregroundStyle(PinePocketTheme.geminiAccent)
                                        VStack(alignment: .leading) {
                                            Text(bm.title).foregroundStyle(PinePocketTheme.primaryText)
                                            Text(bm.urlString).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText).lineLimit(1)
                                        }
                                    }
                                }
                                .swipeActions {
                                    Button("Xóa", role: .destructive) {
                                        store.removeBookmark(bm.id)
                                    }
                                }
                            }
                        }
                        .listRowBackground(PinePocketTheme.geminiSurface)
                    }
                    .scrollContentBackground(.hidden)
                } else {
                    List {
                        if store.history.isEmpty {
                            Text("Chưa có lịch sử duyệt web.")
                                .foregroundStyle(PinePocketTheme.secondaryText)
                                .listRowBackground(PinePocketTheme.geminiSurface)
                        } else {
                            ForEach(store.history) { item in
                                Button {
                                    store.navigateActiveTab(to: item.urlString)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title).foregroundStyle(PinePocketTheme.primaryText).lineLimit(1)
                                        Text(item.urlString).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText).lineLimit(1)
                                    }
                                }
                                .listRowBackground(PinePocketTheme.geminiSurface)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(PinePocketTheme.geminiCanvas)
            .navigationTitle(selectedSection == 0 ? "Dấu trang" : "Lịch sử")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedSection == 1 && !store.history.isEmpty {
                        Button("Xóa hết", role: .destructive) { store.clearHistory() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }
}
