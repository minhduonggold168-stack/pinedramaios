import Foundation
import UIKit

enum PineDeskStreamMode: String, CaseIterable, Identifiable {
    case webRTC = "webrtc"
    case mjpeg = "mjpeg"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .webRTC: return "H.264"
        case .mjpeg: return "MJPEG"
        }
    }
}

/// Manages live screen streaming (WebRTC/H.264 or MJPEG WebSocket frames) and low-latency
/// WebSocket input forwarding (`mouse_*`, `scroll`, `key_*`, `text_input`) to `PineDesk PC`.
@MainActor
final class PineDeskStreamController: ObservableObject {
    @Published var streamMode: PineDeskStreamMode = .mjpeg
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isConnecting: Bool = false
    @Published private(set) var statusText: String = "Chưa kết nối"
    @Published private(set) var targetEndpoint: String = ""
    @Published private(set) var errorSummary: String?
    @Published private(set) var latestFrame: UIImage?
    @Published var webRTCURL: URL?

    private var screenSocket: URLSessionWebSocketTask?
    private var inputSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private weak var boundClient: PineDeskClient?

    func connect(client: PineDeskClient) {
        disconnect()
        boundClient = client
        guard client.isConfigured else {
            isConnecting = false
            errorSummary = "Chưa nhập IP Tailscale/LAN của PineDesk PC."
            statusText = errorSummary ?? ""
            client.updateConnectionState(connected: false, message: statusText)
            return
        }

        isConnecting = true
        errorSummary = nil
        latestFrame = nil
        let token = client.currentToken()
        let hostPort = "\(client.host):\(client.port)"

        // Open WebSocket input channel.
        if let inputURL = client.webSocketURL(path: "/ws/input") {
            var req = URLRequest(url: inputURL)
            if let token, !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let task = URLSession.shared.webSocketTask(with: req)
            task.resume()
            inputSocket = task
        }

        switch streamMode {
        case .webRTC:
            targetEndpoint = "http://\(hostPort)/remote/viewer"
            if let base = client.baseURL,
               var comps = URLComponents(url: base.appendingPathComponent("remote/viewer"), resolvingAgainstBaseURL: false) {
                if let token, !token.isEmpty {
                    comps.queryItems = [URLQueryItem(name: "token", value: token)]
                }
                webRTCURL = comps.url
            } else {
                webRTCURL = client.baseURL?.appendingPathComponent("remote/viewer")
            }
            isConnecting = true
            isConnected = false
            statusText = "Đang tải luồng H.264 · \(hostPort)..."
            client.updateConnectionState(connected: false, message: statusText)
        case .mjpeg:
            targetEndpoint = "ws://\(hostPort)/ws/screen"
            guard let screenURL = client.webSocketURL(path: "/ws/screen") else {
                isConnecting = false
                errorSummary = "Địa chỉ máy tính không hợp lệ (\(hostPort))."
                statusText = errorSummary ?? ""
                client.updateConnectionState(connected: false, message: statusText)
                return
            }
            var req = URLRequest(url: screenURL)
            if let token, !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let task = URLSession.shared.webSocketTask(with: req)
            task.resume()
            screenSocket = task
            isConnected = false
            statusText = "Đang nhận hình ảnh từ \(hostPort)..."
            receiveFrames(from: task, client: client)
        }
    }

