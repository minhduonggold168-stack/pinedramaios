import Foundation

/// Nhật ký chẩn đoán chỉ nằm trong bộ nhớ máy, mặc định TẮT và không gửi đi đâu.
final class DiagnosticLogger: @unchecked Sendable {
    static let shared = DiagnosticLogger()
    static let enabledKey = "pineplay.diagnostics.enabled"

    private let lock = NSLock()
    private var lines: [String] = []
    private let maxLines = 200

    private init() {}

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    func log(_ message: String) {
        guard isEnabled else { return }
        let stamp = Date().formatted(.iso8601)
        let line = "\(stamp) \(Self.redact(message))"
        lock.lock()
        defer { lock.unlock() }
        lines.append(line)
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    func exportText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.isEmpty ? "Nhật ký đang trống." : lines.joined(separator: "\n")
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        lines.removeAll()
    }

    /// Che phần truy vấn của đường dẫn, mã đăng nhập và địa chỉ email.
    static func redact(_ raw: String) -> String {
        let rules: [(String, String)] = [
            (#"(https?://[^\s?#]+)[?#]\S*"#, "$1?[đã ẩn]"),
            (#"(?i)\b(token|key|auth|authorization|cookie|sid|session|password)\b\s*[=:]\s*(bearer\s+)?\S+"#, "$1=[đã ẩn]"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[email đã ẩn]"),
        ]
        return rules.reduce(raw) { text, rule in
            text.replacingOccurrences(of: rule.0, with: rule.1, options: .regularExpression)
        }
    }
}
