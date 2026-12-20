import Foundation
import Network

/// Theo dõi việc mất mạng, có mạng lại và chuyển đổi giữa Wi-Fi và 5G.
@MainActor
final class NetworkMonitor {
    enum Change {
        case lost
        case restored
        case switched
    }

    var onChange: ((Change, String) -> Void)?

    private let monitor = NWPathMonitor()
    private var lastConnected: Bool?
    private var lastInterface = ""
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let interface: String
            if path.usesInterfaceType(.wifi) {
                interface = "Wi-Fi"
            } else if path.usesInterfaceType(.cellular) {
                interface = "Di động"
            } else {
                interface = "Khác"
            }
            Task { @MainActor [weak self] in
                self?.handle(connected: connected, interface: interface)
            }
        }
        monitor.start(queue: DispatchQueue(label: "pineplay.network.monitor", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    private func handle(connected: Bool, interface: String) {
        let wasConnected = lastConnected
        let previousInterface = lastInterface
        lastConnected = connected
        if connected {
            lastInterface = interface
        }

        // Lần báo đầu tiên chỉ ghi nhận trạng thái ban đầu.
        guard let wasConnected else { return }
        if wasConnected && !connected {
            onChange?(.lost, interface)
        } else if !wasConnected && connected {
            onChange?(.restored, interface)
        } else if connected && previousInterface != interface {
            onChange?(.switched, interface)
        }
    }
}
