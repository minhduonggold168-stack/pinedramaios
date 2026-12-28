import Foundation
import LocalAuthentication

struct VaultRecord: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var linkedCompartmentID: String?
    var lockedWithBiometrics: Bool
    var itemCount: Int
}

/// Manages isolated local Vaults locked by Face ID / Passcode (`LocalAuthentication`)
/// with `isExcludedFromBackup = true` and automatic lock on backgrounding.
@MainActor
final class VaultManager: ObservableObject {
    private static let vaultsKey = "pinepocket.v2.vaults"

    @Published var vaults: [VaultRecord] = []
    @Published var isUnlocked: Bool = false
    @Published var authError: String?

    init() {
        if let raw = UserDefaults.standard.data(forKey: Self.vaultsKey),
           let decoded = try? JSONDecoder().decode([VaultRecord].self, from: raw),
           !decoded.isEmpty {
            vaults = decoded
        } else {
            vaults = [
                VaultRecord(id: "personal", name: "Cá nhân", linkedCompartmentID: nil, lockedWithBiometrics: true, itemCount: 0),
                VaultRecord(id: "research", name: "Nghiên cứu", linkedCompartmentID: "11111111-2222-3333-4444-555555555502", lockedWithBiometrics: true, itemCount: 0)
            ]
        }
        for v in vaults {
            _ = SandboxStorage.shared.vaultDirectory(id: v.id)
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(vaults) {
            UserDefaults.standard.set(data, forKey: Self.vaultsKey)
        }
    }

    func createVault(name: String, lockWithBiometrics: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let id = "vault_\(UUID().uuidString.prefix(8).lowercased())"
        let record = VaultRecord(id: id, name: trimmed, linkedCompartmentID: nil, lockedWithBiometrics: lockWithBiometrics, itemCount: 0)
        vaults.append(record)
        _ = SandboxStorage.shared.vaultDirectory(id: id)
        save()
    }

    func lockAll() {
        isUnlocked = false
    }

    func authenticateToUnlock() async {
        let context = LAContext()
        context.localizedCancelTitle = "Hủy"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            authError = error?.localizedDescription ?? "Thiết bị chưa bật Face ID hoặc mã khóa."
            return
        }
        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Mở khóa Kho dữ liệu riêng tư PineRing"
            )
            isUnlocked = ok
            authError = ok ? nil : "Xác thực không thành công."
        } catch {
            isUnlocked = false
            authError = error.localizedDescription
        }
    }
}
