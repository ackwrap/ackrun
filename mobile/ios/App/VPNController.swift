import NetworkExtension
import UIKit
import os

/// Hands the local Go service over to the saved VPN extension while connected.
@MainActor
final class VPNController: NSObject {
    static let shared = VPNController()
    struct State {
        var connected = false
        var pending = false
        var session: LocalSession?
        var error: String?
    }

    var onChange: ((State) -> Void)?
    private(set) var state = State(pending: true) {
        didSet { onChange?(state) }
    }
    private let offline = OfflineBackend()
    private var manager: NETunnelProviderManager?
    private var configuring = false
    private var automating = false
    private let log = Logger(subsystem: "org.ackwrap.mobile", category: "automation")
    private var starting: String?
    private var interruption: String?
    private var revision = 0
    private let providerID = Bundle.main.object(forInfoDictionaryKey: "AckwrapTunnelIdentifier") as? String

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: .NEVPNStatusDidChange, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: UIApplication.didEnterBackgroundNotification, object: nil)
        loadManager()
    }

    private func loadManager() {
        guard !configuring, !automating else { return }
        guard let providerID else {
            state = State(error: "Missing Ackwrap tunnel identifier.")
            return
        }
        configuring = true
        Task {
            do {
                manager = try await NETunnelProviderManager.loadAllFromPreferences().first {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
                } ?? NETunnelProviderManager()
                configuring = false
                refresh()
            } catch {
                configuring = false
                state = State(error: error.localizedDescription)
            }
        }
    }

    func retry() {
        if manager == nil { loadManager() } else { refresh() }
    }

    func connect() {
        guard !configuring, !automating, !state.pending, let manager, let providerID,
              manager.connection.status == .disconnected || manager.connection.status == .invalid else { return }
        configuring = true
        revision += 1
        interruption = nil
        state = State(pending: true, session: state.session)
        Task {
            do {
                let saved = manager.protocolConfiguration as? NETunnelProviderProtocol
                if saved?.providerBundleIdentifier != providerID || saved?.serverAddress != "Ackwrap" ||
                    saved?.disconnectOnSleep == true || !manager.isEnabled || manager.connection.status == .invalid {
                    let configuration = NETunnelProviderProtocol()
                    configuration.providerBundleIdentifier = providerID
                    configuration.serverAddress = "Ackwrap"
                    configuration.disconnectOnSleep = false
                    manager.protocolConfiguration = configuration
                    manager.localizedDescription = "Ackwrap"
                    manager.isEnabled = true
                    try await manager.saveToPreferences()
                    try await manager.loadFromPreferences()
                }
                guard let tunnel = manager.connection as? NETunnelProviderSession else {
                    throw VPNError("Could not open the Ackwrap VPN session")
                }
                state = State(pending: true)
                try await offline.stop()
                let attempt = UUID().uuidString
                try tunnel.startTunnel(options: ["attempt": attempt as NSString])
                starting = attempt
                configuring = false
                // The status can remain disconnected until the first notification.
                if tunnel.status == .connected { refresh() }
            } catch {
                if (error as NSError).domain == NEVPNErrorDomain {
                    // The user may have changed or removed the profile in Settings.
                    self.manager = (try? await NETunnelProviderManager.loadAllFromPreferences())?.first {
                        ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
                    } ?? NETunnelProviderManager()
                }
                configuring = false
                restoreOffline(error: error.localizedDescription)
            }
        }
    }

    func disconnect() {
        guard !configuring, !automating, let manager, manager.connection.status == .connected else { return }
        revision += 1
        state = State(connected: true, pending: true)
        manager.connection.stopVPNTunnel()
    }

    @objc private func refresh() {
        guard !configuring, !automating, let manager else { return }
        if UIApplication.shared.applicationState == .background {
            if manager.connection.status == .connected {
                starting = nil
                interruption = nil
            }
            return
        }
        revision += 1
        switch manager.connection.status {
        case .connected:
            starting = nil
            interruption = nil
            readTunnelSession(manager.connection)
        case .connecting, .reasserting, .disconnecting:
            state = State(connected: manager.connection.status != .connecting, pending: true)
        case .disconnected, .invalid:
            WidgetBridge.disconnected()
            let stop = TunnelExit.consume()
            if let attempt = starting {
                starting = nil
                interruption = TunnelStartFailure.message(for: attempt)
            } else if let stop {
                interruption = TunnelExit.message(stop)
            }
            if stop != nil, let stopped = interruption {
                log.error("VPN interrupted: \(stopped, privacy: .public)")
                if #available(iOS 16, *) {
                    manager.connection.fetchLastDisconnectError { [log] error in
                        guard let error = error as NSError? else { return }
                        let system = error.domain == NEVPNConnectionErrorDomain
                        log.error("VPN disconnect error, system=\(system, privacy: .public), code=\(error.code, privacy: .public)")
                    }
                }
            }
            restoreOffline(error: interruption)
        @unknown default:
            state = State(error: "VPN status is unavailable.")
        }
    }

    private func readTunnelSession(_ connection: NEVPNConnection) {
        let request = revision
        let failure = State(connected: true, error: "Could not reach VPN management. Retry the connection.")
        guard let tunnel = connection as? NETunnelProviderSession else {
            state = failure
            return
        }
        Task {
            do {
                try await offline.stop()
                guard request == revision, tunnel.status == .connected else { return }
                try tunnel.sendProviderMessage(Data("local-session".utf8)) { [weak self] data in
                    Task { @MainActor in
                        guard let self, request == self.revision, tunnel.status == .connected else { return }
                        guard let data, let session = try? JSONDecoder().decode(LocalSession.self, from: data) else {
                            self.state = failure
                            return
                        }
                        self.state = State(connected: true, session: session)
                    }
                }
            } catch {
                if request == revision { state = failure }
            }
        }
    }

    private func restoreOffline(error: String? = nil) {
        guard UIApplication.shared.applicationState != .background else { return }
        let request = revision
        Task {
            do {
                let session = try await offline.start()
                guard request == revision else { return }
                state = State(session: session, error: error)
            } catch {
                if request == revision { state = State(error: error.localizedDescription) }
            }
        }
    }

    @objc private func suspend() {
        revision += 1
        if !state.connected { state = State(pending: true) }
        guard !automating else { return }
        let background = UIApplication.shared.beginBackgroundTask(withName: "Stop local Ackwrap", expirationHandler: nil)
        Task {
            try? await offline.stop()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }
}

