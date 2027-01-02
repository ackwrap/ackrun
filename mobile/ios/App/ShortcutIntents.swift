import AppIntents
import Foundation

@available(iOS 16, *)
struct ConnectVPNIntent: AppIntent {
    static var title: LocalizedStringResource = "Connect VPN"

    func perform() async throws -> some IntentResult {
        try await performVPNChange(true)
        return .result()
    }
}

@available(iOS 16, *)
struct DisconnectVPNIntent: AppIntent {
    static var title: LocalizedStringResource = "Disconnect VPN"

    func perform() async throws -> some IntentResult {
        try await performVPNChange(false)
        return .result()
    }
}

@available(iOS 16, *)
struct ToggleVPNIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle VPN"

    func perform() async throws -> some IntentResult {
        try await performVPNChange(nil)
        return .result()
    }
}

@available(iOS 16, *)
struct VPNStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Is VPN connected?"

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await VPNController.shared.connected())
    }
}

@available(iOS 16, *)
enum IPDestination: String, AppEnum {
    case domestic, overseas
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Probe destination"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .domestic: "Domestic", .overseas: "Overseas"
    ]
}

@available(iOS 16, *)
struct PublicIPIntent: AppIntent {
    static var title: LocalizedStringResource = "Get public IP"
    @Parameter(title: "Probe destination", default: .overseas) var destination: IPDestination

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let result = await PublicIPProbe.fetch(domestic: destination == .domestic) else {
            throw VPNError(String(localized: "Unable to get the public IP."))
        }
        return .result(value: result.address)
    }
}

@available(iOS 16, *)
enum ShortcutMode: String, AppEnum {
    case rule, global, direct
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Proxy mode"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .rule: "Rule", .global: "Global", .direct: "Direct"
    ]
}

@available(iOS 16, *)
struct ProxyModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Change proxy mode"
    static var description = IntentDescription("An active VPN will briefly disconnect and reconnect.")
    @Parameter(title: "Proxy mode") var mode: ShortcutMode

    func perform() async throws -> some IntentResult {
        try await VPNController.shared.automate(.mode(mode.rawValue))
        return .result()
    }
}

@available(iOS 16, *)
struct SelectNodeIntent: AppIntent {
    static var title: LocalizedStringResource = "Select node"
    @Parameter(title: "Policy group", optionsProvider: Groups()) var group: String
    @Parameter(title: "Node", optionsProvider: Members()) var node: String

    struct Groups: DynamicOptionsProvider {
        func results() async throws -> [String] {
            try await VPNController.shared.selectors().keys.sorted()
        }
    }

    struct Members: DynamicOptionsProvider {
        func results() async throws -> ItemCollection<String> {
            // iOS 16 lacks parameter dependencies. Keep each selector's
            // choices together and validate the pair again on execution.
            let groups = try await VPNController.shared.selectors()
            return ItemCollection(sections: groups.keys.sorted().map { group in
                let members = groups[group, default: []].map { Item($0, title: "\($0)") }
                var section = ItemSection(items: members)
                section.description = DisplayRepresentation(title: "\(group)")
                return section
            })
        }
    }

    func perform() async throws -> some IntentResult {
        try await VPNController.shared.automate(.select(group, node))
        return .result()
    }
}

@available(iOS 16, *)
struct VPNShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectVPNIntent(), phrases: ["Connect \(.applicationName) VPN"],
                    shortTitle: "Connect VPN", systemImageName: "power")
        AppShortcut(intent: DisconnectVPNIntent(), phrases: ["Disconnect \(.applicationName) VPN"],
                    shortTitle: "Disconnect VPN", systemImageName: "power")
        AppShortcut(intent: ToggleVPNIntent(), phrases: ["Toggle \(.applicationName) VPN"],
                    shortTitle: "Toggle VPN", systemImageName: "switch.2")
        AppShortcut(intent: VPNStatusIntent(), phrases: ["Check \(.applicationName) VPN status"],
                    shortTitle: "Is VPN connected?", systemImageName: "checkmark.shield")
        AppShortcut(intent: PublicIPIntent(), phrases: ["Get my IP with \(.applicationName)"],
                    shortTitle: "Get public IP", systemImageName: "globe")
        AppShortcut(intent: ProxyModeIntent(), phrases: ["Change \(.applicationName) proxy mode"],
                    shortTitle: "Change proxy mode", systemImageName: "slider.horizontal.3")
        AppShortcut(intent: SelectNodeIntent(), phrases: ["Select a node in \(.applicationName)"],
                    shortTitle: "Select node", systemImageName: "point.3.connected.trianglepath.dotted")
    }
}
