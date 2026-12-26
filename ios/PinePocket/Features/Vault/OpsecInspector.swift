import Darwin
import Foundation

/// Read-only OPSEC Hygiene Inspector using public POSIX `getifaddrs()` to detect active
/// WireGuard / VPN `utun*` interfaces. Never inspects private APIs or sends telemetry.
enum OpsecInspector {
    static func activeUtunInterfaces() -> [String] {
        var found = Set<String>()
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            if isUp && name.hasPrefix("utun") {
                if let addr = current.pointee.ifa_addr {
                    let family = addr.pointee.sa_family
                    if family == sa_family_t(AF_INET) || family == sa_family_t(AF_INET6) {
                        found.insert(name)
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return found.sorted()
    }

    @MainActor
    static func evaluate(appState: AppState) -> OpsecHygieneReportDTO? {
        let snap = DeviceHygieneSnapshotDTO(
            threatProfile: appState.threatProfile.rawValue,
            activeUtunInterfaces: activeUtunInterfaces(),
            compartmentProxyConfigured: appState.activeCompartmentProxyEndpoint != nil,
            compartmentProxyEndpoint: appState.activeCompartmentProxyEndpoint,
            dohOrDotConfirmed: appState.dohOrDotConfirmed,
            vaultExcludedFromBackup: SandboxStorage.shared.allProtectedExcluded,
            biometricLockEnabled: appState.biometricLockEnabled,
            remoteMcpEnabled: appState.remoteMCPEnabled
        )
        return try? PinePocketCoreBridge.shared.evaluateHygiene(snap)
    }
}
