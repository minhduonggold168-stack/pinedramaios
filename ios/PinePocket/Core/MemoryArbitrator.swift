import Darwin
import Foundation
import UIKit

struct MemoryArbitrationOutcome: Equatable {
    let didUnloadLLM: Bool
    let didFlushKV: Bool
    let footprintMiB: UInt32
    let availableMiB: UInt32
    let reason: String?
}

/// Monitors live process memory (`phys_footprint` + `os_proc_available_memory`) and
/// `didReceiveMemoryWarningNotification`. Releases auxiliary memory (background WebViews,
/// URLCache, stream/UI buffers) and flushes KV-cache BEFORE touching the loaded LLM so
/// continuous chat turns on iPhone 11 (4 GB RAM) never thrash into unload loops.
@MainActor
final class MemoryArbitrator: ObservableObject {
    @Published private(set) var currentRSSMiB: UInt32 = 0
    @Published private(set) var availableMemoryMiB: UInt32 = 0
    @Published private(set) var warningThresholdMiB: UInt32 = MemoryArbitrator.isLowRAMDevice ? 1400 : 1650
    @Published private(set) var ceilingMiB: UInt32 = MemoryArbitrator.isLowRAMDevice ? 1750 : 1950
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
    var onReleaseAuxiliaryMemory: (() -> Void)?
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
                let latestFP = Self.readProcessFootprintMiB()
                let latestAvail = Self.readAvailableMemoryMiB()
                await MainActor.run { [weak self] in
                    self?.applySampledFootprint(latestFP, available: latestAvail)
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
        applySampledFootprint(Self.readProcessFootprintMiB(), available: Self.readAvailableMemoryMiB())
    }

    private func applySampledFootprint(_ latest: UInt32, available: UInt32) {
        if latest != currentRSSMiB {
            currentRSSMiB = latest
        }
        if available != availableMemoryMiB {
            availableMemoryMiB = available
        }
        let isLowHeadroom = (available > 0 && available < 280) || (available == 0 && latest >= warningThresholdMiB)
        if isLowHeadroom != isAboveSafeWarningThreshold {
            isAboveSafeWarningThreshold = isLowHeadroom
        }

        // Only act automatically on critical headroom; release auxiliary caches first.
        let isCritical = Self.isLowRAMDevice && ((available > 0 && available < 150) || (available == 0 && latest >= ceilingMiB))
        if isCritical {
            releaseAuxiliaryCaches()
            if (isKVCacheActiveProvider?() ?? false) {
                onFlushLLMKVCache?()
            }
            if (isQ4ModelActiveProvider?() ?? false) {
                onAutoFallbackFromQ4?()
            } else if (isModelLoadedProvider?() ?? false) && ((available > 0 && available < 120) || (available == 0 && latest >= ceilingMiB)) {
                onUnloadLLMModel?()
            }
        }
    }

    private func releaseAuxiliaryCaches() {
        URLCache.shared.removeAllCachedResponses()
        onSuspendBackgroundWebTabs?()
        onReleaseAuxiliaryMemory?()
    }

