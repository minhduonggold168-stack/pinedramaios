import SwiftUI
import UIKit

/// Root 5-tab navigation shell tailored for one-handed iPhone 11 use.
/// Mounts heavy tabs lazily and dismisses the keyboard cleanly on tab switch.
struct PinePocketRootView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var browserStore = BrowserStore()
    @StateObject private var brainEngine = LocalBrainEngine()
    @StateObject private var vaultManager = VaultManager()
    @StateObject private var modelService = ModelLibraryService()
    @StateObject private var mcpService = MCPClientService()

    @State private var mountedTabs: Set<PinePocketTab> = [.browser]

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $appState.selectedTab) {
                BrowserView(store: browserStore)
                    .tabItem {
                        Label("Trình duyệt", systemImage: "safari")
                    }
                    .tag(PinePocketTab.browser)

                Group {
                    if mountedTabs.contains(.brain) {
                        BrainView(engine: brainEngine, modelService: modelService)
                    } else {
                        PinePocketTheme.canvas
                    }
                }
                .tabItem {
                    Label("AI Cục bộ", systemImage: "cpu")
                }
                .tag(PinePocketTab.brain)

                Group {
                    if mountedTabs.contains(.studio) {
                        StudioView(isActive: appState.selectedTab == .studio)
                    } else {
                        PinePocketTheme.canvas
                    }
                }
                .tabItem {
                    Label("Studio", systemImage: "cube.transparent")
                }
                .tag(PinePocketTab.studio)

                Group {
                    if mountedTabs.contains(.vault) {
                        VaultOpsecView(vaultManager: vaultManager)
                    } else {
                        PinePocketTheme.canvas
                    }
                }
                .tabItem {
                    Label("Vault", systemImage: "lock.shield")
                }
                .tag(PinePocketTab.vault)

                Group {
                    if mountedTabs.contains(.models) {
                        ModelsResourcesView(
                            brainEngine: brainEngine,
                            modelService: modelService,
                            mcpService: mcpService
                        )
                    } else {
                        PinePocketTheme.canvas
                    }
                }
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
            brainEngine.bind(appState: appState)
            Task {
                await modelService.refreshAsync()
                brainEngine.syncDefaultModel(from: modelService, autoLoad: false)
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
