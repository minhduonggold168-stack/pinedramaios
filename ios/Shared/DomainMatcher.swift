import Foundation

struct DomainMatchResult: Equatable {
    let domain: String
    let blocked: Bool
    let matchedRule: String?
}

enum DomainMatcher {
    static func normalizeDomain(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }

    static func evaluate(
        domain: String,
        mode: FilterMode,
        customAllowlist: Set<String> = []
    ) -> DomainMatchResult {
        let normalized = normalizeDomain(domain)
        guard !normalized.isEmpty else {
            return DomainMatchResult(domain: "", blocked: false, matchedRule: nil)
        }

        let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
        for index in labels.indices {
            let suffix = labels[index...].joined(separator: ".")
            if suffix.isEmpty {
                continue
            }
            if GeneratedRules.allowlist.contains(suffix) || customAllowlist.contains(suffix) {
                return DomainMatchResult(domain: normalized, blocked: false, matchedRule: suffix)
            }
            if GeneratedRules.blocklistStandard.contains(suffix) {
                return DomainMatchResult(domain: normalized, blocked: true, matchedRule: suffix)
            }
            if mode == .strict && GeneratedRules.blocklistStrict.contains(suffix) {
                return DomainMatchResult(domain: normalized, blocked: true, matchedRule: suffix)
            }
        }

        return DomainMatchResult(domain: normalized, blocked: false, matchedRule: nil)
    }
}
