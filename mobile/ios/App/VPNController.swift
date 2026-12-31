import NetworkExtension
import UIKit

/// Both shells use the same saved tunnel and hand the Go service over to its extension.
@MainActor
final class VPNController: NSObject {
    struct State {
        var connected = false
        var pending = false
        var session: LocalSession?
        var error: String?

        // The WebView only receives public status. Its API cookie stays HTTP-only.
        var status: [String: Any] {
            var value: [String: Any] = [
                "connected": connected, "connecting": pending, "ready": session != nil,
                "error": error ?? ""
            ]
            if session?.meshOnly == true {
                value["errorZh"] = "仅 AckTier 组网已连接，代理未连接。"
                value["errorEn"] = "AckTier mesh only. Proxy disconnected."
            }
            return value
        }
    }

    var onChange: ((State) -> Void)?
    private(set) var state = State(pending: true) {
        didSet { onChange?(state) }
    }
    private let offline = OfflineBackend()
    private var manager: NETunnelProviderManager?
    private var configuring = false
    private var starting = false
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
        guard !configuring else { return }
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
        guard !configuring, !state.pending, let manager, let providerID,
              manager.connection.status == .disconnected || manager.connection.status == .invalid else { return }
        configuring = true
        revision += 1
        state = State(pending: true, session: state.session)
        Task {
            do {
                let saved = manager.protocolConfiguration as? NETunnelProviderProtocol
                if saved?.providerBundleIdentifier != providerID || saved?.serverAddress != "Ackwrap" ||
                    !manager.isEnabled || manager.connection.status == .invalid {
                    let configuration = NETunnelProviderProtocol()
                    configuration.providerBundleIdentifier = providerID
                    configuration.serverAddress = "Ackwrap"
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
                try tunnel.startTunnel(options: nil)
                starting = true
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
        guard !configuring, let manager, manager.connection.status == .connected else { return }
        revision += 1
        state = State(connected: true, pending: true)
        manager.connection.stopVPNTunnel()
    }

    @objc private func refresh() {
        guard !configuring, let manager, UIApplication.shared.applicationState != .background else { return }
        revision += 1
        switch manager.connection.status {
        case .connected:
            starting = false
            readTunnelSession(manager.connection)
        case .connecting, .reasserting, .disconnecting:
            state = State(connected: manager.connection.status == .disconnecting, pending: true)
        case .disconnected, .invalid:
            let failed = starting
            starting = false
            restoreOffline(error: failed ? (Locale.preferredLanguages.first?.hasPrefix("zh") == true
                ? "VPN 未能启动，请检查配置和应用日志。" : "VPN failed to start. Check the configuration and app log.") : nil)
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
        let background = UIApplication.shared.beginBackgroundTask(withName: "Stop local Ackwrap", expirationHandler: nil)
        Task {
            try? await offline.stop()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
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
