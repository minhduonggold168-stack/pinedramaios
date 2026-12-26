import Darwin
import Foundation
import UIKit

/// Monitors live process RAM footprint (`task_vm_info`) and `didReceiveMemoryWarningNotification`,
/// delegating arbitration decisions to Rust `pinepocket_memory_arbitrate` to keep iPhone 11 peak <= 1.8–2.0 GiB.
@MainActor
final class MemoryArbitrator: ObservableObject {
    @Published private(set) var currentRSSMiB: UInt32 = 0
    @Published private(set) var ceilingMiB: UInt32 = 1950
    @Published private(set) var severity: String = "normal"
    @Published private(set) var lastReasons: [String] = []
    @Published private(set) var recommendedVideoResolution: String = "1080p"
    @Published private(set) var recommendedClayMode: Bool = false
    @Published private(set) var memoryWarningCount: Int = 0

    var onSuspendBackgroundWebTabs: (() -> Void)?
    var onFlushLLMKVCache: (() -> Void)?
    var onUnloadLLMModel: (() -> Void)?

    private var warningObserver: NSObjectProtocol?
    private var pollTimer: Timer?
    private var lastActiveTask: String = "browser"
    private var lastOpenWebTabs: Int = 1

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
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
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
        currentRSSMiB = Self.readProcessFootprintMiB()
    }

    func arbitrate(activeTask: String, openWebTabs: Int, forceWarning: Bool = false) {
        lastActiveTask = activeTask
        lastOpenWebTabs = openWebTabs
        refreshFootprint()

        let snap = MemorySnapshotDTO(
            currentRssMib: currentRSSMiB,
            activeTask: activeTask,
            openWebTabs: UInt32(max(0, openWebTabs)),
            modelLoaded: PineLlamaBridge.shared().isModelLoaded,
            kvCacheActive: PineLlamaBridge.shared().isKVCacheActive,
            receivedMemoryWarning: forceWarning
        )

        guard let plan = try? PinePocketCoreBridge.shared.arbitrateMemory(snap) else {
            return
        }

        ceilingMiB = plan.ceilingMib
        severity = plan.severity
        lastReasons = plan.reasons
        recommendedVideoResolution = plan.recommendedVideoResolution
        recommendedClayMode = plan.recommended3dClayMode

        if plan.suspendBackgroundWebTabs || plan.releaseWebviewSnapshots {
            onSuspendBackgroundWebTabs?()
        }
        if plan.flushLlmKvCache {
            PineLlamaBridge.shared().flushKVCache()
            onFlushLLMKVCache?()
        }
        if plan.unloadLlmModel {
            PineLlamaBridge.shared().unloadModel()
            onUnloadLLMModel?()
        }
    }

    func handleMemoryWarning() {
        memoryWarningCount += 1
        arbitrate(activeTask: lastActiveTask, openWebTabs: lastOpenWebTabs, forceWarning: true)
    }

    private static func readProcessFootprintMiB() -> UInt32 {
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
