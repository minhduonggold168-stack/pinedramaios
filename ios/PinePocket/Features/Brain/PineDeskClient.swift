import Foundation

struct PineDeskUploadResult: Equatable {
    let uploadID: String
    let filename: String
    let sizeBytes: Int64
}

struct PineDeskJobArtifact: Identifiable, Equatable {
    var id: String { filename }
    let filename: String
    let kind: String
    let sizeBytes: Int64
    let downloadURL: String
}

enum PineDeskClientError: LocalizedError {
    case notConfigured
    case httpError(status: Int, serverMessage: String?)
    case timeout(seconds: Int)
    case network(host: String, port: Int, detail: String)
    case invalidResponse(detail: String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Chưa cấu hình IP PineDesk PC. Vào Kho → Kết nối máy tính để nhập IP Tailscale/LAN."
        case .httpError(let status, let serverMessage):
            let extra = (serverMessage?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            switch status {
            case 401:
                return "Lỗi xác thực (HTTP 401): Sai mã kết nối PineDesk. Kiểm tra lại Mã ghép đôi trong Kho → Kết nối máy tính."
            case 403:
                return "Bị từ chối truy cập (HTTP 403): PineDesk PC chỉ nhận kết nối qua LAN hoặc Tailscale."
            case 404:
                return "Không tìm thấy endpoint (HTTP 404): Hãy kiểm tra bản PineDesk PC v1.1 đang chạy."
            case 504:
                return "Hết thời gian chờ Ollama trên PC (HTTP 504): \(extra ?? "Máy tính đang nạp mô hình chậm (cold start), thử gửi lại sau ít giây.")"
            case 500, 502, 503:
                return "Lỗi máy chủ PineDesk PC (HTTP \(status)): \(extra ?? "Dịch vụ Ollama hoặc worker gặp sự cố.")"
            default:
                return "PineDesk PC trả lỗi HTTP \(status)\(extra.map { ": \($0)" } ?? ".")"
            }
        case .timeout(let seconds):
            return "Hết thời gian chờ phản hồi từ PineDesk PC (timeout \(seconds)s). Nếu Ollama đang cold-start, vui lòng thử lại."
        case .network(let host, let port, let detail):
            return "Không tới được PineDesk PC (\(host):\(port)): \(detail). Kiểm tra Tailscale/LAN và Firewall cổng \(port)."
        case .invalidResponse(let detail):
            return "Phản hồi không hợp lệ từ PineDesk PC: \(detail)"
        }
    }
}

