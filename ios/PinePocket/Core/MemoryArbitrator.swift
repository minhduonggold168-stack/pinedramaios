import Darwin
import Foundation
import UIKit

/// Monitors live process RAM footprint (`task_vm_info`) and `didReceiveMemoryWarningNotification`,
/// delegating arbitration decisions to Rust `pinepocket_memory_arbitrate` to keep iPhone 11 peak <= 1.8–2.0 GiB.
/// Never touches the llama bridge directly so startup and tab switches stay completely lazy.
@MainActor
final class MemoryArbitrator: ObservableObject {
    @Published private(set) var currentRSSMiB: UInt32 = 0
    @Published private(set) var currentPhysFootprintMiB: UInt32 = 0
    @Published private(set) var currentResidentMiB: UInt32 = 0
    @Published private(set) var warningThresholdMiB: UInt32 = 1350
    @Published private(set) var ceilingMiB: UInt32 = 1950
    @Published private(set) var isAboveSafeWarningThreshold: Bool = false
    @Published private(set) var severity: String = "normal"
    @Published private(set) var lastReasons: [String] = []
    @Published private(set) var recommendedVideoResolution: String = "1080p"
    @Published private(set) var recommendedClayMode: Bool = false
    @Published private(set) var memoryWarningCount: Int = 0

    var isModelLoadedProvider: (() -> Bool)?
    var isKVCacheActiveProvider: (() -> Bool)?
    var onSuspendBackgroundWebTabs: (() -> Void)?
    var onFlushLLMKVCache: (() -> Void)?
    var onUnloadLLMModel: (() -> Void)?

    private var warningObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var lastActiveTask: String = "browser"
    private var lastOpenWebTabs: Int = 1
    private var lastWarningLogAt: Date?

    init() {
        refreshFootprint()
        warningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFootprint()
            }
        }
    }

    deinit {
        pollTimer?.invalidate()
        if let observer = warningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func refreshFootprint() {
        let metrics = Self.readProcessMemoryMetrics()
        if metrics.physFootprintMiB != currentPhysFootprintMiB {
            currentPhysFootprintMiB = metrics.physFootprintMiB
        }
        if metrics.residentMiB != currentResidentMiB {
            currentResidentMiB = metrics.residentMiB
        }
        let displayed = max(metrics.physFootprintMiB, metrics.residentMiB)
        if displayed != currentRSSMiB {
            currentRSSMiB = displayed
        }
        let above = metrics.physFootprintMiB >= warningThresholdMiB || metrics.residentMiB >= 1750
        if above != isAboveSafeWarningThreshold {
            isAboveSafeWarningThreshold = above
        }
    }

    func arbitrate(activeTask: String, openWebTabs: Int, forceWarning: Bool = false) {
        lastActiveTask = activeTask
        lastOpenWebTabs = openWebTabs
        refreshFootprint()

        let modelLoaded = isModelLoadedProvider?() ?? false
        let kvActive = isKVCacheActiveProvider?() ?? false
        let arbitrationMiB = currentResidentMiB >= 1850
            ? currentResidentMiB
            : currentPhysFootprintMiB

        let snap = MemorySnapshotDTO(
            currentRssMib: arbitrationMiB,
            activeTask: activeTask,
            openWebTabs: UInt32(max(0, openWebTabs)),
            modelLoaded: modelLoaded,
            kvCacheActive: kvActive,
            receivedMemoryWarning: forceWarning
        )

        guard let plan = try? PinePocketCoreBridge.shared.arbitrateMemory(snap) else {
            return
        }

        var nextSeverity = plan.severity
        var nextReasons = plan.reasons
        var nextClayMode = plan.recommended3dClayMode
        var shouldFlushKV = plan.flushLlmKvCache && (kvActive || modelLoaded)

        if currentPhysFootprintMiB >= warningThresholdMiB || currentResidentMiB >= 1750 {
            isAboveSafeWarningThreshold = true
            if nextSeverity == "normal" {
                nextSeverity = "elevated"
            }
            nextClayMode = true
            nextReasons.append("RAM phys=\(currentPhysFootprintMiB) MiB / rss=\(currentResidentMiB) MiB (ngưỡng cảnh báo Free Apple ID \(warningThresholdMiB) MiB).")
            if kvActive {
                shouldFlushKV = true
            }
            let now = Date()
            if forceWarning || lastWarningLogAt == nil || now.timeIntervalSince(lastWarningLogAt ?? .distantPast) >= 30.0 {
                lastWarningLogAt = now
                BrainLogger.shared.log(
                    event: "ram_warning",
                    detail: "task=\(activeTask) phys=\(currentPhysFootprintMiB)MiB rss=\(currentResidentMiB)MiB threshold=\(warningThresholdMiB)MiB",
                    rssMiB: currentRSSMiB
                )
            }
        }

        ceilingMiB = plan.ceilingMib
        severity = nextSeverity
        lastReasons = nextReasons
        recommendedVideoResolution = plan.recommendedVideoResolution
        recommendedClayMode = nextClayMode

        if plan.suspendBackgroundWebTabs || plan.releaseWebviewSnapshots {
            onSuspendBackgroundWebTabs?()
        }
        if shouldFlushKV {
            onFlushLLMKVCache?()
        }
        if plan.unloadLlmModel && modelLoaded {
            onUnloadLLMModel?()
        }
    }

    func handleMemoryWarning() {
        memoryWarningCount += 1
        refreshFootprint()
        BrainLogger.shared.log(
            event: "ios_memory_warning",
            detail: "count=\(memoryWarningCount) phys=\(currentPhysFootprintMiB)MiB rss=\(currentResidentMiB)MiB",
            rssMiB: currentRSSMiB
        )
        arbitrate(activeTask: lastActiveTask, openWebTabs: lastOpenWebTabs, forceWarning: true)
    }

    nonisolated static func readProcessMemoryMetrics() -> (physFootprintMiB: UInt32, residentMiB: UInt32) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return (0, 0) }
        let phys = info.phys_footprint / (1024 * 1024)
        let res = info.resident_size / (1024 * 1024)
        return (
            UInt32(min(phys, UInt64(UInt32.max))),
            UInt32(min(res, UInt64(UInt32.max)))
        )
    }

    nonisolated static func readProcessFootprintMiB() -> UInt32 {
        readProcessMemoryMetrics().physFootprintMiB
    }
}
