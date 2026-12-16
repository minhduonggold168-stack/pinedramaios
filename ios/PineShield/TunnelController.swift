import Combine
import Foundation
import NetworkExtension

@MainActor
final class TunnelController: ObservableObject {
    @Published var status: NEVPNStatus = .invalid
    @Published var filterMode: FilterMode {
        didSet {
            store.filterMode = filterMode
        }
    }
    @Published var customAllowlist: [String]
    @Published var stats: SharedStatsSnapshot
    @Published var errorMessage: String?
    @Published var isBusy = false

    private let store = SharedStore.shared
    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?

    init() {
        self.filterMode = store.filterMode
        self.customAllowlist = store.customAllowlist
        self.stats = store.snapshot()
        observeVPNStatus()
        Task {
            await loadManager()
        }
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    var isConnectedOrConnecting: Bool {
        status == .connected || status == .connecting || status == .reasserting
    }

    var statusLabel: String {
        switch status {
        case .connected:
            return "Đang bật bảo vệ DNS"
        case .connecting:
            return "Đang kết nối..."
        case .reasserting:
            return "Đang kết nối lại..."
        case .disconnecting:
            return "Đang tắt..."
        case .disconnected, .invalid:
            return "Đang tắt"
        @unknown default:
            return "Không xác định"
        }
    }

    func refreshStats() {
        stats = store.snapshot()
        customAllowlist = store.customAllowlist
    }

    func resetStats() {
        store.resetStats()
        refreshStats()
    }

    func addCustomAllowDomain(_ rawDomain: String) {
        let normalized = DomainMatcher.normalizeDomain(rawDomain)
        guard !normalized.isEmpty else { return }
        var updated = Set(store.customAllowlist)
        updated.insert(normalized)
        store.customAllowlist = Array(updated).sorted()
        customAllowlist = store.customAllowlist
    }

    func removeCustomAllowDomain(at offsets: IndexSet) {
        var list = store.customAllowlist
        for index in offsets.sorted(by: >) {
            if list.indices.contains(index) {
                list.remove(at: index)
            }
        }
        store.customAllowlist = list
        customAllowlist = store.customAllowlist
    }

    func toggleTunnel() {
        Task {
            if isConnectedOrConnecting {
                await stopTunnel()
            } else {
                await startTunnel()
            }
        }
    }

    func loadManager() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let existing = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == SharedConfig.tunnelBundleID
            }) ?? managers.first {
                self.manager = existing
                self.status = existing.connection.status
            } else {
                self.manager = nil
                self.status = .disconnected
            }
            self.errorMessage = nil
        } catch {
            self.errorMessage = formatFriendlyError(error)
        }
    }

    func startTunnel() async {
        isBusy = true
        defer { isBusy = false }

        do {
            let activeManager: NETunnelProviderManager
            if let existing = manager {
                activeManager = existing
            } else {
                let created = NETunnelProviderManager()
                let proto = NETunnelProviderProtocol()
                proto.providerBundleIdentifier = SharedConfig.tunnelBundleID
                proto.serverAddress = "198.18.0.1"
                created.protocolConfiguration = proto
                created.localizedDescription = SharedConfig.tunnelLocalizedDescription
                activeManager = created
            }

            activeManager.isEnabled = true
            try await activeManager.saveToPreferences()
            try await activeManager.loadFromPreferences()

            self.manager = activeManager
            try activeManager.connection.startVPNTunnel()
            self.status = activeManager.connection.status
            self.errorMessage = nil
        } catch {
            self.errorMessage = formatFriendlyError(error)
        }
    }

    func stopTunnel() async {
        isBusy = true
        defer { isBusy = false }

        manager?.connection.stopVPNTunnel()
        status = manager?.connection.status ?? .disconnected
    }

    private func observeVPNStatus() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let connection = notification.object as? NEVPNConnection
            Task { @MainActor in
                if let connection {
                    self.status = connection.status
                } else if let currentStatus = self.manager?.connection.status {
                    self.status = currentStatus
                }
                self.refreshStats()
            }
        }
    }

    private func formatFriendlyError(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NEVPNErrorDomain {
            return "Không thể bật cấu hình NetworkExtension (\(nsError.localizedDescription)). " +
                "Lưu ý: quyền Packet Tunnel trên iOS yêu cầu app được ký bằng tài khoản Apple Developer trả phí. " +
                "Nếu chưa có chứng chỉ trả phí, hãy cài hồ sơ .mobileconfig từ trang web Safari."
        }
        return error.localizedDescription
    }
}
