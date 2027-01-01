import Foundation
import WidgetKit

/// Only the tunnel writes a new connection ID. The widget gets counters for
/// that connection, never a management URL, bearer token or configuration.
enum WidgetBridge {
    private static let group = Bundle.main.object(forInfoDictionaryKey: "AckwrapAppGroup") as? String
    private static let defaults = group.flatMap(UserDefaults.init(suiteName:))
    static let request = (group ?? "org.ackwrap.mobile") + ".widget-traffic"
    private static let connectionKey = "widget.connection"
    private static let responseKey = "widget.lastResponse"
    private static let trafficKey = "widget.traffic"

    struct Traffic: Codable {
        let connection: String
        let uploaded: Int64
        let downloaded: Int64
        var sampledAt = Date()
    }

    static var connection: String? { defaults?.string(forKey: connectionKey) }

    static func connected() {
        acknowledge()
        defaults?.set(UUID().uuidString, forKey: connectionKey)
        reload()
    }

    static func acknowledge() {
        defaults?.set(Date(), forKey: responseKey)
    }

    static var recentlyActive: Bool {
        guard let response = defaults?.object(forKey: responseKey) as? Date else { return false }
        return abs(response.timeIntervalSinceNow) < 5
    }

    static func disconnected() {
        guard connection != nil else { return }
        defaults?.removeObject(forKey: connectionKey)
        defaults?.removeObject(forKey: responseKey)
        defaults?.removeObject(forKey: trafficKey)
        reload()
    }

    static func publish(_ traffic: Traffic) {
        guard connection == traffic.connection, let data = try? JSONEncoder().encode(traffic) else { return }
        defaults?.set(data, forKey: trafficKey)
    }

    static func clearTraffic(for id: String) {
        guard connection == id else { return }
        defaults?.removeObject(forKey: trafficKey)
    }

    static var traffic: Traffic? {
        guard let data = defaults?.data(forKey: trafficKey),
              let value = try? JSONDecoder().decode(Traffic.self, from: data),
              value.connection == connection, abs(value.sampledAt.timeIntervalSinceNow) < 10 else { return nil }
        return value
    }

    static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: "AckwrapIP")
        if #available(iOS 18, *) {
            ControlCenter.shared.reloadControls(ofKind: "AckwrapVPNControl")
        }
    }
}
