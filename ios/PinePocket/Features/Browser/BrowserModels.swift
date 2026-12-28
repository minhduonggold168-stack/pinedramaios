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
                name: "Mặc định",
                colorHex: "blue",
                isEphemeral: false
            )
        ]
    }
}

struct BrowserBookmark: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var iconName: String

    init(id: UUID = UUID(), title: String, urlString: String, iconName: String = "globe") {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.iconName = iconName
    }

    static func defaults() -> [BrowserBookmark] {
        [
            BrowserBookmark(title: "Google", urlString: "https://www.google.com", iconName: "magnifyingglass"),
            BrowserBookmark(title: "YouTube", urlString: "https://m.youtube.com", iconName: "play.rectangle.fill"),
            BrowserBookmark(title: "Wikipedia", urlString: "https://vi.wikipedia.org", iconName: "book.fill"),
            BrowserBookmark(title: "GitHub", urlString: "https://github.com", iconName: "chevron.left.forwardslash.chevron.right")
        ]
    }
}

struct BrowserHistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var visitedAt: Date

    init(id: UUID = UUID(), title: String, urlString: String, visitedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
    }
}

struct PendingWebConfirmation: Identifiable, Equatable {
    let id = UUID()
    let action: String
    let targetLabel: String
    let urlString: String
    let riskCategory: String
    let detail: String
}

struct BrowserTabModel: Identifiable, Equatable {
    let id: UUID
    let compartmentID: UUID
    var title: String
    var urlString: String
    var jsEnabled: Bool = true
    var antiFingerprintEnabled: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var estimatedProgress: Double = 0
    var isSuspended: Bool = false
    var blockedTrackerCount: Int = 0
    var strippedQueryParamCount: Int = 0
    var plainHTTPConfirmationURL: String?
    var airGappedBlockedHost: String?
}
