import Foundation

/// Connects PineRing iOS directly to `PineDesk PC` over Tailscale (`100.x.y.z`) or local LAN.
/// Auth tokens are stored strictly in device-only Keychain and are never hardcoded or logged.
@MainActor
final class PineDeskClient: ObservableObject {
    private static let hostKey = "pinering.pinedesk.host"
    private static let portKey = "pinering.pinedesk.port"
    private static let rustDeskIDKey = "pinering.pinedesk.rustdesk_id"
    private static let tokenAccount = "pinering.pinedesk.auth_token"

    @Published var host: String
    @Published var port: Int
    @Published var rustDeskID: String
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var statusMessage: String = "Chưa kết nối máy tính"
    @Published private(set) var hasSavedToken: Bool = false
    @Published var activeJobs: [TaskJobProgress] = []

    private var pollTasks: [String: Task<Void, Never>] = [:]

    init() {
        self.host = UserDefaults.standard.string(forKey: Self.hostKey) ?? ""
        let savedPort = UserDefaults.standard.integer(forKey: Self.portKey)
        self.port = (1...65535).contains(savedPort) ? savedPort : 8765
        self.rustDeskID = UserDefaults.standard.string(forKey: Self.rustDeskIDKey) ?? ""
        self.hasSavedToken = KeychainStore.hasValue(account: Self.tokenAccount)
    }

