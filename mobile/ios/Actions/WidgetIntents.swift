import AppIntents
import Foundation

// VPN configuration belongs to the containing app. ForegroundContinuableIntent
// selects that process without bringing up a Flutter scene for each change.
@available(iOS 17, *)
@available(iOSApplicationExtension, unavailable)
extension SetVPNIntent: ForegroundContinuableIntent {}

@available(iOS 18, *)
extension SetVPNIntent: SetValueIntent {}

@available(iOS 17, *)
struct SetVPNIntent: AppIntent {
    static var title: LocalizedStringResource = "Set VPN"
    static var isDiscoverable: Bool = false
    #if compiler(>=6.2)
    @available(iOS 26, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    #endif
    @Parameter(title: "Connected") var value: Bool

    init() {}
    init(connected: Bool) { value = connected }

    func perform() async throws -> some IntentResult {
        try await performVPNChange(value)
        return .result()
    }
}

@available(iOS 17, *)
struct RefreshIPIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh IP"
    static var isDiscoverable: Bool = false

    func perform() async throws -> some IntentResult {
        WidgetBridge.reload()
        return .result()
    }
}

func performVPNChange(_ desired: Bool?) async throws {
    #if ACKWRAP_APP
    try await VPNController.shared.automate(.set(desired))
    #else
    // The widget extension cannot own the app's Network Extension profile.
    throw NSError(domain: "Ackwrap", code: 1, userInfo: [
        NSLocalizedDescriptionKey: String(localized: "Open Ackwrap to manage the VPN.")
    ])
    #endif
}
