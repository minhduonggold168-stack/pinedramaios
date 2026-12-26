import PhotosUI
import SceneKit
import SwiftUI

/// Tab 3 — Studio 3D (5 presets + Clay/Wireframe) & AVFoundation Video NLE
/// with default-ON EXIF/GPS/Metadata scrubbing and SHA-256 Receipt after every export.
struct StudioView: View {
    @EnvironmentObject private var appState: AppState
    var isActive: Bool = true

    @State private var selectedPreset: Studio3DPreset = .voxelDay
    @State private var clayMode = false
    @State private var wireframe = false
    @State private var show3DViewport = true

    @State private var selectedVideoItem: PhotosPickerItem?
    @State private var sourceVideoURL: URL?
    @State private var aspect: VideoExportAspect = .portrait
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 10
    @State private var targetLUFS: Double = -14
    @State private var subtitleText: String = ""
    @State private var exportResolution: String = "1080p"
    @State private var stripMetadataOnExport: Bool = true
    @State private var isExporting: Bool = false
    @State private var exportStatusText: String?
    @State private var lastReceiptID: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if show3DViewport {
                    viewport3DCard
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 6)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        presetPickerRow
                        videoNLERow
                        schemaNoteCard
                    }
                    .padding(12)
                }
            }
            .background(PinePocketTheme.canvas)
            .navigationTitle("Studio 3D & Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(show3DViewport ? "Thu gọn 3D" : "Hiện 3D") {
                        withAnimation(.easeOut(duration: 0.18)) {
                            show3DViewport.toggle()
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            .onAppear {
                appState.memoryArbitrator.arbitrate(activeTask: "studio_3d", openWebTabs: 1)
                if appState.memoryArbitrator.recommendedClayMode {
                    clayMode = true
                }
                applyStudioCommandIfNeeded()
            }
            .onChange(of: appState.studioCommand.revision) { _, _ in
                applyStudioCommandIfNeeded()
            }
            .onChange(of: selectedVideoItem) { _, newItem in
                Task { await loadPickedVideo(newItem) }
            }
        }
    }

    private var viewport3DCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                SceneKitPreview(preset: selectedPreset, clayMode: clayMode, wireframe: wireframe, isActive: isActive)
                    .frame(height: 196)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                if let mandatoryLabel = selectedPreset.mandatoryBanner {
                    Text(mandatoryLabel)
                        .font(.system(size: 10, weight: .bold).monospaced())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PinePocketTheme.statusWarn, lineWidth: 0.9))
                        .padding(8)
                }
            }

            HStack(spacing: 8) {
                Toggle("Clay nhẹ", isOn: $clayMode)
                    .font(.caption)
                    .toggleStyle(.button)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Toggle("Khung dây", isOn: $wireframe)
                    .font(.caption)
                    .toggleStyle(.button)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                Button("Ghi Receipt 3D") {
                    validateAndRecord3DReceipt()
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .technicalCard()
    }

    private var presetPickerRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("5 Preset 3D")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PinePocketTheme.secondaryText)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Studio3DPreset.allCases) { preset in
                        Button {
                            selectedPreset = preset
                        } label: {
                            Text(preset.titleVI)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .foregroundStyle(selectedPreset == preset ? .white : PinePocketTheme.secondaryText)
                                .background(
                                    selectedPreset == preset ? PinePocketTheme.accent : PinePocketTheme.surfaceElevated,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                    }
                }
                .padding(.horizontal, 2)
                .padding(.trailing, 16)
            }
        }
        .technicalCard()
    }

    private var schemaNoteCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Khóa JSON được nút \"Áp JSON sang tab đích\" đọc:")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PinePocketTheme.secondaryText)
            Text("preset · label · aspect · resolution · trim_s · audio.target_lufs · subtitle · strip_metadata · clay_mode")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(PinePocketTheme.tertiaryText)
        }
        .technicalCard()
    }

    private var videoNLERow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Cắt ghép & Xuất video (AVFoundation)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                PhotosPicker(selection: $selectedVideoItem, matching: .videos) {
                    Label(sourceVideoURL == nil ? "Chọn video" : "Đổi video", systemImage: "video.badge.plus")
                        .font(.caption)
                }
            }

            if let src = sourceVideoURL {
                Text("Nguồn: \(src.lastPathComponent)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(PinePocketTheme.statusOK)
            }

            Picker("Khung hình", selection: $aspect) {
                ForEach(VideoExportAspect.allCases) { a in
                    Text(a.rawValue).tag(a)
                }
            }
            .pickerStyle(.segmented)

            Picker("Độ phân giải", selection: $exportResolution) {
                Text("720p").tag("720p")
                Text("1080p").tag("1080p")
                Text("4K").tag("4k")
            }
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                VStack(alignment: .leading) {
                    Text("Bắt đầu: \(trimStart, specifier: "%.1f")s").font(.caption2.monospacedDigit())
                    Slider(value: $trimStart, in: 0...60, step: 0.5)
                }
                VStack(alignment: .leading) {
                    Text("Kết thúc: \(trimEnd, specifier: "%.1f")s").font(.caption2.monospacedDigit())
                    Slider(value: $trimEnd, in: 1...120, step: 0.5)
                }
            }

            VStack(alignment: .leading) {
                Text("Chuẩn hóa âm thanh: \(targetLUFS, specifier: "%.0f") LUFS").font(.caption2.monospacedDigit())
                Slider(value: $targetLUFS, in: -24...(-10), step: 1)
            }

            TextField("Phụ đề ngắn (tùy chọn)...", text: $subtitleText)
                .font(.caption)
                .padding(8)
                .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))

            Toggle("Xóa sạch EXIF/GPS/Metadata khi xuất", isOn: $stripMetadataOnExport)
                .font(.caption.weight(.medium))
                .tint(PinePocketTheme.statusOK)

            Button {
                Task { await runExport() }
            } label: {
                if isExporting {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 6)
                } else {
                    Label("Xuất video sạch & Sinh Receipt SHA-256", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(sourceVideoURL == nil || isExporting)

            if let status = exportStatusText {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(PinePocketTheme.secondaryText)
            }
            if let rcptID = lastReceiptID {
                Text("Receipt xác thực: \(rcptID)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(PinePocketTheme.statusOK)
            }
        }
        .technicalCard()
    }

    private func applyStudioCommandIfNeeded() {
        let cmd = appState.studioCommand
        if let preset = Studio3DPreset(rawValue: cmd.preset) {
            selectedPreset = preset
        }
        if let a = VideoExportAspect(rawValue: cmd.aspect) {
            aspect = a
        }
        if ["720p", "1080p", "4k"].contains(cmd.resolution.lowercased()) {
            exportResolution = cmd.resolution.lowercased()
        }
        trimStart = cmd.trimStart
        trimEnd = max(cmd.trimStart + 1, cmd.trimEnd)
        targetLUFS = cmd.targetLUFS
        if !cmd.subtitle.isEmpty {
            subtitleText = cmd.subtitle
        }
        stripMetadataOnExport = cmd.stripMetadata
        clayMode = cmd.clayMode
    }

    private func validateAndRecord3DReceipt() {
        let labelField = selectedPreset == .bodycamDiagramNavy
            ? ",\"label\":\"ILLUSTRATION — NOT ACTUAL FOOTAGE\""
            : ""
        let sceneJSON = "{\"pass\":\"final\",\"preset\":\"\(selectedPreset.rawValue)\"\(labelField),\"camera\":{\"distance\":8,\"elevation_deg\":24},\"objects\":[{\"asset\":\"scene_subject\",\"pos\":[0,0,0]}],\"motion\":{\"duration_s\":6}}"
        let validation = try? appState.core.validateModelJSON(taskType: "3d_scene_json", content: sceneJSON)
        let ok = validation?.valid == true
        let rcpt = appState.recordReceipt(
            toolName: "studio_3d_validate",
            paramsJSON: sceneJSON,
            status: ok ? "success" : "failed",
            exitCode: ok ? 0 : 1,
            artifactSha256: nil,
            summary: ok ? "Đã kiểm định cảnh 3D \(selectedPreset.rawValue)." : "Lỗi schema 3D: \(validation?.reason ?? "")"
        )
        lastReceiptID = rcpt?.receiptId
        appState.showToast(ok ? "Đã lưu Receipt 3D." : "Cảnh 3D chưa hợp lệ.")
    }

    private func loadPickedVideo(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        if let data = try? await item.loadTransferable(type: Data.self) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pp_pick_\(UUID().uuidString).mp4")
            try? data.write(to: tmp)
            sourceVideoURL = tmp
            exportStatusText = "Đã nạp video nguồn (\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))."
        }
    }

    private func runExport() async {
        guard let sourceVideoURL else { return }
        isExporting = true
        appState.memoryArbitrator.arbitrate(activeTask: "video_export", openWebTabs: 1)
        exportStatusText = "Đang xuất video \(exportResolution)..."
        defer { isExporting = false }

        do {
            let res = try await VideoExportEngine.exportWithSelfHealing(
                request: VideoExportRequest(
                    sourceURL: sourceVideoURL,
                    aspect: aspect,
                    trimStart: trimStart,
                    trimEnd: max(trimStart + 1, trimEnd),
                    targetLUFS: targetLUFS,
                    subtitleText: subtitleText,
                    resolution: exportResolution,
                    stripMetadata: stripMetadataOnExport
                ),
                core: appState.core,
                onStatus: { msg in
                    Task { @MainActor in self.exportStatusText = msg }
                }
            )
            let rcpt = appState.recordReceipt(
                toolName: "studio_video_export",
                paramsJSON: "{\"aspect\":\"\(aspect.rawValue)\",\"resolution\":\"\(res.usedResolution)\",\"strip_metadata\":\(res.metadataStripped)}",
                status: "success",
                exitCode: 0,
                artifactSha256: res.sha256,
                summary: "Xuất video \(res.usedResolution) sạch metadata tại \(res.outputURL.lastPathComponent)."
            )
            appState.registerAsset(
                kind: "video_export",
                name: res.outputURL.lastPathComponent,
                pathOrURI: res.outputURL.path,
                sha256: res.sha256
            )
            lastReceiptID = rcpt?.receiptId
            exportStatusText = "Hoàn tất \(res.usedResolution) · Đã xóa metadata: \(res.metadataStripped ? "Có" : "Không")."
        } catch {
            exportStatusText = "Xuất thất bại: \(error.localizedDescription)"
        }
    }
}

private struct SceneKitPreview: UIViewRepresentable {
    let preset: Studio3DPreset
    let clayMode: Bool
    let wireframe: Bool
    let isActive: Bool

    final class Coordinator {
        var lastPreset: Studio3DPreset?
        var lastClayMode: Bool?
        var lastWireframe: Bool?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 24
        view.rendersContinuously = false
        view.scene = Studio3DSceneBuilder.buildScene(preset: preset, clayMode: clayMode, wireframe: wireframe)
        view.isPlaying = isActive
        view.scene?.isPaused = !isActive
        context.coordinator.lastPreset = preset
        context.coordinator.lastClayMode = clayMode
        context.coordinator.lastWireframe = wireframe
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        let coord = context.coordinator
        if coord.lastPreset != preset || coord.lastClayMode != clayMode || coord.lastWireframe != wireframe {
            uiView.scene = Studio3DSceneBuilder.buildScene(preset: preset, clayMode: clayMode, wireframe: wireframe)
            coord.lastPreset = preset
            coord.lastClayMode = clayMode
            coord.lastWireframe = wireframe
        }
        uiView.rendersContinuously = false
        uiView.isPlaying = isActive
        uiView.scene?.isPaused = !isActive
    }
}
