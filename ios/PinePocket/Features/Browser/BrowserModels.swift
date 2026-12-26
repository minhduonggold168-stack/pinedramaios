import Foundation
import SwiftUI

enum ProxyKind: String, CaseIterable, Codable, Identifiable {
    case none
    case socks5
    case http

    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Không dùng Proxy"
        case .socks5: return "SOCKS5"
        case .http: return "HTTP CONNECT"
        }
    }
}

struct CompartmentProxyConfig: Codable, Equatable {
    var kind: ProxyKind = .none
    var host: String = "127.0.0.1"
    var port: Int = 9050

    var isEnabled: Bool {
        kind != .none && !host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port)
    }

    var displayEndpoint: String? {
        guard isEnabled else { return nil }
        return "\(kind.rawValue)://\(host):\(port)"
    }
}

struct BrowserCompartment: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var colorHex: String
    var isEphemeral: Bool
    var proxy: CompartmentProxyConfig = CompartmentProxyConfig()
    var allowlistHosts: [String] = []
    var downloadCount: Int = 0

    var badgeColor: Color {
        switch colorHex {
        case "blue": return PinePocketTheme.accent
        case "green": return PinePocketTheme.statusOK
        case "amber": return PinePocketTheme.statusWarn
        case "red": return PinePocketTheme.statusDanger
        default: return PinePocketTheme.accent
        }
    }

    static func defaults() -> [BrowserCompartment] {
        [
            BrowserCompartment(
                id: UUID(uuidString: "11111111-2222-3333-4444-555555555501") ?? UUID(),
                name: "Hàng ngày",
                colorHex: "blue",
                isEphemeral: false
            ),
            BrowserCompartment(
                id: UUID(uuidString: "11111111-2222-3333-4444-555555555502") ?? UUID(),
                name: "Nghiên cứu",
                colorHex: "green",
                isEphemeral: false
            ),
            BrowserCompartment(
                id: UUID(uuidString: "11111111-2222-3333-4444-555555555503") ?? UUID(),
                name: "Đốt ngay",
                colorHex: "amber",
                isEphemeral: true
            )
        ]
    }
}

struct BrowserTabModel: Identifiable, Equatable {
    let id: UUID
    let compartmentID: UUID
    var title: String
    var urlString: String
    var jsEnabled: Bool
    var antiFingerprintEnabled: Bool
    var isSuspended: Bool = false
    var blockedTrackerCount: Int = 0
    var strippedQueryParamCount: Int = 0
    var plainHTTPConfirmationURL: String?
    var airGappedBlockedHost: String?
}
