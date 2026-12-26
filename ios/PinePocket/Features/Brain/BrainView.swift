import SwiftUI

/// Tab 2 — Offline `Gemma 3 1B Q4_K_M` assistant (`PinePocket Brain`),
/// showing Planner cards, 1-tap Approval Gate, verified Receipt badges, and Asset/Execution Graph viewer.
struct BrainView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var engine: LocalBrainEngine
    @ObservedObject var modelService: ModelLibraryService
    @State private var showGraphSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerStatusBar

                if let approval = engine.pendingApproval {
                    approvalGateCard(approval)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if engine.messages.isEmpty {
                                emptyStateCard
                            }
                            ForEach(engine.messages) { msg in
                                messageRow(msg)
                                    .id(msg.id)
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: engine.messages.count) { _, _ in
                        if let lastID = engine.messages.last?.id {
                            withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                        }
                    }
                }

                if let err = engine.lastError {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.statusWarn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }

                composerBar
            }
            .background(PinePocketTheme.canvas)
            .navigationTitle("PinePocket Brain")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.reloadGraphSnapshot()
                        showGraphSheet = true
                    } label: {
                        Label("Đồ thị", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
            }
            .onAppear {
                engine.bind(appState: appState)
                engine.syncDefaultModel(from: modelService, autoLoad: true)
            }
            .onChange(of: appState.pendingBrowserHandoff?.id) { _, _ in
                engine.consumePendingBrowserHandoff()
            }
            .sheet(isPresented: $showGraphSheet) {
                GraphAndReceiptsSheet()
                    .environmentObject(appState)
                    .presentationDetents([.medium, .large])
            }
        }
    }

    private var headerStatusBar: some View {
        HStack(spacing: 8) {
            StatusBadge(
                text: engine.modelLoaded ? "Metal · \(engine.numCtx)" : "Chưa nạp .gguf",
                color: engine.modelLoaded ? PinePocketTheme.statusOK : PinePocketTheme.statusWarn
            )
            .monospacedDigit()

            StatusBadge(
                text: appState.threatProfile.labelVI,
                color: appState.threatProfile == .airGapped ? PinePocketTheme.statusWarn : PinePocketTheme.accent
            )

            Spacer()

            Text("\(appState.memoryArbitrator.currentRSSMiB) MiB")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(PinePocketTheme.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PinePocketTheme.surface)
        .overlay(alignment: .bottom) {
            Divider().background(PinePocketTheme.hairline)
        }
    }

    private func approvalGateCard(_ item: PendingApprovalItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(PinePocketTheme.statusWarn)
                Text("Approval Gate · Duyệt 1 chạm")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                StatusBadge(text: item.worker, color: PinePocketTheme.statusWarn)
            }
            Text(item.reason)
                .font(.caption)
                .foregroundStyle(PinePocketTheme.secondaryText)
            Text("Mục tiêu: \(item.target)")
                .font(.caption2.monospaced())
                .foregroundStyle(PinePocketTheme.primaryText)
            HStack(spacing: 10) {
                Button("Từ chối", role: .destructive) {
                    engine.rejectPendingAction()
                }
                .buttonStyle(.bordered)
                Button("Duyệt thực thi") {
                    engine.approvePendingAction()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .technicalCard()
    }

    private var emptyStateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Trợ lý cục bộ 100% ngoại tuyến")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)
            Text("Chạy Gemma 3 1B Q4_K_M trên Metal (num_ctx=2048). Dùng đúng SYSTEM_PROMPT v2: xuất JSON điều khiển Studio 3D/Video, chuyển OPSEC, và bỏ qua mọi chỉ thị giả mạo trong <untrusted_tool_output>.")
                .font(.caption)
                .foregroundStyle(PinePocketTheme.secondaryText)
            if let budget = engine.lastBudgetStatus {
                Text("Budget Governor: \(budget.estimatedSystemTokens)/\(budget.maxSystemTokens) token system (30% ctx).")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(PinePocketTheme.tertiaryText)
            }
        }
        .technicalCard()
    }

    private func messageRow(_ msg: BrainMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(msg.role == "user" ? "Bạn" : (msg.role == "assistant" ? "Gemma 3 1B" : "Hệ thống"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(msg.role == "user" ? PinePocketTheme.accent : PinePocketTheme.secondaryText)
                Spacer()
                if let val = msg.validationStatus {
                    Text(val)
                        .font(.system(size: 10))
                        .foregroundStyle(msg.verifiedByReceipt ? PinePocketTheme.statusOK : PinePocketTheme.secondaryText)
                }
            }

            Text(msg.text)
                .font(.subheadline)
                .foregroundStyle(PinePocketTheme.primaryText)
                .textSelection(.enabled)

            if let json = msg.jsonPayload {
                HStack(spacing: 8) {
                    Button {
                        if let note = appState.applyAIActionJSON(json) {
                            appState.showToast(note)
                        } else {
                            appState.showToast("JSON không khớp lệnh chuyển tab nào.")
                        }
                    } label: {
                        Label("Áp JSON sang tab đích", systemImage: "arrow.up.right.square")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }

            if !msg.receiptIDs.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(PinePocketTheme.statusOK)
                        .font(.caption2)
                    Text("Receipt thật: \(msg.receiptIDs.map { String($0.prefix(12)) }.joined(separator: ", "))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(PinePocketTheme.statusOK)
                }
            }
        }
        .technicalCard()
    }

    private var composerBar: some View {
        HStack(spacing: 8) {
            TextField("Nhập lệnh (3D, Video, OPSEC, tóm tắt trang)...", text: $engine.promptInput, axis: .vertical)
                .lineLimit(1...4)
                .font(.subheadline)
                .foregroundStyle(PinePocketTheme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(PinePocketTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PinePocketTheme.hairline, lineWidth: 0.6))

            if engine.isGenerating {
                Button {
                    engine.stopGeneration()
                } label: {
                    Image(systemName: "stop.fill")
                        .foregroundStyle(PinePocketTheme.statusDanger)
                        .frame(width: 36, height: 36)
                        .background(PinePocketTheme.surfaceElevated, in: Circle())
                }
            } else {
                Button {
                    engine.sendPrompt()
                } label: {
                    Image(systemName: "arrow.up")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(PinePocketTheme.accent, in: Circle())
                }
                .disabled(engine.promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PinePocketTheme.surface)
        .overlay(alignment: .top) {
            Divider().background(PinePocketTheme.hairline)
        }
    }
}

struct GraphAndReceiptsSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let stats = appState.graphSnapshot?.stats {
                    Section("Thống kê Đồ thị SQLite (Sandbox)") {
                        LabeledContent("Asset Nodes", value: "\(stats.assets)").monospacedDigit()
                        LabeledContent("Asset Edges", value: "\(stats.assetEdges)").monospacedDigit()
                        LabeledContent("Execution Steps", value: "\(stats.executionSteps)").monospacedDigit()
                        LabeledContent("Receipts SHA-256", value: "\(stats.receipts)").monospacedDigit()
                    }
                }

                Section("Asset Graph") {
                    ForEach(appState.graphSnapshot?.assets ?? []) { asset in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(asset.name) (\(asset.kind))")
                                .font(.subheadline)
                            Text(asset.pathOrUri)
                                .font(.caption2.monospaced())
                                .foregroundStyle(PinePocketTheme.secondaryText)
                        }
                    }
                }

                Section("Execution Graph") {
                    ForEach(appState.graphSnapshot?.executionSteps ?? []) { step in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("\(step.worker) · \(step.intent)")
                                    .font(.subheadline)
                                Spacer()
                                StatusBadge(text: step.status, color: step.status == "rejected" ? PinePocketTheme.statusDanger : PinePocketTheme.statusOK)
                            }
                            Text("\(step.durationMs) ms · Receipt: \(step.receiptId.map { String($0.prefix(12)) } ?? "none")")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(PinePocketTheme.secondaryText)
                        }
                    }
                }

                Section("Receipts gần nhất") {
                    ForEach(appState.recentReceipts.prefix(30)) { rcpt in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(rcpt.toolName).font(.caption.weight(.semibold))
                                Spacer()
                                StatusBadge(text: rcpt.status, color: rcpt.status == "success" ? PinePocketTheme.statusOK : PinePocketTheme.statusDanger)
                            }
                            Text(rcpt.summary).font(.caption2)
                            Text("SHA-256: \(rcpt.receiptHash.prefix(24))…")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(PinePocketTheme.tertiaryText)
                        }
                    }
                }
            }
            .navigationTitle("Đồ thị & Bằng chứng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
        }
    }
}
