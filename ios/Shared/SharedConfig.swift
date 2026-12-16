import Foundation

enum SharedConfig {
    static let appGroupID = "group.com.pineshield.dns"
    static let tunnelBundleID = "com.pineshield.dns.tunnel"
    static let tunnelLocalizedDescription = "PineShield DNS Filter"
    static let maxLogEntries = 50
}

enum FilterMode: String, CaseIterable, Codable, Identifiable {
    case standard
    case strict

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard:
            return "Tiêu chuẩn (Khuyên dùng)"
        case .strict:
            return "Nghiêm ngặt"
        }
    }

    var summary: String {
        switch self {
        case .standard:
            return "Chặn SDK & máy chủ quảng cáo bên thứ 3, giữ nguyên phát video PineDrama."
        case .strict:
            return "Chặn thêm telemetry, SDK đo lường hành vi và crash tracker."
        }
    }
}

struct DNSLogEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let domain: String
    let blocked: Bool
    let matchedRule: String?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        domain: String,
        blocked: Bool,
        matchedRule: String?
    ) {
        self.id = id
        self.timestamp = timestamp
        self.domain = domain
        self.blocked = blocked
        self.matchedRule = matchedRule
    }
}

struct SharedStatsSnapshot: Equatable {
    let totalQueries: Int
    let blockedQueries: Int
    let recentLogs: [DNSLogEntry]
}

final class SharedStore: @unchecked Sendable {
    static let shared = SharedStore()

    private enum Keys {
        static let filterMode = "pineshield.filterMode"
        static let customAllowlist = "pineshield.customAllowlist"
        static let totalQueries = "pineshield.totalQueries"
        static let blockedQueries = "pineshield.blockedQueries"
        static let recentLogs = "pineshield.recentLogs"
    }

    private let lock = NSLock()
    private let defaults: UserDefaults

    init(suiteName: String = SharedConfig.appGroupID) {
        self.defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    var filterMode: FilterMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let raw = defaults.string(forKey: Keys.filterMode),
                  let mode = FilterMode(rawValue: raw) else {
                return .standard
            }
            return mode
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue.rawValue, forKey: Keys.filterMode)
        }
    }

    var customAllowlist: [String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.stringArray(forKey: Keys.customAllowlist) ?? []
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let cleaned = Array(Set(newValue.map(DomainMatcher.normalizeDomain).filter { !$0.isEmpty })).sorted()
            defaults.set(cleaned, forKey: Keys.customAllowlist)
        }
    }

    func recordQuery(domain: String, blocked: Bool, matchedRule: String?) {
        lock.lock()
        defer { lock.unlock() }

        let total = defaults.integer(forKey: Keys.totalQueries) + 1
        defaults.set(total, forKey: Keys.totalQueries)

        if blocked {
            let blk = defaults.integer(forKey: Keys.blockedQueries) + 1
            defaults.set(blk, forKey: Keys.blockedQueries)
        }

        var logs = loadLogsLocked()
        logs.insert(
            DNSLogEntry(domain: domain, blocked: blocked, matchedRule: matchedRule),
            at: 0
        )
        if logs.count > SharedConfig.maxLogEntries {
            logs = Array(logs.prefix(SharedConfig.maxLogEntries))
        }
        if let encoded = try? JSONEncoder().encode(logs) {
            defaults.set(encoded, forKey: Keys.recentLogs)
        }
    }

    func snapshot() -> SharedStatsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return SharedStatsSnapshot(
            totalQueries: defaults.integer(forKey: Keys.totalQueries),
            blockedQueries: defaults.integer(forKey: Keys.blockedQueries),
            recentLogs: loadLogsLocked()
        )
    }

    func resetStats() {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(0, forKey: Keys.totalQueries)
        defaults.set(0, forKey: Keys.blockedQueries)
        defaults.removeObject(forKey: Keys.recentLogs)
    }

    private func loadLogsLocked() -> [DNSLogEntry] {
        guard let data = defaults.data(forKey: Keys.recentLogs),
              let decoded = try? JSONDecoder().decode([DNSLogEntry].self, from: data) else {
            return []
        }
        return decoded
    }
}
