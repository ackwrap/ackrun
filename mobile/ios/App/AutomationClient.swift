import Foundation

/// The same authenticated, loopback-only management API as the Flutter panel.
/// A session belongs to one running backend and must never be persisted.
struct AutomationClient {
    let session: LocalSession

    func mode() async throws -> String {
        struct Settings: Decodable { let mode: String }
        let data = try await request("settings/proxy-mode")
        return try decode(Settings.self, data).mode
    }

    func setMode(_ mode: String) async throws {
        guard ["rule", "global", "direct"].contains(mode) else {
            throw error("无效的代理模式。", "Invalid proxy mode.")
        }
        struct Action: Decodable { let success: Bool }
        let data = try await request("settings/proxy-mode", body: ["mode": mode])
        guard try decode(Action.self, data).success else { throw invalidResponse }
    }

    func selectors() async throws -> [String: [String]] {
        struct Proxy: Decodable {
            let type: String?
            let all: [String]?
        }
        struct Response: Decodable { let proxies: [String: Proxy] }
        let data = try await request("clash/proxies")
        return try decode(Response.self, data).proxies.compactMapValues {
            $0.type?.lowercased() == "selector" ? $0.all : nil
        }
    }

    func select(group: String, node: String) async throws {
        let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/%"))
        guard !group.isEmpty, group != ".", group != "..", !node.isEmpty,
              let encoded = group.addingPercentEncoding(withAllowedCharacters: segment),
              let members = try await selectors()[group] else {
            throw error("请选择可手动切换的策略组和节点。", "Choose a manual selector and a node.")
        }

        // Generated node tags end with "-<16 hex UID>". Never guess between
        // duplicate display names or silently select a similarly named group.
        let member: String
        if let exact = members.first(where: { $0 == node }) {
            member = exact
        } else {
            let matches = members.filter {
                $0.dropLast(17) == node && $0.range(of: "-[0-9a-f]{16}$", options: .regularExpression) != nil
            }
            guard matches.count == 1 else { throw invalidMember }
            member = matches[0]
        }
        _ = try await request("clash/proxies/" + encoded, body: ["name": member], expected: 204)
    }

    private func request(_ path: String, body: [String: String]? = nil, expected: Int = 200) async throws -> Data {
        guard var parts = URLComponents(url: session.endpoint, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == "127.0.0.1", (parts.port ?? 0) > 0,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !session.token.isEmpty else { throw invalidResponse }
        parts.percentEncodedPath = "/api/v1/" + path
        guard let url = parts.url else { throw invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer " + session.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await client.data(for: request, delegate: NoRedirects())
        } catch {
            throw self.error("无法连接本地服务，请打开 Ackwrap 重试。", "Local service unavailable. Open Ackwrap and retry.")
        }
        guard let http = response as? HTTPURLResponse else { throw invalidResponse }
        switch http.statusCode {
        case expected: return data
        case 409 where path == "settings/proxy-mode":
            struct Conflict: Decodable {
                struct Reason: Decodable { let code: String }
                let error: Reason
            }
            if (try? JSONDecoder().decode(Conflict.self, from: data))?.error.code == "DEVICE_MODE_CONFIRMATION_REQUIRED" {
                throw error("请在 Ackwrap 中确认待应用的配置。", "Review the pending configuration in Ackwrap.")
            }
            throw error("请先断开 VPN，再切换代理模式。", "Disconnect the VPN before changing proxy mode.")
        case let status where [400, 404].contains(status) && path.hasPrefix("clash/proxies/"):
            throw invalidMember
        default:
            throw error("本地服务未完成操作，请打开 Ackwrap 检查状态。", "Operation failed. Check the status in Ackwrap.")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let result = try? JSONDecoder().decode(type, from: data) else { throw invalidResponse }
        return result
    }

    private var invalidMember: VPNError {
        error("节点已变更或存在重名，请重新选择策略组中的完整节点名称。",
              "The selection changed or is ambiguous. Choose the full node name from the group.")
    }

    private var invalidResponse: VPNError {
        error("本地服务返回了无效数据。", "Invalid local service response.")
    }

    private func error(_ zh: String, _ en: String) -> VPNError {
        VPNError(Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