    @discardableResult
    func arbitrate(activeTask: String, openWebTabs: Int, forceWarning: Bool = false) -> MemoryArbitrationOutcome {
        lastActiveTask = activeTask
        lastOpenWebTabs = openWebTabs
        refreshFootprint()

        let modelLoaded = isModelLoadedProvider?() ?? false
        let kvActive = isKVCacheActiveProvider?() ?? false
        let avail = availableMemoryMiB
        let fp = currentRSSMiB

        let snap = MemorySnapshotDTO(
            currentRssMib: fp,
            activeTask: activeTask,
            openWebTabs: UInt32(max(0, openWebTabs)),
            modelLoaded: modelLoaded,
            kvCacheActive: kvActive,
            receivedMemoryWarning: forceWarning
        )

        let plan = try? PinePocketCoreBridge.shared.arbitrateMemory(snap)
        var nextSeverity = plan?.severity ?? "normal"
        var nextReasons = plan?.reasons ?? []
        var nextClayMode = plan?.recommended3dClayMode ?? false

        // Step 1: Always reclaim auxiliary caches (WebViews, URLCache, UI/stream buffers) first when AI/Studio runs.
        if activeTask == "local_ai" || activeTask == "studio_3d" || (plan?.suspendBackgroundWebTabs ?? false) || (plan?.releaseWebviewSnapshots ?? false) || forceWarning {
            releaseAuxiliaryCaches()
        }

        // Step 2: Decide KV-cache flush & LLM unload strictly using real `os_proc_available_memory()` headroom.
        // Never unload a working LLM during `local_ai` when sufficient headroom remains (>= 200 MiB).
        let hasSafeHeadroom = (avail > 0 && avail >= 200) || (avail == 0 && fp < ceilingMiB)
        var shouldFlushKV = false
        var shouldUnloadLLM = false
        var unloadReason: String?

        if (avail > 0 && avail < 300) || (avail == 0 && fp >= warningThresholdMiB) || forceWarning {
            nextSeverity = "elevated"
            nextClayMode = true
            shouldFlushKV = kvActive
            nextReasons.append("Áp lực bộ nhớ (phys_footprint=\(fp) MiB, còn trống=\(avail) MiB).")
            let now = Date()
            if forceWarning || lastWarningLogAt == nil || now.timeIntervalSince(lastWarningLogAt ?? .distantPast) >= 30.0 {
                lastWarningLogAt = now
                BrainLogger.shared.log(
                    event: "ram_pressure",
                    detail: "task=\(activeTask) avail=\(avail)MiB",
                    rssMiB: fp
                )
            }
        }

        let needsCriticalUnload: Bool
        if activeTask == "local_ai" {
            needsCriticalUnload = !hasSafeHeadroom && (
                (avail > 0 && avail < 140)
                || (forceWarning && avail > 0 && avail < 180)
                || (avail == 0 && fp >= ceilingMiB)
            )
        } else {
            needsCriticalUnload = (plan?.unloadLlmModel ?? false) && !hasSafeHeadroom
        }

        if needsCriticalUnload && modelLoaded {
            shouldUnloadLLM = true
            unloadReason = "RAM sát giới hạn hệ thống (phys_footprint=\(fp) MiB, còn trống=\(avail) MiB) — đã giải phóng phụ trợ & dỡ mô hình để tránh sập app."
            nextSeverity = "critical"
        }

        ceilingMiB = Self.isLowRAMDevice ? 1750 : (plan?.ceilingMib ?? 1950)
        severity = nextSeverity
        lastReasons = nextReasons
        recommendedVideoResolution = plan?.recommendedVideoResolution ?? "1080p"
        recommendedClayMode = nextClayMode

        var didFlushKV = false
        if shouldFlushKV && !shouldUnloadLLM {
            onFlushLLMKVCache?()
            didFlushKV = true
        }

        var didUnloadLLM = false
        if shouldUnloadLLM {
            if isQ4ModelActiveProvider?() ?? false {
                onAutoFallbackFromQ4?()
            } else {
                onUnloadLLMModel?()
            }
            didUnloadLLM = true
        }

        return MemoryArbitrationOutcome(
            didUnloadLLM: didUnloadLLM,
            didFlushKV: didFlushKV,
            footprintMiB: fp,
            availableMiB: avail,
            reason: unloadReason
        )
    }

    func handleMemoryWarning() {
        memoryWarningCount += 1
        refreshFootprint()
        BrainLogger.shared.log(
            event: "ios_memory_warning",
            detail: "count=\(memoryWarningCount) avail=\(availableMemoryMiB)MiB",
            rssMiB: currentRSSMiB
        )
        _ = arbitrate(activeTask: lastActiveTask, openWebTabs: lastOpenWebTabs, forceWarning: true)
    }

    nonisolated static func readAvailableMemoryMiB() -> UInt32 {
        let avail = PineLlamaBridge.availableMemoryMiB()
        return UInt32(min(avail, UInt64(UInt32.max)))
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
