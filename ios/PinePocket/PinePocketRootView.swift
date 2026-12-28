import SwiftUI
import UIKit

/// Root 5-tab PineRing shell: `Trình duyệt`, `AI`, `Studio`, `PC`, `Kho`.
/// Locks landscape fullscreen when entering `PC` and lazily mounts heavy tabs.
struct PinePocketRootView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var browserStore = BrowserStore()
    @StateObject private var aiWebBridge = AIWebBridge()
    @StateObject private var brainEngine = LocalBrainEngine()
    @StateObject private var chatStore = ChatSessionStore()
    @StateObject private var studioStore = StudioStore()
    @StateObject private var pineDeskClient = PineDeskClient()
    @StateObject private var vaultManager = VaultManager()
    @StateObject private var modelService = ModelLibraryService()
    @StateObject private var mcpService = MCPClientService()
    @StateObject private var orientationManager = OrientationManager.shared

    @State private var mountedTabs: Set<PinePocketTab> = [.browser, .brain]

    var body: some View {
        ZStack(alignment: .top) {
            if appState.selectedTab == .pc {
                PineDeskRemoteView(
                    pineDeskClient: pineDeskClient,
                    orientationManager: orientationManager
                )
            } else {
                TabView(selection: $appState.selectedTab) {
                    BrowserView(store: browserStore, aiWebBridge: aiWebBridge)
                        .tabItem {
                            Label("Trình duyệt", systemImage: "safari")
                        }
                        .tag(PinePocketTab.browser)

                    BrainView(
                        engine: brainEngine,
                        chatStore: chatStore,
                        modelService: modelService,
                        pineDeskClient: pineDeskClient,
                        mcpService: mcpService,
                        browserStore: browserStore
                    )
                    .tabItem {
                        Label("AI", systemImage: "sparkles")
                    }
                    .tag(PinePocketTab.brain)

                    Group {
                        if mountedTabs.contains(.studio) {
                            StudioView(
                                studioStore: studioStore,
                                isActive: appState.selectedTab == .studio
                            )
                        } else {
                            PinePocketTheme.geminiCanvas
                        }
                    }
                    .tabItem {
                        Label("Studio", systemImage: "play.square.stack")
                    }
                    .tag(PinePocketTab.studio)

                    Color.black
                        .tabItem {
                            Label("PC", systemImage: "desktopcomputer")
                        }
                        .tag(PinePocketTab.pc)

                    Group {
                        if mountedTabs.contains(.vault) {
                            VaultOpsecView(
                                vaultManager: vaultManager,
                                studioStore: studioStore,
                                pineDeskClient: pineDeskClient
                            )
                        } else {
                            PinePocketTheme.geminiCanvas
                        }
                    }
                    .tabItem {
                        Label("Kho", systemImage: "folder.fill")
                    }
                    .tag(PinePocketTab.vault)
                }
                .tint(PinePocketTheme.geminiAccent)
            }

            if let toast = appState.toastMessage, appState.selectedTab != .pc {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(PinePocketTheme.geminiSurface, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
        .onAppear {
            aiWebBridge.bind(browserStore: browserStore)
            brainEngine.bind(
                appState: appState,
                modelService: modelService,
                chatStore: chatStore,
                pineDeskClient: pineDeskClient,
                aiWebBridge: aiWebBridge,
                studioStore: studioStore
            )
            Task {
                await modelService.refreshAsync()
                brainEngine.syncDefaultModel(from: modelService, autoLoad: false)
                studioStore.refreshMediaAsync()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                vaultManager.lockAll()
                browserStore.suspendBackgroundTabs()
            }
        }
        .onChange(of: appState.selectedTab) { _, tab in
            mountedTabs.insert(tab)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if tab != .pc && orientationManager.isLandscapeLocked {
                orientationManager.unlockPortrait()
            }
            let taskName: String
            switch tab {
            case .browser: taskName = "browser"
            case .brain: taskName = "local_ai"
            case .studio: taskName = "studio_3d"
            case .pc: taskName = "idle"
            case .vault: taskName = "vault"
            }
            appState.memoryArbitrator.arbitrate(
                activeTask: taskName,
                openWebTabs: browserStore.tabs.count
            )
        }
    }
}