// App Intents can launch the application in the background without a scene.
// Use the same offline service and profile as the Flutter controller.
extension VPNController {
    enum Command {
        case set(Bool?)
        case mode(String)
        case select(String, String)
    }

    private var busy: VPNError {
        VPNError(String(localized: "VPN is changing. Try again shortly."))
    }

    private func savedManager() async throws -> NETunnelProviderManager? {
        guard let providerID else { throw VPNError(String(localized: "Open Ackwrap to manage the VPN.")) }
        return try await NETunnelProviderManager.loadAllFromPreferences().first {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
        }
    }

    func connected() async throws -> Bool {
        guard let manager = try await savedManager() else { return false }
        switch manager.connection.status {
        case .connected, .reasserting: return true
        case .invalid, .disconnected: return false
        default: throw busy
        }
    }

    func selectors() async throws -> [String: [String]] {
        guard let manager = try await savedManager() else { return [:] }
        let api = try await onlineClient(manager)
        return try await api.selectors()
    }

    private func onlineClient(_ manager: NETunnelProviderManager) async throws -> AutomationClient {
        let unavailable = VPNError(String(localized: "Connect the VPN in Ackwrap first."))
        guard manager.connection.status == .connected,
              let tunnel = manager.connection as? NETunnelProviderSession else { throw unavailable }
        let messages = AsyncStream<Data> { stream in
            let timeout = Task {
                try await Task.sleep(nanoseconds: 3_000_000_000)
                stream.finish()
            }
            stream.onTermination = { _ in timeout.cancel() }
            do {
                try tunnel.sendProviderMessage(Data("local-session".utf8)) { data in
                    if let data { stream.yield(data) }
                    stream.finish()
                }
            } catch { stream.finish() }
        }
        for await data in messages {
            if let session = try? JSONDecoder().decode(LocalSession.self, from: data),
               tunnel.status == .connected, session.meshOnly != true {
                return AutomationClient(session: session)
            }
        }
        throw unavailable
    }

