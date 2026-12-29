import AVKit
import ModelIO
import QuickLook
import SceneKit
import SceneKit.ModelIO
import SwiftUI

/// Pure preview Studio tab with exactly 2 subtabs: `Video` and `3D`.
/// All manual editing sliders/controls have been removed; AI + PineDesk PC handle editing & rendering.
struct StudioView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var studioStore: StudioStore
    var isActive: Bool = true

    @State private var player: AVPlayer?
    @State private var activeVideoURL: URL?
    @State private var active3DURL: URL?
    @State private var cameraResetToken = 0
    @State private var quickLookURL: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("", selection: $appState.activeStudioSubtab) {
                    Text("Video").tag(0)
                    Text("3D").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.top, 8)

                if appState.activeStudioSubtab == 0 {
                    videoPreviewTab
                } else {
                    model3DPreviewTab
                }
            }
            .background(PinePocketTheme.geminiCanvas.ignoresSafeArea())
            .navigationTitle("Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        studioStore.refreshMediaAsync()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(PinePocketTheme.primaryText)
                    }
                    .accessibilityLabel("Tải lại tệp thật")
                }
            }
            .onAppear {
                studioStore.refreshMediaAsync()
                syncIncomingSelections()
            }
            .onChange(of: appState.selectedStudioVideoURL) { _, newURL in
                if let newURL {
                    loadVideo(newURL)
                }
            }
            .onChange(of: appState.selectedStudio3DURL) { _, newURL in
                active3DURL = newURL
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    player?.pause()
                }
            }
            .sheet(item: Binding(
                get: { quickLookURL.map { QuickLookWrapper(url: $0) } },
                set: { quickLookURL = $0?.url }
            )) { wrapper in
                QuickLookPreviewController(url: wrapper.url)
                    .ignoresSafeArea()
            }
            .alert("Studio", isPresented: Binding(
                get: { studioStore.saveStatusMessage != nil },
                set: { if !$0 { studioStore.saveStatusMessage = nil } }
            )) {
                Button("Đóng", role: .cancel) { studioStore.saveStatusMessage = nil }
            } message: {
                Text(studioStore.saveStatusMessage ?? "")
            }
        }
    }

    private var videoPreviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let player, let currentURL = activeVideoURL {
                    VideoPlayer(player: player)
                        .frame(height: 290)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.7))

                    HStack(spacing: 10) {
                        Button {
                            studioStore.saveVideoToPhotos(url: currentURL)
                        } label: {
                            Label("Tải về", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PinePocketTheme.geminiAccent)

                        ShareLink(item: currentURL) {
                            Label("Chia sẻ", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "play.rectangle")
                            .font(.system(size: 40))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        Text("Chưa có video thành phẩm")
                            .font(.headline)
                            .foregroundStyle(PinePocketTheme.primaryText)
                        Text("Giao nhiệm vụ trong Tab AI để PineDesk PC dựng và trả video về đây.")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                let videoJobs = studioStore.jobs.filter { $0.jobType == "video_edit_job" }
                if !videoJobs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Trạng thái xử lý nền")
                            .font(.headline)
                            .foregroundStyle(PinePocketTheme.primaryText)

                        ForEach(videoJobs) { job in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(job.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(PinePocketTheme.primaryText)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(job.status == .completed ? "100%" : "\(job.percentInt)%")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(job.status == .completed ? PinePocketTheme.statusOK : PinePocketTheme.geminiAccent)
                                }
                                ProgressView(value: job.progress)
                                    .tint(job.status == .completed ? PinePocketTheme.statusOK : PinePocketTheme.geminiAccent)
                                if let note = job.note {
                                    Text(note).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText)
                                }
                            }
                            .padding(12)
                            .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }

                if !studioStore.videos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Video đã xuất")
                            .font(.headline)
                            .foregroundStyle(PinePocketTheme.primaryText)

                        ForEach(studioStore.videos) { item in
                            Button {
                                loadVideo(item.url)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: activeVideoURL == item.url ? "play.circle.fill" : "film")
                                        .font(.title3)
                                        .foregroundStyle(PinePocketTheme.geminiAccent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline)
                                            .foregroundStyle(PinePocketTheme.primaryText)
                                            .lineLimit(1)
                                        Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundStyle(PinePocketTheme.secondaryText)
                                    }
                                    Spacer()
                                    ShareLink(item: item.url) {
                                        Image(systemName: "square.and.arrow.up")
                                            .foregroundStyle(PinePocketTheme.secondaryText)
                                    }
                                }
                                .padding(12)
                                .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
        }
    }

    private var model3DPreviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let fileURL = active3DURL {
                    let status = Self.inspect3DFile(fileURL)
                    if status.canRenderInSceneKit {
                        Studio3DPreviewSurface(
                            fileURL: fileURL,
                            isActive: isActive && appState.activeStudioSubtab == 1,
                            cameraResetToken: cameraResetToken
                        )
                        .frame(height: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.7))

                        HStack(spacing: 10) {
                            Button {
                                cameraResetToken += 1
                            } label: {
                                Label("Đặt lại góc nhìn", systemImage: "arrow.counterclockwise")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)

                            if fileURL.pathExtension.lowercased() == "usdz" {
                                Button {
                                    quickLookURL = fileURL
                                } label: {
                                    Label("Xem lớn", systemImage: "arkit")
                                        .font(.subheadline.weight(.medium))
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }
                            ShareLink(item: fileURL) {
                                Image(systemName: "square.and.arrow.up")
                                    .frame(width: 40, height: 34)
                            }
                            .buttonStyle(.bordered)
                        }

                        Text("Dùng 1 ngón để xoay, 2 ngón để phóng to hoặc thu nhỏ mô hình 3D thật.")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 36))
                                .foregroundStyle(PinePocketTheme.statusWarn)
                            Text(status.title)
                                .font(.headline)
                                .foregroundStyle(PinePocketTheme.primaryText)
                            Text(status.message)
                                .font(.caption)
                                .foregroundStyle(PinePocketTheme.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                            ShareLink(item: fileURL) {
                                Label("Chia sẻ tệp gốc", systemImage: "square.and.arrow.up")
                                    .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 240)
                        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "cube.transparent")
                            .font(.system(size: 40))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        Text("Chưa có mô hình 3D thật")
                            .font(.headline)
                            .foregroundStyle(PinePocketTheme.primaryText)
                        Text("Giao nhiệm vụ dựng 3D trong Tab AI để PineDesk PC dựng bằng Blender/Sculta và gửi tệp .usdz về đây.")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 260)
                    .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if !studioStore.models3D.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Mô hình 3D đã tạo")
                            .font(.headline)
                            .foregroundStyle(PinePocketTheme.primaryText)

                        ForEach(studioStore.models3D) { item in
                            Button {
                                active3DURL = item.url
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: active3DURL == item.url ? "cube.fill" : "cube")
                                        .foregroundStyle(PinePocketTheme.geminiAccent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline)
                                            .foregroundStyle(PinePocketTheme.primaryText)
                                            .lineLimit(1)
                                        Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundStyle(PinePocketTheme.secondaryText)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 20)
        }
    }

    private func syncIncomingSelections() {
        if let incomingVideo = appState.selectedStudioVideoURL {
            loadVideo(incomingVideo)
        } else if activeVideoURL == nil, let first = studioStore.videos.first {
            loadVideo(first.url)
        }
        if let incoming3D = appState.selectedStudio3DURL {
            active3DURL = incoming3D
        }
    }

    private static func inspect3DFile(_ url: URL) -> (canRenderInSceneKit: Bool, title: String, message: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return (false, "Không tìm thấy tệp 3D", "Tệp \(url.lastPathComponent) không còn tồn tại trên máy.")
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else {
            return (false, "Tệp 3D rỗng (0 byte)", "Tệp \(url.lastPathComponent) không có dữ liệu hợp lệ.")
        }
        let ext = url.pathExtension.lowercased()
        if ext == "glb" || ext == "gltf" {
            return (
                false,
                "Cần chuyển đổi sang .usdz",
                "Tệp .\(ext) chưa được chuyển sang .usdz trên PineDesk PC — iOS SceneKit cần tệp .usdz để xem 3D thật."
            )
        }
        if ext == "usdz" || ext == "scn" || ext == "obj" {
            return (true, "", "")
        }
        return (false, "Định dạng chưa hỗ trợ", "SceneKit chưa hỗ trợ xem trực tiếp tệp .\(ext).")
    }

    private func loadVideo(_ url: URL) {
        if activeVideoURL == url, player != nil { return }
        activeVideoURL = url
        player?.pause()
        player = AVPlayer(url: url)
    }
}

