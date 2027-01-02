import Darwin
import Foundation

struct PublicIPProbe {
    struct Reading {
        let address: String
        let location: String?
    }

    enum Source: String {
        case ipip = "https://myip.ipip.net/"
        case ipw = "https://4.ipw.cn/"
        case ipSB = "https://api.ip.sb/geoip"
        case ipify = "https://api.ipify.org/?format=json"
    }

    private static let limit = 4096

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func fetch(domestic: Bool) async -> Reading? {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        config.httpAdditionalHeaders = ["User-Agent": "Ackwrap iOS", "Cache-Control": "no-cache, no-store"]
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let sources: [Source] = domestic ? [.ipip, .ipw] : [.ipSB, .ipify]
        for source in sources {
            guard !Task.isCancelled, let url = URL(string: source.rawValue) else { return nil }
            do {
                let (bytes, response) = try await session.bytes(from: url)
                defer { bytes.task.cancel() }
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      response.expectedContentLength <= Int64(limit) else { continue }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
                if let reading = parse(data, source: source) { return reading }
            } catch {
                // Only try the fixed fallback; never send one service's IP to another.
                continue
            }
        }
        return nil
    }

    static func parse(_ data: Data, source: Source) -> Reading? {
        guard data.count <= limit, let text = String(data: data, encoding: .utf8) else { return nil }
        let raw: String
        var labels: [String] = []
        switch source {
        case .ipip:
            // 当前 IP：<address>  来自于：<country> <region> <city> <network>
            let body = text.replacingOccurrences(of: "：", with: ":")
            guard let colon = body.firstIndex(of: ":"),
                  body[..<colon].filter({ !$0.isWhitespace }) == "当前IP" else { return nil }
            let fields = body[body.index(after: colon)...].split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let ip = fields.first else { return nil }
            raw = String(ip)
            let detail = fields.count == 2 ? fields[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            if detail.hasPrefix("来自于:") {
                labels = detail.dropFirst("来自于:".count)
                    .split(whereSeparator: \.isWhitespace).prefix(3).map(String.init)
            }
        case .ipw:
            raw = text
        case .ipSB, .ipify:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = json["ip"] as? String else { return nil }
            raw = ip
            if source == .ipSB {
                labels = [json["country"] as? String,
                          (json["city"] as? String) ?? (json["region"] as? String)].compactMap { $0 }
            }
        }
        let ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ip.utf8.count <= 45, !ip.utf8.contains(0) else { return nil }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET, ip, &ipv4) == 1 ||
                ((source == .ipip || source == .ipSB) && inet_pton(AF_INET6, ip, &ipv6) == 1)
        else { return nil }

        var parts: [String] = []
        for label in labels {
            let value = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 60, !parts.contains(value),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            parts.append(value)
        }
        return Reading(address: ip, location: parts.isEmpty ? nil : parts.joined(separator: " · "))
    }
}
