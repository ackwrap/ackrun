import Foundation

struct VPNWidgetSnapshot {
    let connected: Bool
    var domestic: String?
    var overseas: String?
    var domesticLocation: String?
    var overseasLocation: String?
    var uploaded: Int64?
    var downloaded: Int64?
    var updatedAt: Date?

    static let empty = Self(connected: false)
}

enum VPNWidgetData {
    // The tunnel can be killed without a stop callback. Confirm it is alive
    // before trusting a persisted ID, even if the app hasn't opened again.
    private static func requestUpdate(waitForTraffic: Bool) async -> Bool {
        guard let id = WidgetBridge.connection else { return false }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                              CFNotificationName(WidgetBridge.request as CFString), nil, nil, true)
        for _ in 0..<12 {
            guard !Task.isCancelled, WidgetBridge.connection == id else { return false }
            if WidgetBridge.recentlyActive && (!waitForTraffic || WidgetBridge.traffic != nil) { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return WidgetBridge.connection == id && WidgetBridge.recentlyActive
    }

    static func isConnected() async -> Bool {
        await requestUpdate(waitForTraffic: false)
    }

    static func timeline() async -> VPNWidgetSnapshot {
        let connection = WidgetBridge.connection
        async let active = requestUpdate(waitForTraffic: true)
        // Probe from the widget. A request from PacketTunnelProvider itself
        // would follow the physical network instead of the user's rules.
        async let local = PublicIPProbe.fetch(domestic: true)
        async let foreign = PublicIPProbe.fetch(domestic: false)
        let (domestic, overseas, connected) = await (local, foreign, active)
        guard connection == WidgetBridge.connection else {
            return VPNWidgetSnapshot(connected: WidgetBridge.connection != nil)
        }
        let traffic = connected ? WidgetBridge.traffic : nil
        return VPNWidgetSnapshot(connected: connected,
                                 domestic: domestic?.address, overseas: overseas?.address,
                                 domesticLocation: domestic?.location, overseasLocation: overseas?.location,
                                 uploaded: traffic?.uploaded, downloaded: traffic?.downloaded,
                                 updatedAt: domestic == nil && overseas == nil ? nil : Date())
    }
}
