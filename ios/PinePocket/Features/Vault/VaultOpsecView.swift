import PhotosUI
import SwiftUI

/// Tab 4 — Central Vault & OPSEC hub:
/// 1-tap 3-profile Threat Model switcher, Face ID isolated Vaults,
/// 1-tap Photo/Video Metadata Scrubber with before/after tag comparison,
/// and read-only OPSEC Hygiene Inspector (`utun*`, Proxy DNS leak, DoH guide).
struct VaultOpsecView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var vaultManager: VaultManager

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedVideoItem: PhotosPickerItem?
    @State private var lastScrubComparison: MetadataScrubComparison?
    @State private var scrubBusy = false
    @State private var scrubError: String?
    @State private var hygieneReport: OpsecHygieneReportDTO?
    @State private var showNewVaultAlert = false
    @State private var newVaultName = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    threatProfileCard
                    metadataScrubberCard
                    vaultListCard
                    hygieneInspectorCard
                }
                .padding(12)
            }
            .background(PinePocketTheme.canvas)
            .navigationTitle("Vault & OPSEC")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                hygieneReport = OpsecInspector.evaluate(appState: appState)
            }
            .onChange(of: appState.threatProfile) { _, _ in
                hygieneReport = OpsecInspector.evaluate(appState: appState)
            }
            .onChange(of: appState.dohOrDotConfirmed) { _, _ in
                hygieneReport = OpsecInspector.evaluate(appState: appState)
            }
            .onChange(of: selectedPhotoItem) { _, item in
                Task { await handleScrubPhoto(item) }
            }
            .onChange(of: selectedVideoItem) { _, item in
                Task { await handleScrubVideo(item) }
            }
            .alert("Tạo Vault cục bộ mới", isPresented: $showNewVaultAlert) {
                TextField("Tên Vault (vd: Tài liệu mật)", text: $newVaultName)
                Button("Hủy", role: .cancel) { newVaultName = "" }
                Button("Tạo") {
                    vaultManager.createVault(name: newVaultName, lockWithBiometrics: true)
                    appState.registerAsset(
                        kind: "vault",
                        name: newVaultName,
                        pathOrURI: SandboxStorage.shared.vaultsRoot.path
                    )
                    newVaultName = ""
                }
            }
        }
    }

    private var threatProfileCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hồ sơ Threat Model (đồng bộ toàn app)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)

            HStack(spacing: 8) {
                ForEach(ThreatProfileID.allCases) { profile in
                    let isSelected = appState.threatProfile == profile
                    Button {
                        appState.setThreatProfile(profile)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: profile.iconName)
                                .font(.subheadline)
                            Text(profile.labelVI)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .foregroundStyle(isSelected ? .white : PinePocketTheme.secondaryText)
                        .background(
                            isSelected
                                ? (profile == .airGapped ? PinePocketTheme.statusWarn : PinePocketTheme.accent)
                                : PinePocketTheme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                }
            }

            Text(appState.threatProfile.shortSummaryVI)
                .font(.caption2)
                .foregroundStyle(PinePocketTheme.secondaryText)
        }
        .technicalCard()
    }

    private var metadataScrubberCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Xóa Metadata 1 chạm (EXIF / GPS / Thiết bị)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)

            HStack(spacing: 10) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Chọn ảnh sạch hóa", systemImage: "photo.badge.minus")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 9))
                }
                PhotosPicker(selection: $selectedVideoItem, matching: .videos) {
                    Label("Chọn video sạch hóa", systemImage: "video.badge.minus")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 9))
                }
            }
            .disabled(scrubBusy)

            if scrubBusy {
                ProgressView("Đang xóa metadata và tính SHA-256...")
                    .font(.caption2)
            }

            if let scrubError {
                Text(scrubError).font(.caption2).foregroundStyle(PinePocketTheme.statusDanger)
            }

            if let comp = lastScrubComparison {
                VStack(alignment: .leading, spacing: 4) {
                    Text("So sánh Trước / Sau: \(comp.filename)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.statusOK)
                    Text("Trước: \(comp.beforeTags.isEmpty ? "không thấy thẻ nhạy cảm" : comp.beforeTags.joined(separator: ", ")) (\(comp.bytesBefore) B)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(PinePocketTheme.secondaryText)
                    Text("Sau: \(comp.afterTags.isEmpty ? "SẠCH 0 thẻ" : comp.afterTags.joined(separator: ", ")) (\(comp.bytesAfter) B)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(PinePocketTheme.statusOK)
                    Text("SHA-256: \(comp.sha256After.prefix(24))…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(PinePocketTheme.tertiaryText)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PinePocketTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .technicalCard()
    }

    private var vaultListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Kho Vault tách biệt (chặn iCloud)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                Button {
                    showNewVaultAlert = true
                } label: {
                    Image(systemName: "plus.circle")
                }
            }

            if !vaultManager.isUnlocked {
                HStack {
                    Image(systemName: "faceid")
                        .font(.title3)
                        .foregroundStyle(PinePocketTheme.accent)
                    Text("Vault đang khóa để bảo vệ dữ liệu cục bộ.")
                        .font(.caption)
                        .foregroundStyle(PinePocketTheme.secondaryText)
                    Spacer()
                    Button("Mở khóa") {
                        Task { await vaultManager.authenticateToUnlock() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if let err = vaultManager.authError {
                    Text(err).font(.caption2).foregroundStyle(PinePocketTheme.statusWarn)
                }
            } else {
                ForEach(vaultManager.vaults) { v in
                    HStack {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(PinePocketTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(v.name).font(.subheadline)
                            Text("isExcludedFromBackup = true")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(PinePocketTheme.tertiaryText)
                        }
                        Spacer()
                        StatusBadge(text: "Đã mở", color: PinePocketTheme.statusOK)
                    }
                }
                Button("Khóa ngay") {
                    vaultManager.lockAll()
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
        }
        .technicalCard()
    }

    private var hygieneInspectorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("OPSEC Hygiene Inspector (chỉ đọc)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                Button("Quét lại") {
                    hygieneReport = OpsecInspector.evaluate(appState: appState)
                }
                .font(.caption)
            }

            if let report = hygieneReport {
                ForEach(report.checks) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(colorForStatus(item.status))
                            .frame(width: 8, height: 8)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label).font(.caption.weight(.semibold))
                            Text(item.detail).font(.caption2).foregroundStyle(PinePocketTheme.secondaryText)
                        }
                    }
                }

                Toggle("Tôi đã bật DoH/DoT trong Cài đặt iOS", isOn: Binding(
                    get: { appState.dohOrDotConfirmed },
                    set: { appState.setDohConfirmed($0) }
                ))
                .font(.caption)
                .tint(PinePocketTheme.statusOK)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Hướng dẫn bật DNS mã hóa (DoH/DoT):")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.secondaryText)
                    ForEach(report.dohSetupStepsVi, id: \.self) { step in
                        Text(step).font(.caption2).foregroundStyle(PinePocketTheme.tertiaryText)
                    }
                }
                .padding(.top, 4)
            }
        }
        .technicalCard()
    }

    private func colorForStatus(_ status: String) -> Color {
        switch status {
        case "ok": return PinePocketTheme.statusOK
        case "warn": return PinePocketTheme.statusWarn
        default: return PinePocketTheme.accent
        }
    }

    private func handleScrubPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        scrubBusy = true
        scrubError = nil
        defer { scrubBusy = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let comp = try MetadataScrubberService.scrubImageData(data, originalFilename: "photo.jpg", core: appState.core)
            lastScrubComparison = comp
            appState.recordReceipt(
                toolName: "metadata_scrub_image",
                paramsJSON: "{\"removed_tags\":\(comp.beforeTags.count)}",
                status: "success",
                exitCode: 0,
                artifactSha256: comp.sha256After,
                summary: "Đã xóa sạch metadata ảnh \(comp.filename)."
            )
            appState.registerAsset(kind: "clean_image", name: comp.filename, pathOrURI: comp.outputURL.path, sha256: comp.sha256After)
        } catch {
            scrubError = error.localizedDescription
        }
    }

    private func handleScrubVideo(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        scrubBusy = true
        scrubError = nil
        defer { scrubBusy = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return }
            let comp = try await MetadataScrubberService.scrubVideoData(data, originalFilename: "clip.mov", core: appState.core)
            lastScrubComparison = comp
            appState.recordReceipt(
                toolName: "metadata_scrub_video",
                paramsJSON: "{\"removed_tags\":\(comp.beforeTags.count)}",
                status: "success",
                exitCode: 0,
                artifactSha256: comp.sha256After,
                summary: "Đã xóa sạch QuickTime metadata cho \(comp.filename)."
            )
            appState.registerAsset(kind: "clean_video", name: comp.filename, pathOrURI: comp.outputURL.path, sha256: comp.sha256After)
        } catch {
            scrubError = error.localizedDescription
        }
    }
}
