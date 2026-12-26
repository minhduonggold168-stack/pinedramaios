import Foundation
import SwiftUI

enum PinePocketTab: Int, Hashable {
    case browser = 0
    case brain = 1
    case studio = 2
    case vault = 3
    case models = 4
}

struct PendingAIHandoff: Identifiable {
    let id = UUID()
    let sourceURL: String
    let framedText: String
    let escapedTags: Int
}

struct StudioPresetCommand: Equatable {
    var preset: String = "voxel_day"
    var label: String?
    var aspect: String = "9:16"
    var resolution: String = "1080p"
    var trimStart: Double = 0
    var trimEnd: Double = 10
    var targetLUFS: Double = -14
    var subtitle: String = ""
    var stripMetadata: Bool = true
    var clayMode: Bool = false
    var revision: Int = 0
}

/// Central single-user state shared across all 5 tabs.
/// Keeps Threat Profile, SQLite Graph/Receipts, MemoryArbitrator, and cross-tab AI commands synchronized.
@MainActor
final class AppState: ObservableObject {
    private static let threatProfileKey = "pinepocket.v2.threat_profile"

    @Published var selectedTab: PinePocketTab = .browser
    @Published var threatProfile: ThreatProfileID {
        didSet {
            UserDefaults.standard.set(threatProfile.rawValue, forKey: Self.threatProfileKey)
            refreshOpsecPolicy()
        }
    }
    @Published private(set) var opsecPolicy: OpsecPolicyDTO?
    @Published private(set) var graphSnapshot: GraphSnapshotDTO?
    @Published private(set) var recentReceipts: [ReceiptDTO] = []
    @Published var pendingBrowserHandoff: PendingAIHandoff?
    @Published var studioCommand = StudioPresetCommand()
    @Published var activeCompartmentProxyEndpoint: String?
    @Published var dohOrDotConfirmed: Bool = false
    @Published var remoteMCPEnabled: Bool = false
    @Published var biometricLockEnabled: Bool = true
    @Published var toastMessage: String?

    let memoryArbitrator = MemoryArbitrator()
    let storage = SandboxStorage.shared
    let core = PinePocketCoreBridge.shared

    init() {
        let savedRaw = UserDefaults.standard.string(forKey: Self.threatProfileKey) ?? ThreatProfileID.highPrivacy.rawValue
        self.threatProfile = ThreatProfileID(rawValue: savedRaw) ?? .highPrivacy
        self.dohOrDotConfirmed = UserDefaults.standard.bool(forKey: "pinepocket.v2.doh_confirmed")
        refreshOpsecPolicy()
        Task { [weak self] in
            await self?.reloadGraphSnapshotAsync()
        }
    }

    func setThreatProfile(_ profile: ThreatProfileID) {
        threatProfile = profile
        if profile == .airGapped {
            remoteMCPEnabled = false
        }
        _ = recordReceipt(
            toolName: "opsec_profile_switch",
            paramsJSON: "{\"threat_profile\":\"\(profile.rawValue)\"}",
            status: "success",
            exitCode: 0,
            artifactSha256: nil,
            summary: "Chuyển hồ sơ bảo vệ sang \(profile.labelVI)."
        )
        showToast("Đã bật hồ sơ: \(profile.labelVI)")
    }

    func setDohConfirmed(_ confirmed: Bool) {
        dohOrDotConfirmed = confirmed
        UserDefaults.standard.set(confirmed, forKey: "pinepocket.v2.doh_confirmed")
    }

    func refreshOpsecPolicy() {
        opsecPolicy = try? core.opsecPolicy(profile: threatProfile)
    }

    var allowEgress: Bool {
        threatProfile != .airGapped && (opsecPolicy?.allowEgress ?? true)
    }

    func reloadGraphSnapshot() {
        Task { [weak self] in
            await self?.reloadGraphSnapshotAsync()
        }
    }

    func reloadGraphSnapshotAsync() async {
        let dbPath = storage.graphDBURL.path
        let result = await Task.detached(priority: .utility) { () -> (GraphSnapshotDTO?, [ReceiptDTO]) in
            let coreBridge = PinePocketCoreBridge.shared
            if let snap = try? coreBridge.storeSnapshot(dbPath: dbPath) {
                return (snap, snap.receipts)
            }
            let list = (try? coreBridge.listReceipts(dbPath: dbPath, limit: 100)) ?? []
            return (nil, list)
        }.value
        if let snap = result.0 {
            graphSnapshot = snap
        }
        recentReceipts = result.1
    }

    @discardableResult
    func recordReceipt(
        toolName: String,
        paramsJSON: String,
        status: String,
        exitCode: Int32,
        artifactSha256: String?,
        summary: String
    ) -> ReceiptDTO? {
        let input = CreateReceiptInputDTO(
            toolName: toolName,
            paramsJson: paramsJSON,
            status: status,
            exitCode: exitCode,
            artifactSha256: artifactSha256,
            summary: summary
        )
        let saved = try? core.recordReceipt(dbPath: storage.graphDBURL.path, input: input)
        if saved != nil {
            reloadGraphSnapshot()
        }
        return saved
    }

    func registerAsset(
        id: String = "",
        kind: String,
        name: String,
        pathOrURI: String,
        compartmentID: String = "default",
        sha256: String? = nil,
        metadataJSON: String = "{}"
    ) {
        let node = AssetNodeDTO(
            id: id,
            kind: kind,
            name: name,
            pathOrUri: pathOrURI,
            compartmentId: compartmentID,
            sha256: sha256,
            metadataJson: metadataJSON,
            excludedFromBackup: true,
            createdAt: "",
            updatedAt: ""
        )
        _ = try? core.upsertAsset(dbPath: storage.graphDBURL.path, asset: node)
        reloadGraphSnapshot()
    }