/// Single source of truth for PineDesk PC configuration & connection state shared across
/// `Kho → Kết nối máy tính`, `Tab PC`, `Chat`, `Nhiệm vụ`, and `Cài đặt`.
/// Auth tokens are normalized (`PD-XXXX-XXXX-XXXX`) and stored strictly in Keychain (never logged).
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
    @Published private(set) var lastErrorDetail: String?
    @Published private(set) var hasSavedToken: Bool = false
    @Published var activeJobs: [TaskJobProgress] = []

    private var pollTasks: [String: Task<Void, Never>] = [:]
    private lazy var aiURLSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 240
        cfg.timeoutIntervalForResource = 260
        return URLSession(configuration: cfg)
    }()

    init() {
        self.host = UserDefaults.standard.string(forKey: Self.hostKey) ?? ""
        let savedPort = UserDefaults.standard.integer(forKey: Self.portKey)
        self.port = (1...65535).contains(savedPort) ? savedPort : 8765
        self.rustDeskID = UserDefaults.standard.string(forKey: Self.rustDeskIDKey) ?? ""
        // Silently normalize any legacy spaced/compact token already saved in Keychain.
        if let existing = KeychainStore.read(account: Self.tokenAccount), !existing.isEmpty {
            let norm = Self.normalizePairingToken(existing)
            if norm != existing && !norm.isEmpty {
                _ = KeychainStore.save(account: Self.tokenAccount, value: norm)
            }
        }
        self.hasSavedToken = KeychainStore.hasValue(account: Self.tokenAccount)
    }

    static func normalizePairingToken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return "" }
        let compact = trimmed.filter { $0.isLetter || $0.isNumber }
        if compact.count == 14 && compact.hasPrefix("PD") {
            let p1 = compact.index(compact.startIndex, offsetBy: 2)
            let p2 = compact.index(p1, offsetBy: 4)
            let p3 = compact.index(p2, offsetBy: 4)
            return "PD-\(compact[p1..<p2])-\(compact[p2..<p3])-\(compact[p3...])"
        }
        return trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }

    static func looksLikePairingToken(_ text: String) -> Bool {
        let norm = normalizePairingToken(text)
        return norm.hasPrefix("PD-") && norm.count == 17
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

    func updateConnectionState(connected: Bool, message: String, errorDetail: String? = nil) {
        isConnected = connected
        statusMessage = message
        lastErrorDetail = errorDetail
    }

    func saveConfiguration(host: String, port: Int, rustDeskID: String, tokenInput: String?) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPort = (1...65535).contains(port) ? port : 8765
        let cleanRustDesk = rustDeskID.trimmingCharacters(in: .whitespacesAndNewlines)

        self.host = cleanHost
        self.port = validPort
        self.rustDeskID = cleanRustDesk
        self.lastErrorDetail = nil

        UserDefaults.standard.set(cleanHost, forKey: Self.hostKey)
        UserDefaults.standard.set(validPort, forKey: Self.portKey)
        UserDefaults.standard.set(cleanRustDesk, forKey: Self.rustDeskIDKey)

        if let token = tokenInput?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            let normalized = Self.normalizePairingToken(token)
            _ = KeychainStore.save(account: Self.tokenAccount, value: normalized)
        }
        hasSavedToken = KeychainStore.hasValue(account: Self.tokenAccount)
    }

    func clearConfiguration() {
        host = ""
        port = 8765
        rustDeskID = ""
        isConnected = false
        lastErrorDetail = nil
        statusMessage = "Đã xóa cấu hình máy tính"
        UserDefaults.standard.removeObject(forKey: Self.hostKey)
        UserDefaults.standard.removeObject(forKey: Self.portKey)
        UserDefaults.standard.removeObject(forKey: Self.rustDeskIDKey)
        _ = KeychainStore.delete(account: Self.tokenAccount)
        hasSavedToken = false
    }

    func currentToken() -> String? {
        guard let raw = KeychainStore.read(account: Self.tokenAccount) else { return nil }
        let norm = Self.normalizePairingToken(raw)
        return norm.isEmpty ? nil : norm
    }

    private func authorizedRequest(url: URL, method: String = "GET", timeout: TimeInterval = 10) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let token = currentToken(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func extractServerError(from data: Data) -> String? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = (obj["error"] as? String) ?? (obj["message"] as? String),
           !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return err
        }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : String(text.prefix(180))
    }

    private func mapNetworkError(_ error: Error, timeoutSecs: Int) -> PineDeskClientError {
        if let pdErr = error as? PineDeskClientError {
            return pdErr
        }
        if let urlErr = error as? URLError {
            if urlErr.code == .timedOut {
                return .timeout(seconds: timeoutSecs)
            }
            return .network(host: host, port: port, detail: urlErr.localizedDescription)
        }
        return .network(host: host, port: port, detail: error.localizedDescription)
    }

    func testConnection() async -> Bool {
        guard let base = baseURL else {
            updateConnectionState(connected: false, message: PineDeskClientError.notConfigured.localizedDescription)
            return false
        }
        let url = base.appendingPathComponent("health")
        let req = authorizedRequest(url: url, method: "GET", timeout: 8)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                let err = PineDeskClientError.invalidResponse(detail: "Thiếu phản hồi HTTP")
                updateConnectionState(connected: false, message: err.localizedDescription, errorDetail: err.localizedDescription)
                return false
            }
            if (200...299).contains(http.statusCode) {
                updateConnectionState(connected: true, message: "Đã kết nối PineDesk (\(host):\(port))")
                return true
            }
            let err = PineDeskClientError.httpError(status: http.statusCode, serverMessage: extractServerError(from: data))
            updateConnectionState(connected: false, message: err.localizedDescription, errorDetail: err.localizedDescription)
            return false
        } catch {
            let err = mapNetworkError(error, timeoutSecs: 8)
            updateConnectionState(connected: false, message: err.localizedDescription, errorDetail: err.localizedDescription)
            return false
        }
    }

    func sendRemoteChat(prompt: String, systemPrompt: String = "", mode: String = "director") async throws -> String {
        guard let base = baseURL else {
            throw PineDeskClientError.notConfigured
        }
        let url = base.appendingPathComponent("api/chat")
        var req = authorizedRequest(url: url, method: "POST", timeout: 240)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "prompt": prompt,
            "system": systemPrompt,
            "mode": mode
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await aiURLSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw PineDeskClientError.invalidResponse(detail: "Thiếu phản hồi HTTP")
            }
            guard (200...299).contains(http.statusCode) else {
                let err = PineDeskClientError.httpError(
                    status: http.statusCode,
                    serverMessage: extractServerError(from: data)
                )
                updateConnectionState(connected: http.statusCode != 401, message: err.localizedDescription, errorDetail: err.localizedDescription)
                throw err
            }
            updateConnectionState(connected: true, message: "Đã kết nối PineDesk (\(host):\(port))")
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let reply = (obj["reply"] as? String) ?? (obj["text"] as? String) ?? (obj["response"] as? String) {
                return reply
            }
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            let mapped = mapNetworkError(error, timeoutSecs: 240)
            updateConnectionState(connected: false, message: mapped.localizedDescription, errorDetail: mapped.localizedDescription)
            throw mapped
        }
    }

    /// Streams a real local video/audio file directly from disk to `POST /api/uploads` (up to 250 MiB).
    /// Avoids loading large footage into iPhone 11 RAM.
    func uploadFootage(fileURL: URL) async throws -> PineDeskUploadResult {
        guard let base = baseURL else {
            throw PineDeskClientError.notConfigured
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            throw PineDeskClientError.invalidResponse(detail: "Tệp nguồn không tồn tại trên iPhone: \(fileURL.lastPathComponent)")
        }
        let fileSize = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard fileSize > 0 else {
            throw PineDeskClientError.invalidResponse(detail: "Tệp nguồn rỗng (0 byte): \(fileURL.lastPathComponent)")
        }
        guard fileSize <= 250 * 1024 * 1024 else {
            throw PineDeskClientError.invalidResponse(detail: "Tệp vượt quá giới hạn upload 250 MiB của PineDesk PC.")
        }

        let safeName = Self.sanitizeUploadFilename(fileURL.lastPathComponent)
        let url = base.appendingPathComponent("api/uploads")
        var req = authorizedRequest(url: url, method: "POST", timeout: 300)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(safeName, forHTTPHeaderField: "X-Filename")
        req.setValue(String(fileSize), forHTTPHeaderField: "Content-Length")

        do {
            let (data, response) = try await aiURLSession.upload(for: req, fromFile: fileURL)
            guard let http = response as? HTTPURLResponse else {
                throw PineDeskClientError.invalidResponse(detail: "Thiếu phản hồi HTTP khi upload.")
            }
            guard (200...299).contains(http.statusCode) else {
                throw PineDeskClientError.httpError(status: http.statusCode, serverMessage: extractServerError(from: data))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["ok"] as? Bool) == true,
                  let savedFilename = obj["filename"] as? String,
                  !savedFilename.isEmpty else {
                throw PineDeskClientError.invalidResponse(detail: "PineDesk PC không xác nhận tệp đã upload.")
            }
            let uploadID = (obj["upload_id"] as? String) ?? ""
            let serverBytes = (obj["size_bytes"] as? NSNumber)?.int64Value ?? fileSize
            return PineDeskUploadResult(uploadID: uploadID, filename: savedFilename, sizeBytes: serverBytes)
        } catch {
            throw mapNetworkError(error, timeoutSecs: 300)
        }
    }

    func fetchJobPreview(jobID: String) async throws -> [PineDeskJobArtifact] {
        guard let base = baseURL else {
            throw PineDeskClientError.notConfigured
        }
        let url = base.appendingPathComponent("api/jobs/\(jobID)/preview")
        let req = authorizedRequest(url: url, method: "GET", timeout: 15)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw PineDeskClientError.invalidResponse(detail: "Thiếu phản hồi HTTP")
            }
            guard (200...299).contains(http.statusCode) else {
                throw PineDeskClientError.httpError(status: http.statusCode, serverMessage: extractServerError(from: data))
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawArts = obj["artifacts"] as? [[String: Any]] else {
                return []
            }
            return rawArts.compactMap { item in
                guard let name = item["filename"] as? String,
                      let dl = item["download_url"] as? String else { return nil }
                let size = (item["size_bytes"] as? NSNumber)?.int64Value ?? 0
                guard size > 0 else { return nil }
                return PineDeskJobArtifact(
                    filename: name,
                    kind: (item["kind"] as? String) ?? "",
                    sizeBytes: size,
                    downloadURL: dl
                )
            }
        } catch {
            throw mapNetworkError(error, timeoutSecs: 15)
        }
    }

    func tweakJob(
        jobID: String,
        title: String,
        jobType: String,
        paramsPatch: [String: Any] = [:],
        topLevelFields: [String: Any] = [:],
        onUpdate: @escaping (TaskJobProgress) -> Void,
        onCompleted: @escaping (TaskJobProgress) -> Void
    ) async -> TaskJobProgress {
        LocalNotificationService.requestPermissionIfNeeded()
        guard let base = baseURL else {
            return TaskJobProgress(
                id: "err_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .needsPC,
                progress: 0,
                recipeJSON: "{}",
                target: "pinedesk_pc",
                outputPath: nil,
                note: PineDeskClientError.notConfigured.localizedDescription,
                updatedAt: Date()
            )
        }
        var payload: [String: Any] = topLevelFields
        if !paramsPatch.isEmpty {
            payload["params_patch"] = paramsPatch
        }
        let bodyData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let url = base.appendingPathComponent("api/jobs/\(jobID)/tweak")
        var req = authorizedRequest(url: url, method: "POST", timeout: 20)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let err = PineDeskClientError.httpError(status: status, serverMessage: extractServerError(from: data))
                return TaskJobProgress(
                    id: "err_\(UUID().uuidString.prefix(8))",
                    title: title,
                    jobType: jobType,
                    status: .failed,
                    progress: 0,
                    recipeJSON: String(data: bodyData, encoding: .utf8) ?? "{}",
                    target: "pinedesk_pc",
                    outputPath: nil,
                    note: err.localizedDescription,
                    updatedAt: Date()
                )
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newJobID = obj["job_id"] as? String else {
                return TaskJobProgress(
                    id: "err_\(UUID().uuidString.prefix(8))",
                    title: title,
                    jobType: jobType,
                    status: .failed,
                    progress: 0,
                    recipeJSON: String(data: bodyData, encoding: .utf8) ?? "{}",
                    target: "pinedesk_pc",
                    outputPath: nil,
                    note: "PineDesk PC trả về thiếu job_id mới sau khi tweak.",
                    updatedAt: Date()
                )
            }
            let mergedStr: String
            if let merged = obj["merged_recipe"],
               let mdata = try? JSONSerialization.data(withJSONObject: merged),
               let mstr = String(data: mdata, encoding: .utf8) {
                mergedStr = mstr
            } else {
                mergedStr = String(data: bodyData, encoding: .utf8) ?? "{}"
            }
            let job = TaskJobProgress(
                id: newJobID,
                title: title,
                jobType: jobType,
                status: .running,
                progress: 0.05,
                recipeJSON: mergedStr,
                target: "pinedesk_pc",
                outputPath: nil,
                note: "Đang render bản chỉnh tham số A/B trên PineDesk PC...",
                updatedAt: Date()
            )
            upsertJob(job)
            startPolling(job: job, baseURL: base, onUpdate: onUpdate, onCompleted: onCompleted)
            return job
        } catch {
            let mapped = mapNetworkError(error, timeoutSecs: 20)
            return TaskJobProgress(
                id: "err_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .failed,
                progress: 0,
                recipeJSON: String(data: bodyData, encoding: .utf8) ?? "{}",
                target: "pinedesk_pc",
                outputPath: nil,
                note: mapped.localizedDescription,
                updatedAt: Date()
            )
        }
    }

    private static func sanitizeUploadFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return s.isEmpty ? "upload.mp4" : String(s.prefix(96))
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
            return TaskJobProgress(
                id: "local_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .needsPC,
                progress: 0,
                recipeJSON: recipeJSON,
                target: "pinedesk_pc",
                outputPath: nil,
                note: PineDeskClientError.notConfigured.localizedDescription,
                updatedAt: Date()
            )
        }

        let jobURL = base.appendingPathComponent("api/jobs")
        var req = authorizedRequest(url: jobURL, method: "POST", timeout: 20)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "title": title,
            "job_type": jobType,
            "recipe_json": recipeJSON
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                let err = PineDeskClientError.invalidResponse(detail: "Thiếu phản hồi HTTP")
                return TaskJobProgress(
                    id: "err_\(UUID().uuidString.prefix(8))",
                    title: title,
                    jobType: jobType,
                    status: .failed,
                    progress: 0,
                    recipeJSON: recipeJSON,
                    target: "pinedesk_pc",
                    outputPath: nil,
                    note: err.localizedDescription,
                    updatedAt: Date()
                )
            }
            guard (200...299).contains(http.statusCode) else {
                let err = PineDeskClientError.httpError(
                    status: http.statusCode,
                    serverMessage: extractServerError(from: data)
                )
                updateConnectionState(connected: false, message: err.localizedDescription, errorDetail: err.localizedDescription)
                return TaskJobProgress(
                    id: "err_\(UUID().uuidString.prefix(8))",
                    title: title,
                    jobType: jobType,
                    status: .failed,
                    progress: 0,
                    recipeJSON: recipeJSON,
                    target: "pinedesk_pc",
                    outputPath: nil,
                    note: err.localizedDescription,
                    updatedAt: Date()
                )
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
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
                    note: "PineDesk PC trả về phản hồi thiếu job_id.",
                    updatedAt: Date()
                )
            }

            updateConnectionState(connected: true, message: "Đã kết nối PineDesk (\(host):\(port))")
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
            let mapped = mapNetworkError(error, timeoutSecs: 20)
            updateConnectionState(connected: false, message: mapped.localizedDescription, errorDetail: mapped.localizedDescription)
            return TaskJobProgress(
                id: "off_\(UUID().uuidString.prefix(8))",
                title: title,
                jobType: jobType,
                status: .needsPC,
                progress: 0,
                recipeJSON: recipeJSON,
                target: "pinedesk_pc",
                outputPath: nil,
                note: mapped.localizedDescription,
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

                if rawStatus == "completed" || rawStatus == "done" {
                    let requiresArtifact = (current.jobType == "video_edit_job" || current.jobType == "3d_scene_job")
                    if requiresArtifact {
                        guard let dlPath = obj["output_url"] as? String,
                              let downloaded = await self.downloadOutput(pathOrURL: dlPath, baseURL: baseURL, jobType: current.jobType, jobID: current.id),
                              FileManager.default.fileExists(atPath: downloaded.path),
                              ((try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0 else {
                            current.status = .failed
                            current.progress = 0.0
                            current.note = "PC báo xong nhưng chưa tải được tệp đầu ra thật hợp lệ."
                            self.upsertJob(current)
                            onUpdate(current)
                            LocalNotificationService.notifyJobCompleted(
                                title: "Thiếu tệp đầu ra",
                                body: current.note ?? current.title,
                                identifier: current.id
                            )
                            self.pollTasks[current.id] = nil
                            break
                        }
                        current.outputPath = downloaded.path
                    } else if let dlPath = obj["output_url"] as? String {
                        let downloaded = await self.downloadOutput(pathOrURL: dlPath, baseURL: baseURL, jobType: current.jobType, jobID: current.id)
                        current.outputPath = downloaded?.path
                    }
                    current.progress = 1.0
                    current.status = .completed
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
