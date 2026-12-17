import SwiftUI

struct DNSView: View {
    var embeddedInNavigation: Bool = false
    @StateObject private var controller = TunnelController()
    @State private var newAllowDomain = ""
    @State private var probeDomain = "ads.tiktok.com"
    @State private var probeResult: DomainMatchResult?

    var body: some View {
        if embeddedInNavigation {
            dnsListContent
        } else {
            NavigationStack {
                dnsListContent
            }
        }
    }

    private var dnsListContent: some View {
        List {
            statusSection
            modeSection
            testerSection
            allowlistSection
            recentLogsSection
            transparencySection
        }
        .navigationTitle(embeddedInNavigation ? "Chi tiết lọc DNS" : "PineShield DNS")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    controller.refreshStats()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Làm mới thống kê")
            }
        }
        .onAppear {
            controller.refreshStats()
        }
    }

    private var statusSection: some View {
        Section {
            VStack(spacing: 14) {
                Button {
                    controller.toggleTunnel()
                } label: {
                    HStack {
                        Image(systemName: controller.isConnectedOrConnecting ? "shield.checkered" : "shield.slash")
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(controller.isConnectedOrConnecting ? "Tắt lọc DNS" : "Bật lọc DNS cho PineDrama")
                                .font(.headline)
                            Text(controller.statusLabel)
                                .font(.caption)
                                .opacity(0.9)
                        }
                        Spacer()
                        if controller.isBusy {
                            ProgressView()
                                .tint(.white)
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(controller.isConnectedOrConnecting ? Color.green : Color.blue)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .disabled(controller.isBusy)

                HStack(spacing: 12) {
                    statBox(title: "Đã chặn", value: "\(controller.stats.blockedQueries)", tint: .red)
                    statBox(title: "Tổng truy vấn", value: "\(controller.stats.totalQueries)", tint: .blue)
                }

                if let errorMessage = controller.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var modeSection: some View {
        Section("Chế độ lọc") {
            Picker("Chế độ lọc", selection: $controller.filterMode) {
                ForEach(FilterMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(controller.filterMode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(
                "Bộ rule v\(GeneratedRules.version): \(GeneratedRules.blocklistStandard.count) tiêu chuẩn, " +
                "\(GeneratedRules.blocklistStrict.count) telemetry, \(GeneratedRules.allowlist.count) bảo vệ."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var testerSection: some View {
        Section("Kiểm tra tên miền") {
            HStack {
                TextField("Ví dụ: ads.tiktok.com", text: $probeDomain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Thử") {
                    probeResult = DomainMatcher.evaluate(
                        domain: probeDomain,
                        mode: controller.filterMode,
                        customAllowlist: Set(controller.customAllowlist)
                    )
                }
                .buttonStyle(.borderedProminent)
            }

            if let probeResult {
                HStack {
                    Text(probeResult.blocked ? "CHẶN" : "CHO PHÉP")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(probeResult.blocked ? Color.red.opacity(0.18) : Color.green.opacity(0.18))
                        .foregroundStyle(probeResult.blocked ? .red : .green)
                        .clipShape(Capsule())
                    Text(probeResult.domain)
                        .font(.footnote.monospaced())
                    Spacer()
                    if let rule = probeResult.matchedRule {
                        Text(rule)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var allowlistSection: some View {
        Section("Ngoại lệ tùy chỉnh (Allowlist)") {
            HStack {
                TextField("Thêm tên miền luôn cho phép", text: $newAllowDomain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Thêm") {
                    controller.addCustomAllowDomain(newAllowDomain)
                    newAllowDomain = ""
                }
                .disabled(DomainMatcher.normalizeDomain(newAllowDomain).isEmpty)
            }

            if controller.customAllowlist.isEmpty {
                Text("Chưa có tên miền ngoại lệ tùy chỉnh.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.customAllowlist, id: \.self) { domain in
                    Text(domain)
                        .font(.footnote.monospaced())
                }
                .onDelete(perform: controller.removeCustomAllowDomain)
            }
        }
    }

    private var recentLogsSection: some View {
        Section {
            if controller.stats.recentLogs.isEmpty {
                Text("Chưa có truy vấn DNS nào được ghi nhận.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(controller.stats.recentLogs) { entry in
                    HStack {
                        Circle()
                            .fill(entry.blocked ? Color.red : Color.green)
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.domain)
                                .font(.footnote.monospaced())
                                .lineLimit(1)
                            if let rule = entry.matchedRule {
                                Text("Rule: \(rule)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(entry.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            HStack {
                Text("Nhật ký gần đây")
                Spacer()
                if !controller.stats.recentLogs.isEmpty {
                    Button("Xóa") {
                        controller.resetStats()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var transparencySection: some View {
        Section("Phạm vi lọc DNS") {
            Text(
                "PineShield chỉ lọc tên miền quảng cáo/tracker bên thứ 3 thông qua NEPacketTunnelProvider chính thống của Apple. " +
                "Ứng dụng không chỉnh sửa PineDrama và không thể tự mở khóa tập yêu cầu xem quảng cáo có thưởng xác thực từ máy chủ."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private func statBox(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.bold())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
