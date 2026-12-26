import SwiftUI

/// Root 5-tab navigation shell tailored for one-handed iPhone 11 use.
struct PinePocketRootView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var browserStore = BrowserStore()
    @StateObject private var brainEngine = LocalBrainEngine()
    @StateObject private var vaultManager = VaultManager()
    @StateObject private var modelService = ModelLibraryService()
    @StateObject private var mcpService = MCPClientService()

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $appState.selectedTab) {
                BrowserView(store: browserStore)
                    .tabItem {
                        Label("Trình duyệt", systemImage: "safari")
                    }
                    .tag(PinePocketTab.browser)

                BrainView(engine: brainEngine, modelService: modelService)
                    .tabItem {
                        Label("AI Cục bộ", systemImage: "cpu")
                    }
                    .tag(PinePocketTab.brain)

                StudioView()
                    .tabItem {
                        Label("Studio", systemImage: "cube.transparent")
                    }
                    .tag(PinePocketTab.studio)

                VaultOpsecView(vaultManager: vaultManager)
                    .tabItem {
                        Label("Vault", systemImage: "lock.shield")
                    }
                    .tag(PinePocketTab.vault)

                ModelsResourcesView(
                    brainEngine: brainEngine,
                    modelService: modelService,
                    mcpService: mcpService
                )
                .tabItem {
                    Label("Mô hình", systemImage: "slider.horizontal.3")
                }
                .tag(PinePocketTab.models)
            }
            .tint(PinePocketTheme.accent)

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(PinePocketTheme.surfaceElevated, in: Capsule())
                    .overlay(Capsule().stroke(PinePocketTheme.hairline, lineWidth: 0.7))
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
        .onAppear {
            modelService.refresh()
            brainEngine.syncDefaultModel(from: modelService, autoLoad: false)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                vaultManager.lockAll()
                browserStore.suspendBackgroundTabs()
            }
        }
        .onChange(of: appState.selectedTab) { _, tab in
            let taskName: String
            switch tab {
            case .browser: taskName = "browser"
            case .brain: taskName = "local_ai"
            case .studio: taskName = "studio_3d"
            case .vault: taskName = "vault"
            case .models: taskName = "models"
            }
            appState.memoryArbitrator.arbitrate(
                activeTask: taskName,
                openWebTabs: browserStore.tabs.count
            )
        }
    }
}
