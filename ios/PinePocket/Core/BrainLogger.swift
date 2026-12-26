import Foundation

/// Lightweight, thread-safe local diagnostic logger for AI load/inference milestones and RAM pressure.
/// Stored strictly inside `Library/Application Support/PinePocket/logs/brain.log` (`isExcludedFromBackup = true`).
final class BrainLogger: @unchecked Sendable {
    static let shared = BrainLogger()

    private let queue = DispatchQueue(label: "com.pinepocket.brain.logger", qos: .utility)
    private let maxStoredLines = 200
    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private init() {}

    func log(event: String, detail: String = "", rssMiB: UInt32? = nil) {
        let capturedRSS = rssMiB ?? MemoryArbitrator.readProcessFootprintMiB()
        let timestamp = Date()
        queue.async {
            let logURL = SandboxStorage.shared.brainLogURL
            let dirURL = SandboxStorage.shared.logsRoot
            let fm = FileManager.default
            if !fm.fileExists(atPath: dirURL.path) {
                try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
                SandboxStorage.shared.markExcludedFromBackup(dirURL)
            }

            let timeText = self.formatter.string(from: timestamp)
            let line: String
            if detail.isEmpty {
                line = "[\(timeText)] [RSS:\(capturedRSS)MiB] \(event)"
            } else {
                line = "[\(timeText)] [RSS:\(capturedRSS)MiB] \(event) | \(detail)"
            }

            var lines: [String] = []
            if let existing = try? String(contentsOf: logURL, encoding: .utf8), !existing.isEmpty {
                lines = existing
                    .components(separatedBy: .newlines)
                    .filter { !$0.isEmpty }
            }
            lines.append(line)
            if lines.count > self.maxStoredLines {
                lines = Array(lines.suffix(self.maxStoredLines))
            }
            let payload = lines.joined(separator: "\n") + "\n"
            try? payload.write(to: logURL, atomically: true, encoding: .utf8)
            SandboxStorage.shared.markExcludedFromBackup(logURL)
        }
    }

    func readRecent(maxLines: Int = 80) async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                let logURL = SandboxStorage.shared.brainLogURL
                guard let content = try? String(contentsOf: logURL, encoding: .utf8),
                      !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continuation.resume(returning: "Chưa có log trong brain.log.")
                    return
                }
                let lines = content
                    .components(separatedBy: .newlines)
                    .filter { !$0.isEmpty }
                let slice = lines.suffix(max(1, maxLines))
                continuation.resume(returning: slice.joined(separator: "\n"))
            }
        }
    }

    func clear() async {
        await withCheckedContinuation { continuation in
            queue.async {
                let logURL = SandboxStorage.shared.brainLogURL
                try? FileManager.default.removeItem(at: logURL)
                continuation.resume()
            }
        }
    }
}
