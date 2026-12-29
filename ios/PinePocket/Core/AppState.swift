import Foundation
import SwiftUI

enum PinePocketTab: Int, Hashable {
    case browser = 0
    case brain = 1
    case studio = 2
    case pc = 3
    case vault = 4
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
    var trimStart: Double = 0
    var trimEnd: Double = 10
    var targetLUFS: Double = -14
    var clayMode: Bool = false
    var revision: Int = 0
}

/// Central single-user state shared across all 5 tabs.
/// Keeps Threat Profile, SQLite Graph/Receipts, MemoryArbitrator, and cross-tab AI commands synchronized.
@MainActor
final class AppState: ObservableObject {
    private static let threatProfileKey = "pinepocket.v2.threat_profile"

    @Published var selectedTab: PinePocketTab = .browser {
        didSet {
            if selectedTab != .pc {
                previousNonPCTab = selectedTab
            }
        }
    }
    @Published var previousNonPCTab: PinePocketTab = .brain
    @Published var activeStudioSubtab: Int = 0 // 0 = Video, 1 = 3D
    @Published var selectedStudioVideoURL: URL?
    @Published var selectedStudio3DURL: URL?
    @Published var selectedStudioScenePreset: String = "voxel_day"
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
        let dbPath = storage.graphDBURL.path
        Task.detached(priority: .utility) { [weak self] in
            let saved = try? PinePocketCoreBridge.shared.recordReceipt(dbPath: dbPath, input: input)
            if saved != nil {
                await self?.reloadGraphSnapshotAsync()
            }
        }
        return nil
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
        let dbPath = storage.graphDBURL.path
        Task.detached(priority: .utility) { [weak self] in
            _ = try? PinePocketCoreBridge.shared.upsertAsset(dbPath: dbPath, asset: node)
            await self?.reloadGraphSnapshotAsync()
        }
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
        let dbPath = storage.graphDBURL.path
        Task.detached(priority: .utility) { [weak self] in
            _ = try? PinePocketCoreBridge.shared.recordStep(dbPath: dbPath, step: step)
            await self?.reloadGraphSnapshotAsync()
        }
    }

    func sendBrowserContentToBrain(sourceURL: String, rawHTMLOrText: String) {
        let result = try? core.frameBrowserContent(sourceURL: sourceURL, rawHTMLOrText: rawHTMLOrText, maxChars: 3200)
        guard let result else {
            showToast("Không thể đọc nội dung trang web.")
            return
        }
        pendingBrowserHandoff = PendingAIHandoff(
            sourceURL: result.sourceUrl,
            framedText: result.framedText,
            escapedTags: result.escapedSpoofedTags
        )
        selectedTab = .brain
        showToast("Đã đính kèm trang web vào Tab AI.")
    }

    func openStudioVideo(_ url: URL) {
        selectedStudioVideoURL = url
        activeStudioSubtab = 0
        selectedTab = .studio
    }

    func openStudio3D(_ url: URL?) {
        selectedStudio3DURL = url
        activeStudioSubtab = 1
        selectedTab = .studio
    }

    /// Routes validated JSON emitted by Gemma 3 1B directly to Studio 3D/Video, OPSEC, or Self-Healing.
    func applyAIActionJSON(_ rawJSON: String) -> String? {
        guard let data = rawJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let profileStr = obj["threat_profile"] as? String {
            let check = try? core.validateModelJSON(taskType: "opsec_config_json", content: rawJSON)
            if check?.valid == true, let targetProfile = ThreatProfileID(rawValue: profileStr) {
                setThreatProfile(targetProfile)
                return "Đã đồng bộ OPSEC sang \(targetProfile.labelVI)."
            }
        }

        if let preset = obj["preset"] as? String {
            let task = (obj["pass"] as? String) == "patch" ? "3d_patch" : "3d_scene_json"
            let check = try? core.validateModelJSON(taskType: task, content: rawJSON)
            if check?.valid == true {
                studioCommand.preset = preset
                studioCommand.label = preset == "bodycam_diagram_navy" ? "ILLUSTRATION — NOT ACTUAL FOOTAGE" : (obj["label"] as? String)
                studioCommand.revision += 1
                selectedStudioScenePreset = preset
                // Anti-Stub Law: never claim a 3D model was created until PineDesk PC returns a verified file.
                return nil
            }
        }

        if let aspect = obj["aspect"] as? String {
            let check = try? core.validateModelJSON(taskType: "video_edit_preset", content: rawJSON)
            if check?.valid == true {
                studioCommand.aspect = aspect
                if let trim = obj["trim_s"] as? [Double], trim.count == 2 {
                    studioCommand.trimStart = trim[0]
                    studioCommand.trimEnd = trim[1]
                }
                if let audio = obj["audio"] as? [String: Any], let lufs = audio["target_lufs"] as? Double {
                    studioCommand.targetLUFS = lufs
                }
                studioCommand.revision += 1
                // Anti-Stub Law: Studio has no manual editing UI; real edits execute on PineDesk PC.
                return nil
            }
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