    var isConfigured: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var baseURL: URL? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { return nil }
        if cleanHost.hasPrefix("http://") || cleanHost.hasPrefix("https://") {
            return URL(string: cleanHost)
        }
        return URL(string: "http://\(cleanHost):\(port)")
    }

    func webSocketURL(path: String) -> URL? {
        guard let httpBase = baseURL,
              var comps = URLComponents(url: httpBase, resolvingAgainstBaseURL: false) else {
            return nil
        }
        comps.scheme = (httpBase.scheme == "https") ? "wss" : "ws"
        comps.path = path.hasPrefix("/") ? path : "/\(path)"
        return comps.url
    }

    func saveConfiguration(host: String, port: Int, rustDeskID: String, tokenInput: String?) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPort = (1...65535).contains(port) ? port : 8765
        let cleanRustDesk = rustDeskID.trimmingCharacters(in: .whitespacesAndNewlines)

        self.host = cleanHost
        self.port = validPort
        self.rustDeskID = cleanRustDesk

        UserDefaults.standard.set(cleanHost, forKey: Self.hostKey)
        UserDefaults.standard.set(validPort, forKey: Self.portKey)
        UserDefaults.standard.set(cleanRustDesk, forKey: Self.rustDeskIDKey)

        if let token = tokenInput?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            _ = KeychainStore.save(account: Self.tokenAccount, value: token)
        }
        hasSavedToken = KeychainStore.hasValue(account: Self.tokenAccount)
    }

    func clearConfiguration() {
        host = ""
        port = 8765
        rustDeskID = ""
        isConnected = false
        statusMessage = "Đã xóa cấu hình máy tính"
        UserDefaults.standard.removeObject(forKey: Self.hostKey)
        UserDefaults.standard.removeObject(forKey: Self.portKey)
        UserDefaults.standard.removeObject(forKey: Self.rustDeskIDKey)
        _ = KeychainStore.delete(account: Self.tokenAccount)
        hasSavedToken = false
    }

    func currentToken() -> String? {
        KeychainStore.read(account: Self.tokenAccount)
    }

    private func authorizedRequest(url: URL, method: String = "GET", timeout: TimeInterval = 10) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let token = currentToken(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    func testConnection() async -> Bool {
        guard let base = baseURL else {
            isConnected = false
            statusMessage = "Vui lòng nhập IP Tailscale (100.x.y.z) hoặc IP LAN."
            return false
        }
        let url = base.appendingPathComponent("health")
        let req = authorizedRequest(url: url, method: "GET", timeout: 5)
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                isConnected = true
                statusMessage = "Đã kết nối PineDesk (\(host):\(port))"
                return true
            }
            isConnected = false
            statusMessage = "Máy tính phản hồi không hợp lệ."
            return false
        } catch {
            isConnected = false
            statusMessage = "Không tới được PineDesk (\(host):\(port))."
            return false
        }
    }

    func sendRemoteChat(prompt: String, systemPrompt: String = "") async throws -> String {
        guard let base = baseURL else {
            throw NSError(domain: "com.pinering.pinedesk", code: 400, userInfo: [NSLocalizedDescriptionKey: "Chưa cấu hình IP PineDesk PC."])
        }
        let url = base.appendingPathComponent("api/chat")
        var req = authorizedRequest(url: url, method: "POST", timeout: 60)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "prompt": prompt,
            "system": systemPrompt
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "com.pinering.pinedesk", code: 502, userInfo: [NSLocalizedDescriptionKey: "PineDesk PC không phản hồi chat."])
        }
        isConnected = true
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let reply = (obj["reply"] as? String) ?? (obj["text"] as? String) ?? (obj["response"] as? String) {
            return reply
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    func dispatchBackgroundJob(
        title: String,
        jobType: String,
        recipeJSON: String,
        onUpdate: @escaping (TaskJobProgress) -> Void,
        onCompleted: @escaping (TaskJobProgress) -> Void
    ) async -> TaskJobProgress {
        LocalNotificationService.requestPermissionIfNeeded()

        guard let base = baseURL else {
            let needsPC = TaskJobProgress(
                id: "local_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .needsPC,
                progress: 0,
                recipeJSON: recipeJSON,
                target: "pinedesk_pc",
                outputPath: nil,
                note: "Chưa kết nối PineDesk PC. iOS không chạy render nền 10 phút–1 tiếng; hãy thêm IP Tailscale (100.x.y.z) trong Cài đặt hoặc Tab PC.",
                updatedAt: Date()
            )
            return needsPC
        }

        let jobURL = base.appendingPathComponent("api/jobs")
        var req = authorizedRequest(url: jobURL, method: "POST", timeout: 15)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "title": title,
            "job_type": jobType,
            "recipe_json": recipeJSON
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let remoteID = (obj["job_id"] as? String) ?? (obj["id"] as? String) else {
                return TaskJobProgress(
                    id: "err_\(UUID().uuidString.prefix(8))",
                    title: title,
                    jobType: jobType,
                    status: .failed,
                    progress: 0,
                    recipeJSON: recipeJSON,
                    target: "pinedesk_pc",
                    outputPath: nil,
                    note: "PineDesk PC từ chối nhiệm vụ. Kiểm tra dịch vụ đang chạy trên PC.",
                    updatedAt: Date()
                )
            }

            isConnected = true
            let job = TaskJobProgress(
                id: remoteID,
                title: title,
                jobType: jobType,
                status: .running,
                progress: 0.05,
                recipeJSON: recipeJSON,
                target: "pinedesk_pc",
                outputPath: nil,
                note: "Đang xử lý nền trên PineDesk PC...",
                updatedAt: Date()
            )
            upsertJob(job)
            startPolling(job: job, baseURL: base, onUpdate: onUpdate, onCompleted: onCompleted)
            return job
        } catch {
            isConnected = false
            return TaskJobProgress(
                id: "off_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .needsPC,
                progress: 0,
                recipeJSON: recipeJSON,
                target: "pinedesk_pc",
                outputPath: nil,
                note: "Chưa kết nối được PineDesk PC (\(host):\(port)). iOS không chạy render dài trong nền — vui lòng bật Tailscale và kết nối PC.",
                updatedAt: Date()
            )
        }
    }

    private func upsertJob(_ job: TaskJobProgress) {
        if let idx = activeJobs.firstIndex(where: { $0.id == job.id }) {
            activeJobs[idx] = job
        } else {
            activeJobs.insert(job, at: 0)
        }
    }

    private func startPolling(
        job: TaskJobProgress,
        baseURL: URL,
        onUpdate: @escaping (TaskJobProgress) -> Void,
        onCompleted: @escaping (TaskJobProgress) -> Void
    ) {
        pollTasks[job.id]?.cancel()
        pollTasks[job.id] = Task { [weak self] in
            var current = job
            let statusURL = baseURL.appendingPathComponent("api/jobs/\(job.id)")
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                guard let self else { break }
                let req = self.authorizedRequest(url: statusURL, method: "GET", timeout: 10)
                guard let (data, response) = try? await URLSession.shared.data(for: req),
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                let rawProgress = (obj["progress"] as? Double) ?? current.progress
                current.progress = rawProgress > 1.0 ? min(1.0, rawProgress / 100.0) : max(0.0, min(1.0, rawProgress))
                let rawStatus = ((obj["status"] as? String) ?? "running").lowercased()
                current.note = (obj["message"] as? String) ?? current.note
                current.updatedAt = Date()

                if rawStatus == "completed" || rawStatus == "done" || current.progress >= 1.0 {
                    current.progress = 1.0
                    current.status = .completed
                    if let dlPath = obj["output_url"] as? String {
                        let downloaded = await self.downloadOutput(pathOrURL: dlPath, baseURL: baseURL, jobType: current.jobType, jobID: current.id)
                        current.outputPath = downloaded?.path
                    }
                    self.upsertJob(current)
                    onUpdate(current)
                    onCompleted(current)
                    LocalNotificationService.notifyJobCompleted(
                        title: "Hoàn tất trên PineDesk",
                        body: "\(current.title) đã xong 100% và sẵn sàng trong Studio.",
                        identifier: current.id
                    )
                    self.pollTasks[current.id] = nil
                    break
                } else if rawStatus == "failed" || rawStatus == "error" {
                    current.status = .failed
                    self.upsertJob(current)
                    onUpdate(current)
                    LocalNotificationService.notifyJobCompleted(
                        title: "Tác vụ không thành công",
                        body: current.note ?? current.title,
                        identifier: current.id
                    )
                    self.pollTasks[current.id] = nil
                    break
                } else {
                    current.status = .running
                    self.upsertJob(current)
                    onUpdate(current)
                }
            }
        }
    }

    private func downloadOutput(pathOrURL: String, baseURL: URL, jobType: String, jobID: String) async -> URL? {
        let targetURL: URL?
        if pathOrURL.hasPrefix("http://") || pathOrURL.hasPrefix("https://") {
            targetURL = URL(string: pathOrURL)
        } else {
            let trimmed = pathOrURL.hasPrefix("/") ? String(pathOrURL.dropFirst()) : pathOrURL
            targetURL = baseURL.appendingPathComponent(trimmed)
        }
        guard let targetURL else { return nil }
        let req = authorizedRequest(url: targetURL, method: "GET", timeout: 120)
        guard let (tempURL, response) = try? await URLSession.shared.download(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        let suggested = response.suggestedFilename ?? (jobType == "3d_scene_job" ? "scene_\(jobID).usdz" : "render_\(jobID).mp4")
        let dest = jobType == "3d_scene_job"
            ? SandboxStorage.shared.model3DURL(filename: suggested)
            : SandboxStorage.shared.exportURL(filename: suggested)
        let moved = await Task.detached(priority: .utility) { () -> URL? in
            let fm = FileManager.default
            try? fm.removeItem(at: dest)
            do {
                try fm.moveItem(at: tempURL, to: dest)
                SandboxStorage.shared.markExcludedFromBackup(dest)
                return dest
            } catch {
                return nil
            }
        }.value
        return moved
    }
}