    func recordExecutionStep(
        planID: String,
        stepIndex: Int32,
        intent: String,
        worker: String,
        status: String,
        durationMs: Int64,
        receiptID: String? = nil,
        errorCode: String? = nil
    ) {
        let step = ExecutionStepDTO(
            id: "",
            planId: planID,
            stepIndex: stepIndex,
            intent: intent,
            worker: worker,
            status: status,
            durationMs: durationMs,
            receiptId: receiptID,
            errorCode: errorCode,
            createdAt: "",
            updatedAt: ""
        )
        _ = try? core.recordStep(dbPath: storage.graphDBURL.path, step: step)
        reloadGraphSnapshot()
    }

    func sendBrowserContentToBrain(sourceURL: String, rawHTMLOrText: String) {
        let result = try? core.frameBrowserContent(sourceURL: sourceURL, rawHTMLOrText: rawHTMLOrText, maxChars: 3200)
        guard let result else {
            showToast("Không thể lọc nội dung trang web.")
            return
        }
        pendingBrowserHandoff = PendingAIHandoff(
            sourceURL: result.sourceUrl,
            framedText: result.framedText,
            escapedTags: result.escapedSpoofedTags
        )
        selectedTab = .brain
        showToast("Đã lọc & bọc an toàn trang web sang Tab AI.")
    }

    /// Routes validated JSON emitted by the router or local LLM directly to Studio 3D/Video, Vault/OPSEC, or Self-Healing.
    func applyAIActionJSON(_ rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let profileStr = obj["threat_profile"] as? String {
            let check = try? core.validateModelJSON(taskType: "opsec_config_json", content: rawJSON)
            if check?.valid == true, let targetProfile = ThreatProfileID(rawValue: profileStr) {
                setThreatProfile(targetProfile)
                if let strip = obj["strip_metadata"] as? Bool {
                    studioCommand.stripMetadata = strip
                    studioCommand.revision += 1
                }
                selectedTab = .vault
                return "Đã đồng bộ OPSEC sang \(targetProfile.labelVI) (Tab Vault)."
            }
        }

        var touchedStudio = false
        var summaryParts: [String] = []

        if let preset = obj["preset"] as? String {
            let task = (obj["pass"] as? String) == "patch" ? "3d_patch" : "3d_scene_json"
            let check = try? core.validateModelJSON(taskType: task, content: rawJSON)
            if check?.valid == true {
                studioCommand.preset = preset
                studioCommand.label = preset == "bodycam_diagram_navy"
                    ? "ILLUSTRATION — NOT ACTUAL FOOTAGE"
                    : (obj["label"] as? String)
                touchedStudio = true
                summaryParts.append("preset \(preset)")
            }
        }

        if let aspect = obj["aspect"] as? String, ["9:16", "16:9", "1:1"].contains(aspect) {
            if !touchedStudio {
                let check = try? core.validateModelJSON(taskType: "video_edit_preset", content: rawJSON)
                if check?.valid == true {
                    touchedStudio = true
                }
            }
            if touchedStudio {
                studioCommand.aspect = aspect
                summaryParts.append(aspect)
            }
        }

        if touchedStudio {
            if let res = obj["resolution"] as? String {
                let lower = res.lowercased()
                if ["720p", "1080p", "4k"].contains(lower) {
                    studioCommand.resolution = lower
                    summaryParts.append(lower)
                }
            }
            if let trim = obj["trim_s"] as? [Any], trim.count == 2,
               let startNum = trim[0] as? NSNumber,
               let endNum = trim[1] as? NSNumber {
                let startVal = max(0.0, startNum.doubleValue)
                let endVal = max(startVal + 1.0, endNum.doubleValue)
                studioCommand.trimStart = startVal
                studioCommand.trimEnd = endVal
                summaryParts.append(String(format: "%.0f-%.0fs", startVal, endVal))
            }
            if let audio = obj["audio"] as? [String: Any],
               let lufsNum = audio["target_lufs"] as? NSNumber {
                studioCommand.targetLUFS = min(-10.0, max(-24.0, lufsNum.doubleValue))
            }
            if let sub = obj["subtitle"] as? String {
                studioCommand.subtitle = sub
            }
            if let strip = obj["strip_metadata"] as? Bool {
                studioCommand.stripMetadata = strip
            }
            if let clay = obj["clay_mode"] as? Bool {
                studioCommand.clayMode = clay
            }
            studioCommand.revision += 1
            selectedTab = .studio
            let detail = summaryParts.isEmpty ? "cấu hình Studio" : summaryParts.joined(separator: " · ")
            return "Đã áp \(detail) sang Tab Studio."
        }

        if let healAction = obj["action"] as? String, ["retry", "switch_tool", "escalate"].contains(healAction) {
            if let nextParams = obj["next_params"] as? [String: Any] {
                if nextParams["clay_mode"] as? Bool == true {
                    studioCommand.clayMode = true
                    studioCommand.revision += 1
                }
                return "Đã nhận quyết định Self-Healing: \(healAction)."
            }
        }
        return nil
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self?.toastMessage == message {
                self?.toastMessage = nil
            }
        }
    }
}