    func automate(_ command: Command) async throws {
        guard !automating, !configuring else { throw busy }
        try Task.checkCancellation()
        automating = true
        revision += 1
        defer {
            automating = false
            if onChange != nil { retry() }
        }
        do {
            let saved = try await savedManager()
            let profile = saved ?? NETunnelProviderManager()
            manager = profile
            let online: Bool
            switch profile.connection.status {
            case .connected: online = true
            case .invalid, .disconnected: online = false
            default: throw busy
            }
            starting = nil
            if !online { WidgetBridge.disconnected() }
            log.info("VPN automation started, connected=\(online)")
            switch command {
            case .set(let desired):
                if (desired ?? !online) != online {
                    state = State(connected: online, pending: true)
                    try await changeTunnel(profile, connect: !online)
                } else {
                    WidgetBridge.reload()
                }
            case .mode(let mode):
                if online {
                    let client = try await onlineClient(profile)
                    if try await client.mode() == mode {
                        log.info("Proxy mode already selected")
                        return
                    }
                }
                try Task.checkCancellation()
                state = State(connected: online, pending: true)
                // Once the handoff starts, cancellation of the shortcut must
                // not cancel the attempt to bring the VPN back up.
                try await Task { @MainActor in
                    if online { try await self.changeTunnel(profile, connect: false) }
                    var failure: Error?
                    do {
                        let session = try await self.offline.start()
                        try await AutomationClient(session: session).setMode(mode)
                    } catch { failure = error }
                    if online {
                        try await self.changeTunnel(profile, connect: true)
                        // A mesh-only connection cannot apply a proxy mode.
                        _ = try await self.onlineClient(profile)
                    }
                    if let failure { throw failure }
                }.value
            case .select(let group, let node):
                let api = try await onlineClient(profile)
                try await api.select(group: group, node: node)
                state = State(connected: true, pending: true)
                WidgetBridge.reload()
            }
        } catch {
            log.error("VPN automation failed")
            if onChange == nil || UIApplication.shared.applicationState == .background { try? await offline.stop() }
            if let known = error as? VPNError { throw known }
            throw VPNError(String(localized: "Open Ackwrap to manage the VPN."))
        }
        if onChange == nil || UIApplication.shared.applicationState == .background { try await offline.stop() }
        log.info("VPN automation completed")
    }

    private func changeTunnel(_ profile: NETunnelProviderManager, connect: Bool) async throws {
        let attempt = UUID().uuidString
        if connect {
            guard let configuration = profile.protocolConfiguration as? NETunnelProviderProtocol else {
                throw VPNError(String(localized: "Connect the VPN in Ackwrap first."))
            }
            if !profile.isEnabled || configuration.disconnectOnSleep {
                configuration.disconnectOnSleep = false
                profile.protocolConfiguration = configuration
                profile.isEnabled = true
                try await profile.saveToPreferences()
                try await profile.loadFromPreferences()
            }
            guard let tunnel = profile.connection as? NETunnelProviderSession else {
                throw VPNError(String(localized: "Open Ackwrap to manage the VPN."))
            }
            try await offline.stop()
            try tunnel.startTunnel(options: ["attempt": attempt as NSString])
        } else {
            profile.connection.stopVPNTunnel()
        }
        // startTunnel can return before the very first status notification.
        var attempted = false
        for _ in 0..<125 {
            let status = profile.connection.status
            if status == (connect ? .connected : .disconnected) {
                if !connect { WidgetBridge.disconnected() }
                return
            }
            if status == .connecting { attempted = true }
            if connect && attempted && status == .disconnected {
                throw VPNError(TunnelStartFailure.message(for: attempt))
            }
            try await Task.sleep(nanoseconds: 160_000_000)
        }
        throw VPNError(String(localized: "Timed out waiting for the VPN. Check Ackwrap."))
    }
}

// Keep blocking Go startup and shutdown serialized and off the UI thread.
private actor OfflineBackend {
    private var session: LocalSession?

    func start() throws -> LocalSession {
        if let session { return session }
        let session = try NativeBackend.start(context: 0, open: { _, _ in -1 }, close: { _ in 0 })
        self.session = session
        return session
    }

    func stop() throws {
        guard session != nil else { return }
        session = nil
        try NativeBackend.check(AckwrapStop())
    }
}
