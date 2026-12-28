import Foundation
import Photos

struct StudioMediaItem: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    let sizeBytes: Int64
    let modifiedAt: Date
}

/// Manages read-only preview lists for Studio (`Video` and `3D`) plus live background render progress.
/// All disk scanning runs off `@MainActor`.
@MainActor
final class StudioStore: ObservableObject {
    @Published var videos: [StudioMediaItem] = []
    @Published var models3D: [StudioMediaItem] = []
    @Published var audioSubtitles: [StudioMediaItem] = []
    @Published var jobs: [TaskJobProgress] = []
    @Published var saveStatusMessage: String?

    func refreshMediaAsync() {
        Task { [weak self] in
            let scanned = await Task.detached(priority: .userInitiated) {
                (
                    Self.scanDirectory(SandboxStorage.shared.exportsRoot, extensions: ["mp4", "mov", "m4v"]),
                    Self.scanDirectory(SandboxStorage.shared.models3DRoot, extensions: ["usdz", "glb", "gltf", "scn", "obj"]),
                    Self.scanDirectory(SandboxStorage.shared.audioSubtitlesRoot, extensions: ["mp3", "m4a", "wav", "aac", "srt", "vtt"])
                )
            }.value
            guard let self else { return }
            self.videos = scanned.0
            self.models3D = scanned.1
            self.audioSubtitles = scanned.2
        }
    }

    func upsertJob(_ job: TaskJobProgress) {
        if let idx = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[idx] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }

    func saveVideoToPhotos(url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor [weak self] in
                    self?.saveStatusMessage = "Vui lòng cấp quyền Ảnh để tải video về máy."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor [weak self] in
                    if success {
                        self?.saveStatusMessage = "Đã lưu video vào Thư viện ảnh."
                    } else {
                        self?.saveStatusMessage = error?.localizedDescription ?? "Không lưu được video."
                    }
                }
            }
        }
    }

    func deleteItem(at url: URL) {
        Task { [weak self] in
            await Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: url)
            }.value
            self?.refreshMediaAsync()
        }
    }

    nonisolated private static func scanDirectory(_ dir: URL, extensions: [String]) -> [StudioMediaItem] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let extSet = Set(extensions.map { $0.lowercased() })
        return files
            .filter { extSet.contains($0.pathExtension.lowercased()) }
            .map { url in
                let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                return StudioMediaItem(
                    id: url.path,
                    url: url,
                    name: url.lastPathComponent,
                    sizeBytes: Int64(vals?.fileSize ?? 0),
                    modifiedAt: vals?.contentModificationDate ?? .distantPast
                )
            }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }
}
