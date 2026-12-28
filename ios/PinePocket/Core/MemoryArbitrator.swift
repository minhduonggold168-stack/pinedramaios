import Darwin
import Foundation
import UIKit

/// Monitors live process RAM footprint (`task_vm_info.phys_footprint`) and `didReceiveMemoryWarningNotification`,
/// delegating arbitration decisions to Rust `pinepocket_memory_arbitrate`.
/// Enforces `num_ctx = 1024` and automatic Q4 -> Q3 fallback on <= 4 GB RAM devices (iPhone 11).
@MainActor
final class MemoryArbitrator: ObservableObject {
    @Published private(set) var currentRSSMiB: UInt32 = 0
    @Published private(set) var warningThresholdMiB: UInt32 = MemoryArbitrator.isLowRAMDevice ? 1250 : 1450
    @Published private(set) var ceilingMiB: UInt32 = MemoryArbitrator.isLowRAMDevice ? 1450 : 1950
    @Published private(set) var isAboveSafeWarningThreshold: Bool = false
    @Published private(set) var severity: String = "normal"
    @Published private(set) var lastReasons: [String] = []
    @Published private(set) var recommendedVideoResolution: String = "1080p"
    @Published private(set) var recommendedClayMode: Bool = false
    @Published private(set) var memoryWarningCount: Int = 0

    nonisolated static var physicalMemoryGiB: Double {
        Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
    }

    nonisolated static var isLowRAMDevice: Bool {
        ProcessInfo.processInfo.physicalMemory <= 4_500_000_000
    }

    nonisolated static var safeContextLimit: Int {
        isLowRAMDevice ? 1024 : 2048
    }

    var isModelLoadedProvider: (() -> Bool)?
    var isKVCacheActiveProvider: (() -> Bool)?
    var isQ4ModelActiveProvider: (() -> Bool)?
    var onSuspendBackgroundWebTabs: (() -> Void)?
    var onFlushLLMKVCache: (() -> Void)?
    var onUnloadLLMModel: (() -> Void)?
    var onAutoFallbackFromQ4: (() -> Void)?

    private var warningObserver: NSObjectProtocol?
    private var pollTask: Task<Void, Never>?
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
        pollTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if Task.isCancelled { break }
                let latest = Self.readProcessFootprintMiB()
                await MainActor.run { [weak self] in
                    self?.applySampledFootprint(latest)
                }
            }
        }
    }

    deinit {
        pollTask?.cancel()
        if let observer = warningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func refreshFootprint() {
        let latest = Self.readProcessFootprintMiB()
        applySampledFootprint(latest)
    }

    private func applySampledFootprint(_ latest: UInt32) {
        if latest != currentRSSMiB {
            currentRSSMiB = latest
        }
        let above = latest >= warningThresholdMiB
        if above != isAboveSafeWarningThreshold {
            isAboveSafeWarningThreshold = above
        }
        if Self.isLowRAMDevice && latest >= ceilingMiB {
            if (isQ4ModelActiveProvider?() ?? false) {
                onAutoFallbackFromQ4?()
            } else if (isModelLoadedProvider?() ?? false) {
                onUnloadLLMModel?()
            } else if (isKVCacheActiveProvider?() ?? false) {
                onFlushLLMKVCache?()
            }
        }
    }

    func arbitrate(activeTask: String, openWebTabs: Int, forceWarning: Bool = false) {
        lastActiveTask = activeTask
        lastOpenWebTabs = openWebTabs
        refreshFootprint()

        let modelLoaded = isModelLoadedProvider?() ?? false
        let kvActive = isKVCacheActiveProvider?() ?? false

        let snap = MemorySnapshotDTO(
            currentRssMib: currentRSSMiB,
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

        if currentRSSMiB >= warningThresholdMiB {
            isAboveSafeWarningThreshold = true
            if nextSeverity == "normal" {
                nextSeverity = "elevated"
            }
            nextClayMode = true
            nextReasons.append("RAM đạt \(currentRSSMiB) MiB (ngưỡng cảnh báo Free Apple ID \(warningThresholdMiB) MiB).")
            if kvActive {
                shouldFlushKV = true
            }
            let now = Date()
            if forceWarning || lastWarningLogAt == nil || now.timeIntervalSince(lastWarningLogAt ?? .distantPast) >= 30.0 {
                lastWarningLogAt = now
                BrainLogger.shared.log(
                    event: "ram_warning",
                    detail: "task=\(activeTask) rss=\(currentRSSMiB)MiB threshold=\(warningThresholdMiB)MiB",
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
            if isQ4ModelActiveProvider?() ?? false {
                onAutoFallbackFromQ4?()
            } else {
                onUnloadLLMModel?()
            }
        }
    }

    func handleMemoryWarning() {
        memoryWarningCount += 1
        refreshFootprint()
        BrainLogger.shared.log(
            event: "ios_memory_warning",
            detail: "count=\(memoryWarningCount)",
            rssMiB: currentRSSMiB
        )
        arbitrate(activeTask: lastActiveTask, openWebTabs: lastOpenWebTabs, forceWarning: true)
    }

    nonisolated static func readProcessFootprintMiB() -> UInt32 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        let mib = info.phys_footprint / (1024 * 1024)
        return UInt32(min(mib, UInt64(UInt32.max)))
    }
}
