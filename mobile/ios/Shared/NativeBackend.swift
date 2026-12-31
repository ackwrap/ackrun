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
