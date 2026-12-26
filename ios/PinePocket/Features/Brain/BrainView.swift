import SwiftUI
import UIKit

/// Tab 2 — Offline `Gemma 3 1B Q4_K_M` assistant (`PinePocket Brain`),
/// split cleanly into natural Chat mode (default) and opt-in Tool (JSON) planning mode,
/// with explicit manual load/unload controls, backend/ctx pickers, and full keyboard dismissal.
struct BrainView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var engine: LocalBrainEngine
    @ObservedObject var modelService: ModelLibraryService
    @State private var showGraphSheet = false
    @FocusState private var isInputFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerControlPanel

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
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissKeyboard()
                    }
                    .onChange(of: engine.messages.count) { _, _ in
                        if let lastID = engine.messages.last?.id {
                            withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        VStack(spacing: 0) {
                            if let err = engine.lastError {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundStyle(PinePocketTheme.statusWarn)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 4)
                                    .background(PinePocketTheme.canvas)
                            }
                            composerBar
                        }
                    }
                }
            }
            .background(PinePocketTheme.canvas)
            .navigationTitle("PinePocket Brain")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismissKeyboard()
                        appState.reloadGraphSnapshot()
                        showGraphSheet = true
                    } label: {
                        Label("Đồ thị", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    if isInputFocused {
                        Button {
                            dismissKeyboard()
                        } label: {
                            Label("Ẩn phím", systemImage: "keyboard.chevron.compact.down")
                                .font(.caption.weight(.semibold))
                        }
                        Spacer()
                    }
                }
            }
            .onAppear {
                engine.bind(appState: appState)
                engine.syncDefaultModel(from: modelService, autoLoad: false)
                appState.memoryArbitrator.refreshFootprint()
            }
            .onChange(of: appState.selectedTab) { _, _ in
                dismissKeyboard()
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

    private func dismissKeyboard() {
        isInputFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func shortCtxLabel(_ ctx: Int) -> String {
        switch ctx {
        case 512: return "512"
        case 1024: return "1K"
        case 2048: return "2K"
        default: return "\(ctx)"
        }
    }

    private var headerControlPanel: some View {
        let ramHigh = appState.memoryArbitrator.isAboveSafeWarningThreshold
        return VStack(spacing: 8) {
            Picker("Chế độ", selection: $engine.brainMode) {
                ForEach(BrainMode.allCases) { mode in
                    Text(mode.labelVI)
                        .lineLimit(1)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 6) {
                StatusBadge(
                    text: engine.modelLoaded ? "\(engine.backend.shortLabel) · \(shortCtxLabel(engine.numCtx))" : "Chưa nạp",
                    color: engine.modelLoaded ? PinePocketTheme.statusOK : PinePocketTheme.statusWarn
                )
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                StatusBadge(
                    text: appState.threatProfile.labelVI,
                    color: appState.threatProfile == .airGapped ? PinePocketTheme.statusWarn : PinePocketTheme.accent
                )
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                Text("\(appState.memoryArbitrator.currentRSSMiB) MiB")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ramHigh ? PinePocketTheme.statusWarn : PinePocketTheme.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if engine.isLoadingModel {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(engine.loadProgressText ?? "Đang nạp model...")
                        .font(.caption2)
                        .foregroundStyle(PinePocketTheme.secondaryText)
                        .lineLimit(1)
                    Spacer()
                }
            } else {
                HStack(spacing: 6) {
                    Button {
                        dismissKeyboard()
                        engine.loadSelectedModel()
                    } label: {
                        Text(engine.modelLoaded ? "Nạp lại" : "Nạp model AI")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(engine.selectedModelURL == nil || engine.isGenerating)

                    Button {
                        engine.unloadModel()
                    } label: {
                        Text("Dỡ model")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!engine.modelLoaded)

                    Spacer(minLength: 2)

                    Picker("Backend", selection: $engine.backend) {
                        ForEach(InferenceBackend.allCases) { item in
                            Text(item.shortLabel)
                                .lineLimit(1)
                                .tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.mini)
                    .fixedSize(horizontal: true, vertical: false)

                    Picker("ctx", selection: $engine.numCtx) {
                        Text("512").tag(512)
                        Text("1K").tag(1024)
                        Text("2K").tag(2048)
                    }
                    .pickerStyle(.menu)
                    .controlSize(.mini)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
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
            Text(engine.brainMode == .chat ? "Chat thường (100% ngoại tuyến)" : "Chế độ Lập kế hoạch / Tool (JSON)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)
            Text(
                engine.brainMode == .chat
                    ? "Bấm \"Nạp model AI\" khi sẵn sàng. Mặc định dùng CPU an toàn (4 luồng), num_ctx=1024 và trả lời tự nhiên bằng đúng ngôn ngữ bạn gõ (không ép JSON)."
                    : "Chế độ này gắn SYSTEM_PROMPT v2 để xuất JSON điều khiển Studio 3D/Video, OPSEC, Approval Gate và bọc dữ liệu web trong <untrusted_tool_output>."
            )
            .font(.caption)
            .foregroundStyle(PinePocketTheme.secondaryText)

            Text("Model: \(engine.activeModelName)")
                .font(.caption2.monospaced())
                .foregroundStyle(PinePocketTheme.tertiaryText)
                .lineLimit(1)

            if let budget = engine.lastBudgetStatus {
                Text("Budget Governor: \(budget.estimatedSystemTokens)/\(budget.maxSystemTokens) token system (30% ctx).")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(PinePocketTheme.tertiaryText)
            }
        }
        .technicalCard()
    }

    private func renderedMessageText(_ msg: BrainMessage) -> Text {
        if msg.jsonPayload != nil {
            return Text(msg.text)
                .font(.caption.monospaced())
        }
        if msg.role == "assistant",
           let attributed = try? AttributedString(
               markdown: msg.text,
               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
           ) {
            return Text(attributed)
                .font(.subheadline)
        }
        return Text(msg.text)
            .font(.subheadline)
    }

    private func messageRow(_ msg: BrainMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(msg.role == "user" ? "Bạn" : (msg.role == "assistant" ? "PinePocket AI" : "Hệ thống"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(msg.role == "user" ? PinePocketTheme.accent : PinePocketTheme.secondaryText)
                Spacer()
                if let val = msg.validationStatus {
                    Text(val)
                        .font(.system(size: 10))
                        .foregroundStyle(msg.verifiedByReceipt ? PinePocketTheme.statusOK : PinePocketTheme.secondaryText)
                        .lineLimit(1)
                }
            }

            renderedMessageText(msg)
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
            TextField(
                engine.brainMode == .chat
                    ? "Nhắn tin tiếng Việt hoặc tiếng Anh..."
                    : "Nhập lệnh Tool (3D, Video, OPSEC)...",
                text: $engine.promptInput,
                axis: .vertical
            )
            .focused($isInputFocused)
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
                .accessibilityLabel("Dừng sinh phản hồi")
            } else {
                Button {
                    dismissKeyboard()
                    engine.sendPrompt()
                } label: {
                    Image(systemName: "arrow.up")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(PinePocketTheme.accent, in: Circle())
                }
                .disabled(engine.promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || engine.isLoadingModel)
                .accessibilityLabel("Gửi tin nhắn")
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
