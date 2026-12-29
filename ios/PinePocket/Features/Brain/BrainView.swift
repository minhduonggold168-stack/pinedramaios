import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Unified Gemini-inspired dark AI experience combining Chat and Task modes in a single canvas.
/// Technical specs (CPU/Metal/num_ctx/RAM) stay hidden inside the left drawer's Settings sheet.
struct BrainView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var engine: LocalBrainEngine
    @ObservedObject var chatStore: ChatSessionStore
    @ObservedObject var modelService: ModelLibraryService
    @ObservedObject var pineDeskClient: PineDeskClient
    @ObservedObject var mcpService: MCPClientService
    @ObservedObject var browserStore: BrowserStore

    @StateObject private var speech = SpeechInputController()
    @State private var showDrawer = false
    @State private var showSettings = false
    @State private var showVideoPicker = false
    @State private var showFilePicker = false
    @State private var pickedVideoItem: PhotosPickerItem?
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @FocusState private var isComposerFocused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            PinePocketTheme.geminiCanvas.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                modePillSwitcher

                if let banner = engine.runtimeBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(PinePocketTheme.geminiAccent)
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.primaryText)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            engine.runtimeBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(PinePocketTheme.secondaryText)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(PinePocketTheme.geminiSurface)
                }

                conversationArea
                floatingComposer
            }
            .onTapGesture {
                if isComposerFocused { isComposerFocused = false }
            }

            if showDrawer {
                Color.black.opacity(0.52)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.2)) { showDrawer = false }
                    }
                leftDrawer
                    .transition(.move(edge: .leading))
            }
        }
        .animation(.easeOut(duration: 0.22), value: showDrawer)
        .onAppear {
            engine.consumePendingBrowserHandoff()
        }
        .sheet(isPresented: $showSettings) {
            AISettingsSheet(
                brainEngine: engine,
                modelService: modelService,
                pineDeskClient: pineDeskClient,
                mcpService: mcpService
            )
        }
        .photosPicker(isPresented: $showVideoPicker, selection: $pickedVideoItem, matching: .videos)
        .onChange(of: pickedVideoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let filename = "clip_\(Int(Date().timeIntervalSince1970)).mp4"
                    let dest = SandboxStorage.shared.exportURL(filename: filename)
                    await Task.detached(priority: .utility) {
                        try? data.write(to: dest, options: .atomic)
                        SandboxStorage.shared.markExcludedFromBackup(dest)
                    }.value
                    engine.addAttachment(ChatAttachment(kind: .video, title: filename, filePath: dest.path))
                }
                pickedVideoItem = nil
            }
        }
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.data, .text, .pdf, .movie, .audio],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                engine.addAttachment(ChatAttachment(kind: .file, title: url.lastPathComponent, filePath: url.path))
            }
        }
        .alert("Tạo sổ tay mới", isPresented: $showNewFolderAlert) {
            TextField("Tên sổ tay", text: $newFolderName)
            Button("Hủy", role: .cancel) { newFolderName = "" }
            Button("Tạo") {
                chatStore.createFolder(name: newFolderName)
                newFolderName = ""
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                isComposerFocused = false
                withAnimation(.easeOut(duration: 0.22)) { showDrawer = true }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Mở lịch sử trò chuyện")

            Spacer()

            Menu {
                ForEach(AIModelChoice.allCases) { choice in
                    Button {
                        engine.selectModelChoice(choice)
                    } label: {
                        HStack {
                            Text(choice.label)
                            if engine.selectedModelChoice == choice {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(engine.selectedModelChoice.label)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.primaryText)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.secondaryText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(PinePocketTheme.geminiPill, in: Capsule())
            }

            Spacer()

            Button {
                engine.startNewChat()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Cuộc trò chuyện mới")
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var modePillSwitcher: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(BrainMode.allCases) { mode in
                    Button {
                        engine.brainMode = mode
                    } label: {
                        Text(mode.labelVI)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(engine.brainMode == mode ? Color.black : PinePocketTheme.secondaryText)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 7)
                            .background(
                                engine.brainMode == mode ? PinePocketTheme.primaryText : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(PinePocketTheme.geminiPill, in: Capsule())

            if engine.brainMode == .task || engine.pendingAttachments.contains(where: { $0.kind == .video }) {
                Button {
                    engine.beatSyncEnabled.toggle()
                } label: {
                    Label("Beat-Sync", systemImage: engine.beatSyncEnabled ? "waveform.badge.checkmark" : "waveform")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(engine.beatSyncEnabled ? Color.black : PinePocketTheme.secondaryText)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            engine.beatSyncEnabled ? PinePocketTheme.geminiAccent : PinePocketTheme.geminiPill,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 8)
    }

    private var conversationArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if engine.messages.isEmpty {
                        welcomeGreeting
                    } else {
                        ForEach(engine.messages) { msg in
                            messageRow(msg)
                                .id(msg.id)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: engine.messages.count) { _, _ in
                if let last = engine.messages.last {
                    withAnimation(.easeOut(duration: 0.18)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var welcomeGreeting: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer(minLength: 48)
            Image(systemName: "sparkles")
                .font(.system(size: 34))
                .foregroundStyle(PinePocketTheme.geminiAccent)

            Text(engine.brainMode == .chat ? "Xin chào, mình là PineRing" : "Bạn muốn giao nhiệm vụ gì?")
                .font(.title.weight(.semibold))
                .foregroundStyle(PinePocketTheme.primaryText)

            Text(engine.brainMode == .chat
                 ? "Hỏi đáp tự nhiên, tóm tắt trang web đang mở hoặc trò chuyện ngay trên máy."
                 : "Mình biến yêu cầu tiếng Việt thành tác vụ cắt video, tạo mô hình 3D hoặc thao tác web.")
                .font(.subheadline)
                .foregroundStyle(PinePocketTheme.secondaryText)

            VStack(spacing: 8) {
                quickSuggestion("Tóm tắt trang web đang mở")
                quickSuggestion("Cắt video dọc 9:16 gửi sang PineDesk PC")
                quickSuggestion("Dựng cảnh 3D thành phố hoàng hôn trên PineDesk PC")
                quickSuggestion("Dựng phim 3D Minecraft 4 cảnh trên PineDesk PC")
                quickSuggestion("Dựng video Style-Morph 5 chiều trên PineDesk PC")
                quickSuggestion("Dựng phim 3D Minecraft Cổng Nether trên PineDesk PC")
                quickSuggestion("Biến video đính kèm thành Style-Morph Noir vs Neon trên PC")
                quickSuggestion("Dựng Lâu đài Hoàng Hôn 3D trên PineDesk PC")
                quickSuggestion("Biến video thành 4 phong cách (Manga/Van Gogh/Cyber/Matrix)")
                quickSuggestion("Dựng phim 3D Element Animation 4 cảnh Cycles OptiX 720p trên PC")
                quickSuggestion("Dựng cảnh đêm làng Minecraft có Skeleton lồng ngực 3D trên PC")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quickSuggestion(_ text: String) -> some View {
        Button {
            engine.promptInput = text
            if text.contains("video") || text.contains("3D") || text.contains("phim") || text.contains("Minecraft") || text.contains("Style-Morph") || text.contains("Nether") || text.contains("Noir") || text.contains("Lâu đài") || text.contains("phong cách") || text.contains("Cycles") || text.contains("Element") || text.contains("Skeleton") || text.contains("720p") {
                engine.brainMode = .task
            }
        } label: {
            HStack {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                Image(systemName: "arrow.up.left")
                    .font(.caption)
                    .foregroundStyle(PinePocketTheme.secondaryText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func messageRow(_ msg: BrainMessage) -> some View {
        if msg.role == "user" {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if !msg.attachments.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(msg.attachments) { att in
                                Label(att.title, systemImage: iconForAttachment(att.kind))
                                    .font(.caption2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(PinePocketTheme.geminiPill, in: Capsule())
                            }
                        }
                    }
                    Text(msg.text)
                        .font(.body)
                        .foregroundStyle(PinePocketTheme.primaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PinePocketTheme.geminiUserBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(PinePocketTheme.geminiAccent)
                        .padding(.top, 3)

                    Text(msg.text.isEmpty ? "Đang suy nghĩ..." : msg.text)
                        .font(.body)
                        .foregroundStyle(PinePocketTheme.primaryText)
                        .textSelection(.enabled)
                }

                if let job = msg.job {
                    jobProgressCard(job)
                        .padding(.leading, 26)
                }

                if msg.actionKind == "missing_local_model" {
                    HStack(spacing: 8) {
                        Button("Mở Cài đặt") {
                            showSettings = true
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Mở Kho") {
                            appState.selectedTab = .vault
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.leading, 26)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func jobProgressCard(_ job: TaskJobProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(jobTitle(job.jobType), systemImage: jobIcon(job.jobType))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PinePocketTheme.geminiAccent)
                Spacer()
                Text(jobStatusText(job))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(jobStatusColor(job.status))
            }

            if job.status == .running || job.status == .completed {
                ProgressView(value: job.progress)
                    .tint(job.status == .completed ? PinePocketTheme.statusOK : PinePocketTheme.geminiAccent)
            }

            if let note = job.note, !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(PinePocketTheme.secondaryText)
            }

            HStack {
                if job.jobType == "3d_scene_job" && job.status == .completed,
                   let out = job.outputURL,
                   FileManager.default.fileExists(atPath: out.path) {
                    Button("Mở trong Studio") {
                        appState.openStudio3D(out)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if job.jobType == "video_edit_job" && job.status == .completed,
                          let out = job.outputURL,
                          FileManager.default.fileExists(atPath: out.path) {
                    Button("Xem video") {
                        appState.openStudioVideo(out)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if job.status == .needsPC {
                    Button("Mở Tab PC") {
                        appState.selectedTab = .pc
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                if job.target == "pinedesk_pc" && !job.id.hasPrefix("err_") && !job.id.hasPrefix("off_") && !job.id.hasPrefix("local_") {
                    Button {
                        engine.verifyJobArtifacts(job)
                    } label: {
                        Label("Kiểm tệp", systemImage: "checkmark.shield")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if job.target == "pinedesk_pc" && job.status == .completed && job.jobType == "3d_scene_job" {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button("+1.0s chuyển làn") {
                            engine.tweakJob(job, paramsPatch: ["lane_change_start_s": 1.8], label: "+1.0s")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        Button("Hoàng hôn") {
                            engine.tweakJob(job, topLevelFields: ["lighting_mood": "dusk"], label: "Dusk")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        Button("Ban đêm") {
                            engine.tweakJob(job, topLevelFields: ["lighting_mood": "night"], label: "Night")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            } else if job.target == "pinedesk_pc" && job.status == .completed && job.jobType == "video_edit_job" {
                HStack(spacing: 6) {
                    Button("Cắt 2 beat") {
                        engine.tweakJob(job, topLevelFields: ["cut_every_n_beats": 2, "aspect": "9:16"], label: "2-beat")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("Cắt 4 beat") {
                        engine.tweakJob(job, topLevelFields: ["cut_every_n_beats": 4, "aspect": "9:16"], label: "4-beat")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(12)
        .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.7))
    }

    private var floatingComposer: some View {
        VStack(spacing: 8) {
            if !engine.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(engine.pendingAttachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: iconForAttachment(att.kind))
                                    .font(.caption2)
                                Text(att.title)
                                    .font(.caption2)
                                    .lineLimit(1)
                                Button {
                                    engine.removeAttachment(att.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                }
                            }
                            .foregroundStyle(PinePocketTheme.primaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(PinePocketTheme.geminiPill, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button {
                        showVideoPicker = true
                    } label: {
                        Label("Đính kèm video", systemImage: "video")
                    }
                    Button {
                        showFilePicker = true
                    } label: {
                        Label("Đính kèm tệp", systemImage: "doc")
                    }
                    Button {
                        Task {
                            if let ctx = await browserStore.captureActivePageContext() {
                                engine.addAttachment(ChatAttachment(
                                    kind: .webPage,
                                    title: ctx.title.isEmpty ? "Trang web" : ctx.title,
                                    urlString: ctx.url,
                                    contentPreview: ctx.content
                                ))
                            } else {
                                appState.showToast("Chưa có trang web đang mở.")
                            }
                        }
                    } label: {
                        Label("Trang web đang mở", systemImage: "safari")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(PinePocketTheme.primaryText)
                        .frame(width: 36, height: 36)
                        .background(PinePocketTheme.geminiPill, in: Circle())
                }

                TextField(engine.brainMode == .chat ? "Hỏi PineRing..." : "Mô tả nhiệm vụ...", text: $engine.promptInput, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($isComposerFocused)
                    .font(.body)
                    .foregroundStyle(PinePocketTheme.primaryText)
                    .padding(.vertical, 7)

                Button {
                    speech.toggleListening { spoken in
                        engine.promptInput = spoken
                    }
                } label: {
                    Image(systemName: speech.isListening ? "waveform" : "mic")
                        .font(.body.weight(.medium))
                        .foregroundStyle(speech.isListening ? PinePocketTheme.statusDanger : PinePocketTheme.secondaryText)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("Nhập bằng giọng nói")

                if engine.isGenerating {
                    Button {
                        engine.stopGeneration()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.statusDanger)
                            .frame(width: 36, height: 36)
                            .background(PinePocketTheme.geminiPill, in: Circle())
                    }
                } else {
                    Button {
                        isComposerFocused = false
                        speech.stopListening()
                        engine.sendPrompt()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.body.weight(.bold))
                            .foregroundStyle(Color.black)
                            .frame(width: 36, height: 36)
                            .background(PinePocketTheme.geminiAccent, in: Circle())
                    }
                    .disabled(engine.promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && engine.pendingAttachments.isEmpty)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(PinePocketTheme.geminiSurface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.8))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private var leftDrawer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PineRing")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(PinePocketTheme.primaryText)
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showDrawer = false }
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(PinePocketTheme.secondaryText)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(PinePocketTheme.secondaryText)
                TextField("Tìm kiếm trò chuyện", text: $chatStore.searchQuery)
                    .font(.subheadline)
                    .foregroundStyle(PinePocketTheme.primaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(PinePocketTheme.geminiPill, in: Capsule())

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Sổ tay")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PinePocketTheme.secondaryText)
                    Spacer()
                    Button {
                        showNewFolderAlert = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.geminiAccent)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        folderChip(title: "Tất cả", isSelected: chatStore.selectedFolderID == nil) {
                            chatStore.selectedFolderID = nil
                        }
                        ForEach(chatStore.folders) { folder in
                            folderChip(title: folder.name, isSelected: chatStore.selectedFolderID == folder.id) {
                                chatStore.selectedFolderID = folder.id
                            }
                        }
                    }
                }
            }

            Text("Gần đây")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PinePocketTheme.secondaryText)

            List {
                ForEach(chatStore.filteredSessions) { session in
                    Button {
                        engine.loadSession(session)
                        withAnimation(.easeOut(duration: 0.2)) { showDrawer = false }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title)
                                .font(.subheadline)
                                .foregroundStyle(PinePocketTheme.primaryText)
                                .lineLimit(1)
                            Text(session.updatedAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(PinePocketTheme.tertiaryText)
                        }
                    }
                    .listRowBackground(session.id == chatStore.activeSessionID ? PinePocketTheme.geminiPill : Color.clear)
                    .swipeActions {
                        Button("Xóa", role: .destructive) {
                            chatStore.deleteSession(session.id)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)

            Divider().background(Color.white.opacity(0.08))

            Button {
                showDrawer = false
                showSettings = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "gearshape")
                    Text("Cài đặt")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                .foregroundStyle(PinePocketTheme.primaryText)
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(width: 286)
        .frame(maxHeight: .infinity)
        .background(PinePocketTheme.geminiSurface)
    }

    private func folderChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(isSelected ? Color.black : PinePocketTheme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? PinePocketTheme.geminiAccent : PinePocketTheme.geminiPill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconForAttachment(_ kind: ChatAttachmentKind) -> String {
        switch kind {
        case .video: return "video.fill"
        case .file: return "doc.fill"
        case .webPage: return "safari.fill"
        }
    }

    private func jobTitle(_ jobType: String) -> String {
        switch jobType {
        case "video_edit_job": return "Nhiệm vụ Video"
        case "3d_scene_job": return "Nhiệm vụ 3D"
        default: return "Thao tác Web"
        }
    }

    private func jobIcon(_ jobType: String) -> String {
        switch jobType {
        case "video_edit_job": return "film"
        case "3d_scene_job": return "cube"
        default: return "safari"
        }
    }

    private func jobStatusText(_ job: TaskJobProgress) -> String {
        switch job.status {
        case .queued: return "Đang chờ"
        case .running: return "\(job.percentInt)%"
        case .completed:
            if (job.jobType == "3d_scene_job" || job.jobType == "video_edit_job") {
                if let out = job.outputURL, FileManager.default.fileExists(atPath: out.path) {
                    return "100%"
                }
                return "Thiếu tệp"
            }
            return "100%"
        case .failed: return "Lỗi"
        case .needsPC: return "Cần PC"
        }
    }

    private func jobStatusColor(_ status: TaskJobStatus) -> Color {
        switch status {
        case .completed: return PinePocketTheme.statusOK
        case .failed: return PinePocketTheme.statusDanger
        case .needsPC: return PinePocketTheme.statusWarn
        default: return PinePocketTheme.geminiAccent
        }
    }
}
