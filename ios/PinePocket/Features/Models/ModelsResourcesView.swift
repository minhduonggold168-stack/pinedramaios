import SwiftUI
import UniformTypeIdentifiers

/// Tab 5 — `.gguf` Model Manager (`BundledModels/` + `Documents/Import_Models/`),
/// live `MemoryArbitrator` RAM bar (Free Apple ID safe warning ~1350 MiB),
/// inference tuning (`backend`, `num_ctx`, threads), `brain.log` viewer,
/// optional Remote MCP LAN (default OFF), and Receipts log.
struct ModelsResourcesView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var brainEngine: LocalBrainEngine
    @ObservedObject var modelService: ModelLibraryService
    @ObservedObject var mcpService: MCPClientService

    @State private var showFileImporter = false
    @State private var itemToRename: LocalModelFile?
    @State private var renameText = ""
    @State private var brainLogText = "Chưa tải log..."

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    memoryCard
                    modelManagerCard
                    inferenceConfigCard
                    brainLogCard
                    remoteMCPCard
                    receiptsLogCard
                }
                .padding(12)
            }
            .background(PinePocketTheme.canvas)
            .navigationTitle("Mô hình, MCP & RAM")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                appState.memoryArbitrator.refreshFootprint()
                Task {
                    await modelService.refreshAsync()
                    brainEngine.syncDefaultModel(from: modelService, autoLoad: false)
                    brainEngine.syncLoadedSHA256(from: modelService)
                    brainLogText = await BrainLogger.shared.readRecent()
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    modelService.importModel(from: first)
                }
            }
            .alert("Đổi tên tệp .gguf", isPresented: Binding(
                get: { itemToRename != nil },
                set: { if !$0 { itemToRename = nil } }
            )) {
                TextField(ModelLibraryService.expectedV2Filename, text: $renameText)
                Button("Hủy", role: .cancel) { itemToRename = nil }
                Button("Lưu") {
                    if let target = itemToRename {
                        modelService.renameModel(target, to: renameText)
                    }
                    itemToRename = nil
                }
            }
        }
    }

    private var memoryCard: some View {
        let rss = Double(appState.memoryArbitrator.currentRSSMiB)
        let warn = Double(appState.memoryArbitrator.warningThresholdMiB)
        let ceil = max(1.0, Double(appState.memoryArbitrator.ceilingMiB))
        let ratio = min(1.0, rss / ceil)
        let color: Color = ratio > 0.88 ? PinePocketTheme.statusDanger : (rss >= warn ? PinePocketTheme.statusWarn : PinePocketTheme.statusOK)
        let activeSHA = brainEngine.loadedModelSHA256
            ?? modelService.models.first(where: { $0.url.path == brainEngine.selectedModelURL?.path })?.sha256
        let shaPrefix = activeSHA.map { String($0.prefix(8)) } ?? "chưa tính"

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Bộ điều phối RAM (MemoryArbitrator)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(appState.memoryArbitrator.currentRSSMiB) / \(appState.memoryArbitrator.ceilingMiB) MiB")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            ProgressView(value: ratio)
                .tint(color)

            Text("Ngưỡng cảnh báo iPhone 11: \(appState.memoryArbitrator.warningThresholdMiB) MiB · phys \(appState.memoryArbitrator.currentPhysFootprintMiB) MiB · rss \(appState.memoryArbitrator.currentResidentMiB) MiB")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(rss >= warn ? PinePocketTheme.statusWarn : PinePocketTheme.tertiaryText)

            Text("DBG: \(brainEngine.loadedModelFileName) · sha:\(shaPrefix) · tpl:\(brainEngine.activeChatTemplateName) · phys:\(appState.memoryArbitrator.currentPhysFootprintMiB)MiB")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(PinePocketTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            HStack(spacing: 8) {
                Button("Xả KV-cache") {
                    brainEngine.flushKVCache()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Dỡ model") {
                    brainEngine.unloadModel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
                Text("Cảnh báo iOS: \(appState.memoryArbitrator.memoryWarningCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(PinePocketTheme.tertiaryText)
            }
        }
        .technicalCard()
    }

    private var modelManagerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mô hình cục bộ (.gguf)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    showFileImporter = true
                } label: {
                    Label("Nhập .gguf", systemImage: "square.and.arrow.down")
                        .font(.caption)
                }
            }
            Text("Hỗ trợ cả model nhúng sẵn Built-in (Bundle/BundledModels, mmap chỉ đọc) và Documents/Import_Models. Vault & đồ thị SQLite luôn ẩn.")
                .font(.caption2)
                .foregroundStyle(PinePocketTheme.tertiaryText)

            if brainEngine.isLoadingModel {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(brainEngine.loadProgressText ?? "Đang nạp model...")
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.secondaryText)
                }
            }

            if modelService.models.isEmpty {
                Text("Chưa có tệp .gguf. Cài bản All-in-One Sideloadly hoặc chép '\(ModelLibraryService.expectedV2Filename)' vào Documents/Import_Models.")
                    .font(.caption)
                    .foregroundStyle(PinePocketTheme.secondaryText)
            } else {
                ForEach(modelService.models) { model in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(model.name)
                                .font(.caption.monospaced().weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            StatusBadge(
                                text: model.source.badgeLabel,
                                color: model.isBuiltIn ? PinePocketTheme.statusOK : PinePocketTheme.accent
                            )
                            if model.id == modelService.selectedModelID {
                                StatusBadge(text: "Mặc định", color: PinePocketTheme.statusWarn)
                            }
                        }
                        Text(ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        if model.isBuiltIn {
                            Text("Nhúng sẵn trong Bundle (chỉ đọc, mở trực tiếp bằng mmap — không nhân đôi ~800 MB).")
                                .font(.system(size: 10))
                                .foregroundStyle(PinePocketTheme.tertiaryText)
                        }
                        if let sha = model.sha256 {
                            Text("SHA-256: \(sha.prefix(24))… \(model.matchesKnownV2Hash ? "(KHỚP v2)" : "")")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(model.matchesKnownV2Hash ? PinePocketTheme.statusOK : PinePocketTheme.secondaryText)
                        }
                        HStack(spacing: 8) {
                            Button("Nạp model") {
                                modelService.selectModel(model)
                                brainEngine.loadModelAsync(
                                    at: model.url,
                                    isBuiltIn: model.isBuiltIn,
                                    cachedSha256: model.sha256
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .disabled(brainEngine.isLoadingModel)

                            Button("SHA-256") {
                                Task {
                                    await modelService.verifySHA256(for: model, appState: appState)
                                    brainEngine.syncLoadedSHA256(from: modelService)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            if !model.isBuiltIn {
                                Button("Đổi tên") {
                                    renameText = model.name
                                    itemToRename = model
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)

                                Button("Xóa", role: .destructive) {
                                    modelService.deleteModel(model)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                    .padding(8)
                    .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if let err = modelService.lastError {
                Text(err).font(.caption2).foregroundStyle(PinePocketTheme.statusDanger)
            }
        }
        .technicalCard()
    }

    private var inferenceConfigCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cấu hình suy luận cục bộ")
                .font(.subheadline.weight(.semibold))

            Picker("Backend", selection: $brainEngine.backend) {
                ForEach(InferenceBackend.allCases) { item in
                    Text(item.shortLabel).tag(item)
                }
            }
            .pickerStyle(.segmented)

            Picker("Ngữ cảnh (num_ctx)", selection: $brainEngine.numCtx) {
                Text("512").tag(512)
                Text("1K").tag(1024)
                Text("2K").tag(2048)
            }
            .pickerStyle(.segmented)
            .monospacedDigit()

            Stepper("Luồng CPU: \(brainEngine.threads)", value: $brainEngine.threads, in: 1...6)
                .font(.caption.monospacedDigit())

            Text("Áp dụng khi bấm \"Nạp model\" ở trên hoặc trên thanh Tab 2 (gpu_layers=\(brainEngine.gpuLayers)).")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(PinePocketTheme.tertiaryText)
        }
        .technicalCard()
    }

    private var brainLogCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Nhật ký AI & RAM (brain.log)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Làm mới") {
                    Task { brainLogText = await BrainLogger.shared.readRecent() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Xóa log", role: .destructive) {
                    Task {
                        await BrainLogger.shared.clear()
                        brainLogText = await BrainLogger.shared.readRecent()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            ScrollView {
                Text(brainLogText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(PinePocketTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 150)
            .padding(8)
            .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
        }
        .technicalCard()
    }

    private var remoteMCPCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Bật Remote MCP LAN (mặc định TẮT)", isOn: $appState.remoteMCPEnabled)
                .font(.subheadline.weight(.semibold))
                .disabled(appState.threatProfile == .airGapped)

            Text(mcpService.lastStatus)
                .font(.caption2)
                .foregroundStyle(appState.threatProfile == .airGapped ? PinePocketTheme.statusWarn : PinePocketTheme.secondaryText)

            if appState.remoteMCPEnabled && appState.threatProfile != .airGapped {
                TextField("http://192.168.1.50:8765/mcp", text: $mcpService.endpointURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption.monospaced())
                    .padding(8)
                    .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    SecureField("Pre-shared token (lưu Keychain)", text: $mcpService.tokenInput)
                        .font(.caption)
                        .padding(8)
                        .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    Button("Lưu") { mcpService.saveToken() }
                        .buttonStyle(.bordered)
                }

                HStack(spacing: 8) {
                    Button("Kiểm tra & Lấy công cụ") {
                        Task { await mcpService.validateAndListTools(appState: appState) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if mcpService.hasSavedToken {
                        Button("Xóa token", role: .destructive) {
                            mcpService.clearToken()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                ForEach(mcpService.tools) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.name).font(.caption.monospaced().weight(.semibold))
                        Text(tool.description).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText)
                    }
                }
            }
        }
        .technicalCard()
    }

    private var receiptsLogCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nhật ký Receipts bất biến (\(appState.recentReceipts.count))")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()

            if appState.recentReceipts.isEmpty {
                Text("Chưa có Receipt nào.")
                    .font(.caption2)
                    .foregroundStyle(PinePocketTheme.tertiaryText)
            } else {
                ForEach(appState.recentReceipts.prefix(15)) { rcpt in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(rcpt.toolName).font(.caption.weight(.semibold))
                            Spacer()
                            StatusBadge(text: rcpt.status, color: rcpt.status == "success" ? PinePocketTheme.statusOK : PinePocketTheme.statusDanger)
                        }
                        Text(rcpt.summary).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText)
                        Text("\(rcpt.receiptHash.prefix(24))…")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PinePocketTheme.tertiaryText)
                    }
                    Divider().background(PinePocketTheme.hairline)
                }
            }
        }
        .technicalCard()
    }
}
