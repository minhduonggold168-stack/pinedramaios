import SwiftUI
import UniformTypeIdentifiers

/// Technical settings sheet tucked cleanly behind the left drawer's "Cài đặt" button.
/// Keeps CPU/Metal, `num_ctx`, `phys_footprint`, model files, and diagnostics OFF the main chat screen.
struct AISettingsSheet: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var brainEngine: LocalBrainEngine
    @ObservedObject var modelService: ModelLibraryService
    @ObservedObject var pineDeskClient: PineDeskClient
    @ObservedObject var mcpService: MCPClientService
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var pcHostInput = ""
    @State private var pcPortInput = "8765"
    @State private var pcRustDeskInput = ""
    @State private var pcTokenInput = ""
    @State private var brainLogText = ""
    @State private var isTestingPC = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Lõi suy luận cục bộ") {
                    LabeledContent("Phiên bản", value: brainEngine.runtimeVersionLabel)
                        .font(.caption)
                    LabeledContent("RAM đang dùng", value: "\(appState.memoryArbitrator.currentRSSMiB) / \(appState.memoryArbitrator.ceilingMiB) MiB")
                        .monospacedDigit()
                    LabeledContent("RAM thiết bị", value: String(format: "%.1f GB", MemoryArbitrator.physicalMemoryGiB))
                        .monospacedDigit()

                    Picker("Bộ xử lý", selection: $brainEngine.backend) {
                        ForEach(InferenceBackend.allCases) { b in
                            Text(b.labelVI).tag(b)
                        }
                    }

                    if MemoryArbitrator.isLowRAMDevice {
                        LabeledContent("Ngữ cảnh (num_ctx)", value: "1024 (khóa an toàn 4 GB RAM)")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        Stepper("num_ctx: \(brainEngine.numCtx)", value: $brainEngine.numCtx, in: 512...2048, step: 512)
                    }

                    HStack {
                        Button(brainEngine.modelLoaded ? "Nạp lại mô hình" : "Nạp mô hình") {
                            brainEngine.loadSelectedModel()
                        }
                        .disabled(brainEngine.isLoadingModel || brainEngine.selectedModelURL == nil)

                        Spacer()

                        if brainEngine.modelLoaded {
                            Button("Xả KV-cache") {
                                brainEngine.flushKVCache()
                            }
                            Button("Dỡ mô hình", role: .destructive) {
                                brainEngine.unloadModel()
                            }
                        }
                    }
                    .font(.caption.weight(.medium))

                    if let progress = brainEngine.loadProgressText {
                        Text(progress).font(.caption2).foregroundStyle(PinePocketTheme.geminiAccent)
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Gói mô hình (.gguf)") {
                    if modelService.models.isEmpty {
                        Text("Chưa có tệp .gguf. Khuyến nghị dùng PineRing Q3_K_M hoặc thử nghiệm Bonsai 2.5 2B/4B (Q2_0).")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        ForEach(modelService.models) { item in
                            Button {
                                modelService.selectModel(item)
                                brainEngine.syncDefaultModel(from: modelService, autoLoad: false)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name)
                                            .font(.subheadline)
                                            .foregroundStyle(PinePocketTheme.primaryText)
                                            .lineLimit(1)
                                        Text("\(item.quantProfile.displayName) · \(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))")
                                            .font(.caption2)
                                            .foregroundStyle(item.requiresRAMWarningOn4GB ? PinePocketTheme.statusWarn : PinePocketTheme.secondaryText)
                                    }
                                    Spacer()
                                    if modelService.selectedModelID == item.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(PinePocketTheme.geminiAccent)
                                    }
                                }
                            }
                        }
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Nhập tệp .gguf", systemImage: "square.and.arrow.down")
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Kết nối PineDesk PC (Tailscale / LAN)") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("IP / Tailscale")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        TextField("VD: 100.109.154.96 hoặc 192.168.1.140", text: $pcHostInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        if PineDeskClient.looksLikePairingToken(pcHostInput) {
                            Text("Bạn đang dán Mã kết nối vào ô IP. Hãy dán xuống ô \"Mã kết nối\" bên dưới.")
                                .font(.caption2)
                                .foregroundStyle(PinePocketTheme.statusWarn)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Cổng")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        TextField("8765", text: $pcPortInput)
                            .keyboardType(.numberPad)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ID RustDesk (tùy chọn)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        TextField("VD: 123 456 789", text: $pcRustDeskInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mã kết nối")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PinePocketTheme.secondaryText)
                        SecureField(pineDeskClient.hasSavedToken ? "Để trống nếu giữ mã cũ" : "PD-XXXX-XXXX-XXXX", text: $pcTokenInput)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    }

                    HStack {
                        Button("Lưu & Kiểm tra") {
                            pineDeskClient.saveConfiguration(
                                host: pcHostInput,
                                port: Int(pcPortInput) ?? 8765,
                                rustDeskID: pcRustDeskInput,
                                tokenInput: pcTokenInput
                            )
                            pcTokenInput = ""
                            isTestingPC = true
                            Task {
                                _ = await pineDeskClient.testConnection()
                                isTestingPC = false
                            }
                        }
                        .disabled(PineDeskClient.looksLikePairingToken(pcHostInput))
                        Spacer()
                        if isTestingPC {
                            ProgressView()
                        } else {
                            Text(pineDeskClient.isConnected ? "Đã kết nối" : "Chưa kết nối")
                                .font(.caption)
                                .foregroundStyle(pineDeskClient.isConnected ? PinePocketTheme.statusOK : PinePocketTheme.secondaryText)
                        }
                    }
                    Text(pineDeskClient.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.tertiaryText)
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Nhật ký chẩn đoán") {
                    if brainLogText.isEmpty {
                        Button("Tải nhật ký") {
                            Task { brainLogText = await BrainLogger.shared.readRecent(maxLines: 60) }
                        }
                    } else {
                        ScrollView {
                            Text(brainLogText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(PinePocketTheme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                        Button("Xóa nhật ký", role: .destructive) {
                            Task {
                                await BrainLogger.shared.clear()
                                brainLogText = await BrainLogger.shared.readRecent(maxLines: 60)
                            }
                        }
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)
            }
            .scrollContentBackground(.hidden)
            .background(PinePocketTheme.geminiCanvas)
            .navigationTitle("Cài đặt AI & Hệ thống")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [UTType.data, UTType.item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    modelService.importModel(from: first)
                }
            }
            .onAppear {
                pcHostInput = pineDeskClient.host
                pcPortInput = String(pineDeskClient.port)
                pcRustDeskInput = pineDeskClient.rustDeskID
            }
        }
        .preferredColorScheme(.dark)
    }
}
