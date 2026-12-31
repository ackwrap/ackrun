import Foundation

struct LocalSession: Codable {
    let endpoint: URL
    let token: String
    var meshOnly: Bool?
}

struct VPNError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// The app receives a disconnected status even when startTunnel returned a
// specific error. Share only a known category, never a raw core error or URL.
struct TunnelStartFailure: Codable {
    enum Reason: String, Codable {
        case policy, nodes, geo, tun, backend, core
    }
    let attempt: String
    let reason: Reason

    static func record(_ error: Error, attempt: String?, backendReady: Bool) {
        guard let attempt, let directory = try? NativeBackend.directory else { return }
        let message = error.localizedDescription
        let reason: Reason
        if message.contains("not tied to a valid policy group") {
            reason = .policy
        } else if message.contains("没有可用节点") {
            reason = .nodes
        } else if message.contains("Geo Rulebook") || message.contains("Database is not ready") {
            reason = .geo
        } else if message.contains("Select a TUN configuration") || message.contains("without a system VPN tunnel") {
            reason = .tun
        } else {
            reason = backendReady ? .core : .backend
        }
        let report = TunnelStartFailure(attempt: attempt, reason: reason)
        try? JSONEncoder().encode(report).write(to: directory.appendingPathComponent("vpn-start-error.json"), options: .atomic)
    }

    static func message(for attempt: String) -> String {
        let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        guard let directory = try? NativeBackend.directory,
              let data = try? Data(contentsOf: directory.appendingPathComponent("vpn-start-error.json")),
              let report = try? JSONDecoder().decode(Self.self, from: data), report.attempt == attempt else {
            return zh ? "VPN 扩展在启动完成前停止，未返回错误详情。" : "The VPN extension stopped before startup completed."
        }
        switch report.reason {
        case .policy:
            return zh ? "有代理规则未绑定有效策略组。请在规则管理中补齐策略组后重试。" : "Assign a valid policy group to each enabled proxy rule and retry."
        case .nodes:
            return zh ? "没有可用节点，请先添加或启用节点。" : "Add or enable a node before starting the VPN."
        case .geo:
            return zh ? "Geo 规则集准备失败，请检查下载加速设置后重试。" : "Could not load Geo rules. Check the download mirror and retry."
        case .tun:
            return zh ? "当前配置未启用 TUN，请在控制面板选择 TUN 入站。" : "Select a TUN inbound on the dashboard."
        case .backend:
            return zh ? "VPN 扩展无法启动本地管理服务。" : "The VPN extension could not start local management."
        case .core:
            return zh ? "VPN 核心启动失败，请查看应用日志中的 mobile.vpn 错误。" : "VPN core startup failed. Check mobile.vpn in the app log."
        }
    }
}

enum NativeBackend {
    static var directory: URL {
        get throws {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "AckwrapAppGroup") as? String,
                  let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                throw VPNError("Ackwrap's shared app container is unavailable")
            }
            return container.appendingPathComponent("Ackwrap", isDirectory: true)
        }
    }

    static func start(context: UInt, open: AckwrapOpenTunnelFn, close: AckwrapCloseTunnelFn,
                      networks: AckwrapNetworksFn? = nil) throws -> LocalSession {
        let path = try directory.path
        let result = path.withCString {
            AckwrapStartVPNBackend(UnsafeMutablePointer(mutating: $0), context, open, nil, close, networks)
        }
        guard let result else { throw VPNError("Could not start local management") }
        defer { AckwrapFreeString(result) }
        let json = Data(String(cString: result).utf8)
        if let failure = try JSONSerialization.jsonObject(with: json) as? [String: Any],
           let message = failure["error"] as? String {
            throw VPNError(message)
        }
        return try JSONDecoder().decode(LocalSession.self, from: json)
    }

    static func check(_ failure: UnsafeMutablePointer<CChar>?) throws {
        guard let failure else { return }
        defer { AckwrapFreeString(failure) }
        throw VPNError(String(cString: failure))
    }
}