    func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        screenSocket?.cancel(with: .goingAway, reason: nil)
        screenSocket = nil
        inputSocket?.cancel(with: .goingAway, reason: nil)
        inputSocket = nil
        webRTCURL = nil
        isConnected = false
        isConnecting = false
        errorSummary = nil
        statusText = "Đã ngắt kết nối"
    }

    func markWebRTCConnected() {
        guard streamMode == .webRTC, webRTCURL != nil else { return }
        isConnecting = false
        isConnected = true
        errorSummary = nil
        let hostPort = boundClient.map { "\($0.host):\($0.port)" } ?? targetEndpoint
        statusText = "H.264 · \(hostPort)"
        boundClient?.updateConnectionState(connected: true, message: "Đã kết nối luồng H.264 (\(hostPort))")
    }

    func markWebRTCFailed(_ detail: String) {
        guard streamMode == .webRTC else { return }
        isConnecting = false
        isConnected = false
        let msg = "Không tải được luồng H.264: \(detail)"
        errorSummary = msg
        statusText = msg
        boundClient?.updateConnectionState(connected: false, message: msg, errorDetail: msg)
    }

    private func receiveFrames(from socket: URLSessionWebSocketTask, client: PineDeskClient) {
        let endpoint = targetEndpoint
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await socket.receive()
                    guard let self else { break }
                    switch message {
                    case .data(let data):
                        let decoded = await Task.detached(priority: .userInitiated) {
                            UIImage(data: data)
                        }.value
                        if let decoded {
                            self.latestFrame = decoded
                            self.isConnecting = false
                            self.errorSummary = nil
                            if !self.isConnected {
                                self.isConnected = true
                                self.statusText = "Đã kết nối \(endpoint)"
                            }
                            if !client.isConnected {
                                client.updateConnectionState(
                                    connected: true,
                                    message: "Đã kết nối PineDesk (\(client.host):\(client.port))"
                                )
                            }
                        }
                    case .string(let text):
                        if text.hasPrefix("data:image"),
                           let comma = text.firstIndex(of: ","),
                           let data = Data(base64Encoded: String(text[text.index(after: comma)...])),
                           let img = UIImage(data: data) {
                            self.latestFrame = img
                            self.isConnecting = false
                            self.errorSummary = nil
                            self.isConnected = true
                            if !client.isConnected {
                                client.updateConnectionState(
                                    connected: true,
                                    message: "Đã kết nối PineDesk (\(client.host):\(client.port))"
                                )
                            }
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    guard let self, !Task.isCancelled else { break }
                    self.isConnecting = false
                    self.isConnected = false
                    let nsErr = error as NSError
                    let baseDetail = "Mất kết nối luồng màn hình (\(nsErr.domain) \(nsErr.code)): \(error.localizedDescription)"
                    self.statusText = baseDetail
                    self.errorSummary = baseDetail
                    let diagnosed = await self.diagnoseHealthEndpoint(client: client, wsError: error)
                    if !Task.isCancelled {
                        self.errorSummary = diagnosed
                        self.statusText = diagnosed
                        client.updateConnectionState(connected: false, message: diagnosed, errorDetail: diagnosed)
                    }
                    break
                }
            }
        }
    }

    private func diagnoseHealthEndpoint(client: PineDeskClient, wsError: Error) async -> String {
        let hostPort = "\(client.host):\(client.port)"
        let nsErr = wsError as NSError
        guard let base = client.baseURL else {
            return "Sai địa chỉ máy tính (\(hostPort))."
        }
        var req = URLRequest(url: base.appendingPathComponent("health"), timeoutInterval: 3.5)
        req.httpMethod = "GET"
        if let token = client.currentToken(), !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse {
                switch http.statusCode {
                case 401:
                    return "HTTP 401 (Sai Mã kết nối) tại \(hostPort). Kiểm tra lại Mã ghép đôi trong Kho → Kết nối máy tính."
                case 403:
                    return "HTTP 403 (Bị chặn truy cập) tại \(hostPort). Chỉ cho phép LAN/Tailscale."
                case 200...299:
                    return "Server \(hostPort) đang bật nhưng WebSocket /ws/screen lỗi (code \(nsErr.code)): \(wsError.localizedDescription)"
                default:
                    return "HTTP \(http.statusCode) từ \(hostPort) (WebSocket code \(nsErr.code))."
                }
            }
            return "Không đọc được phản hồi HTTP từ \(hostPort) (code \(nsErr.code))."
        } catch let urlErr as URLError {
            return "URLError \(urlErr.code.rawValue) khi gọi \(hostPort): \(urlErr.localizedDescription)"
        } catch {
            return "Lỗi kết nối \(hostPort) (code \(nsErr.code)): \(error.localizedDescription)"
        }
    }

    func sendMouseEvent(type: String, x: Double, y: Double, button: String = "left") {
        let clampedX = max(0, min(1, x))
        let clampedY = max(0, min(1, y))
        sendJSON(["type": type, "x": clampedX, "y": clampedY, "button": button])
    }

    func sendScroll(deltaY: Double) {
        sendJSON(["type": "scroll", "dx": 0, "dy": deltaY])
    }

    func sendKey(_ key: String, down: Bool = true) {
        sendJSON(["type": down ? "key_down" : "key_up", "key": key])
        if down {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                self?.sendJSON(["type": "key_up", "key": key])
            }
        }
    }

    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        sendJSON(["type": "text_input", "text": text])
    }

    private func sendJSON(_ payload: [String: Any]) {
        guard let inputSocket,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        inputSocket.send(.string(json)) { _ in }
    }
}
