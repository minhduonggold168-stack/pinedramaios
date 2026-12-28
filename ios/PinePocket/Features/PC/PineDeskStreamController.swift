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
    @Published private(set) var statusText: String = "Chưa kết nối"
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
            statusText = "Chưa nhập IP Tailscale/LAN của PineDesk PC."
            client.updateConnectionState(connected: false, message: statusText)
            return
        }

        statusText = "Đang kết nối \(client.host)..."
        let token = client.currentToken()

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
            if let base = client.baseURL,
               var comps = URLComponents(url: base.appendingPathComponent("remote/viewer"), resolvingAgainstBaseURL: false) {
                if let token, !token.isEmpty {
                    comps.queryItems = [URLQueryItem(name: "token", value: token)]
                }
                webRTCURL = comps.url
            } else {
                webRTCURL = client.baseURL?.appendingPathComponent("remote/viewer")
            }
            isConnected = true
            statusText = "H.264 · \(client.host)"
            client.updateConnectionState(connected: true, message: "Đang kết nối PineDesk (\(client.host):\(client.port))")
        case .mjpeg:
            guard let screenURL = client.webSocketURL(path: "/ws/screen") else {
                statusText = "Địa chỉ máy tính không hợp lệ."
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
            isConnected = true
            statusText = "Đang nhận hình ảnh từ \(client.host)"
            receiveFrames(from: task)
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
        statusText = "Đã ngắt kết nối"
    }

    private func receiveFrames(from socket: URLSessionWebSocketTask) {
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
                            if !self.isConnected {
                                self.isConnected = true
                            }
                            if let client = self.boundClient, !client.isConnected {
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
                            if let client = self.boundClient, !client.isConnected {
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
                    if !Task.isCancelled {
                        self?.isConnected = false
                        let msg = "Mất kết nối luồng màn hình: \(error.localizedDescription)"
                        self?.statusText = msg
                        self?.boundClient?.updateConnectionState(connected: false, message: msg, errorDetail: msg)
                    }
                    break
                }
            }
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
