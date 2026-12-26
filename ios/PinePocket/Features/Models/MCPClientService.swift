import Foundation

struct MCPToolItem: Identifiable {
    let id: String
    let name: String
    let description: String
}

/// Optional personal LAN / WireGuard Remote MCP Client (OFF by default).
/// Validates IP range via Rust, stores pre-shared token exclusively in device-only Keychain,
/// enforces Air-Gapped lock, and frames every MCP response as `<untrusted_tool_output source="mcp">`.
@MainActor
final class MCPClientService: ObservableObject {
    static let keychainTokenAccount = "remote_mcp_lan_token"

    @Published var endpointURL: String = "http://192.168.1.50:8765/mcp"
    @Published var allowDockerBridge: Bool = true
    @Published var tokenInput: String = ""
    @Published var hasSavedToken: Bool = false
    @Published var tools: [MCPToolItem] = []
    @Published var lastStatus: String = "Đang TẮT (mặc định an toàn)."
    @Published var lastFramedResponse: String?

    init() {
        hasSavedToken = KeychainStore.hasValue(account: Self.keychainTokenAccount)
    }

    func saveToken() {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if KeychainStore.save(account: Self.keychainTokenAccount, value: trimmed) {
            hasSavedToken = true
            tokenInput = ""
            lastStatus = "Đã lưu pre-shared token vào Keychain (ThisDeviceOnly)."
        }
    }

    func clearToken() {
        KeychainStore.delete(account: Self.keychainTokenAccount)
        hasSavedToken = false
        lastStatus = "Đã xóa token MCP khỏi Keychain."
    }

    func validateAndListTools(appState: AppState) async {
        let cfg = McpEndpointConfigDTO(
            enabled: appState.remoteMCPEnabled,
            baseUrl: endpointURL,
            allowDockerBridge: allowDockerBridge
        )
        do {
            let validated = try appState.core.validateMCPEndpoint(
                config: cfg,
                profile: appState.threatProfile,
                hasKeychainToken: hasSavedToken
            )
            guard let url = URL(string: validated.baseUrl),
                  let token = KeychainStore.read(account: Self.keychainTokenAccount) else {
                return
            }

            var req = URLRequest(url: url, timeoutInterval: 8)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.httpBody = Data("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\",\"params\":{}}".utf8)

            let (data, _) = try await URLSession.shared.data(for: req)
            let rawText = String(data: data, encoding: .utf8) ?? "{}"
            lastFramedResponse = try? appState.core.frameMCPResponse(toolName: "tools_list", rawResponse: rawText, maxChars: 2000)

            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let result = obj["result"] as? [String: Any],
               let list = result["tools"] as? [[String: Any]] {
                tools = list.compactMap { item in
                    guard let name = item["name"] as? String else { return nil }
                    return MCPToolItem(
                        id: name,
                        name: name,
                        description: (item["description"] as? String) ?? ""
                    )
                }
            }
            lastStatus = "Kết nối LAN OK (\(validated.networkClass): \(validated.hostIp)) · \(tools.count) công cụ."
            appState.recordReceipt(
                toolName: "mcp_tools_list",
                paramsJSON: "{\"host\":\"\(validated.hostIp)\",\"port\":\(validated.port)}",
                status: "success",
                exitCode: 0,
                artifactSha256: nil,
                summary: "Liệt kê \(tools.count) công cụ MCP LAN."
            )
        } catch {
            lastStatus = "Bị chặn / Lỗi: \(error.localizedDescription)"
        }
    }
}