private struct Studio3DPreviewSurface: UIViewRepresentable {
    let fileURL: URL
    let isActive: Bool
    let cameraResetToken: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(red: 0.055, green: 0.059, blue: 0.071, alpha: 1.0)
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        loadScene(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        uiView.isPlaying = isActive
        let key = "\(fileURL.path)#\(cameraResetToken)"
        if context.coordinator.lastKey != key {
            loadScene(into: uiView, coordinator: context.coordinator)
        }
    }

    private func loadScene(into view: SCNView, coordinator: Coordinator) {
        let key = "\(fileURL.path)#\(cameraResetToken)"
        coordinator.lastKey = key

        let ext = fileURL.pathExtension.lowercased()
        if ext == "usdz" || ext == "scn" {
            if let loaded = try? SCNScene(url: fileURL, options: nil) {
                view.scene = loaded
                return
            }
        }
        if ext == "obj" || ext == "usdz" {
            let asset = MDLAsset(url: fileURL)
            if asset.count > 0 {
                view.scene = SCNScene(mdlAsset: asset)
                return
            }
        }

        // Anti-Stub Law: never fallback to hardcoded placeholder boxes/spheres.
        view.scene = nil
    }

    final class Coordinator {
        var lastKey: String = ""
    }
}

private struct QuickLookWrapper: Identifiable {
    let id = UUID()
    let url: URL
}

private struct QuickLookPreviewController: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
