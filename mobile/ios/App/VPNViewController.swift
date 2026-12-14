import NetworkExtension
import UIKit
import WebKit

final class VPNViewController: UIViewController, WKNavigationDelegate {
    private let offlineBackend = OfflineBackend()
    private let toggle = UIButton(type: .system)
    private let status = UILabel()
    private let web: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var manager: NETunnelProviderManager?
    private var displayedURL: URL?
    private var transition = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        toggle.setTitle("Connect VPN", for: .normal)
        toggle.isEnabled = false
        toggle.addTarget(self, action: #selector(toggleVPN), for: .touchUpInside)
        status.text = "Starting Ackwrap"
        status.textAlignment = .center
        status.numberOfLines = 0
        web.navigationDelegate = self
        let layout = UIStackView(arrangedSubviews: [toggle, status, web])
        layout.spacing = 4
        layout.axis = .vertical
        layout.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(layout)
        let bounds = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: bounds.topAnchor),
            layout.leadingAnchor.constraint(equalTo: bounds.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: bounds.trailingAnchor),
            layout.bottomAnchor.constraint(equalTo: bounds.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .NEVPNStatusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(releaseOfflineBackend),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        Task {
            do {
                manager = try await NETunnelProviderManager.loadAllFromPreferences().first { item in
                    (item.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerIdentifier
                } ?? NETunnelProviderManager()
                refresh()
            } catch {
                status.text = error.localizedDescription
            }
        }
    }

    private var providerIdentifier: String? {
        Bundle.main.object(forInfoDictionaryKey: "AckwrapTunnelIdentifier") as? String
    }

    @objc private func toggleVPN() {
        guard let manager, !transition else { return }
        if manager.connection.status == .connected {
            manager.connection.stopVPNTunnel()
            return
        }
        guard let identifier = providerIdentifier else { return }
        transition = true
        toggle.isEnabled = false
        status.text = "Connecting VPN"
        Task {
            do {
                let configuration = NETunnelProviderProtocol()
                configuration.providerBundleIdentifier = identifier
                configuration.serverAddress = "Ackwrap"
                manager.protocolConfiguration = configuration
                manager.localizedDescription = "Ackwrap"
                manager.isEnabled = true
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
                try await offlineBackend.stop()
                guard let session = manager.connection as? NETunnelProviderSession else {
                    throw VPNError("Could not open the Ackwrap VPN session")
                }
                try session.startTunnel(options: nil)
                transition = false
            } catch {
                transition = false
                restoreLocalBackend(message: error.localizedDescription)
            }
        }
    }

    @objc private func refresh() {
        guard let manager, !transition else { return }
        switch manager.connection.status {
        case .connected:
            toggle.setTitle("Disconnect VPN", for: .normal)
            toggle.isEnabled = true
            status.text = "Checking VPN status"
            if let session = manager.connection as? NETunnelProviderSession {
                do {
                    try session.sendProviderMessage(Data("local-session".utf8)) { data in
                        DispatchQueue.main.async {
                            guard session.status == .connected else { return }
                            if let data, let credentials = try? JSONDecoder().decode(LocalSession.self, from: data) {
                                self.status.text = credentials.meshOnly == true
                                    ? "AckTier mesh only. Proxy disconnected."
                                    : "VPN connected"
                                self.showManagement(credentials)
                            } else {
                                self.status.text = "VPN status unavailable. Could not reach local management."
                            }
                        }
                    }
                } catch {
                    status.text = error.localizedDescription
                }
            }
        case .connecting, .reasserting, .disconnecting:
            toggle.isEnabled = false
            status.text = manager.connection.status == .disconnecting ? "Disconnecting VPN" : "Connecting VPN"
        case .disconnected, .invalid:
            if UIApplication.shared.applicationState != .background {
                restoreLocalBackend(message: "VPN disconnected")
            }
        @unknown default:
            status.text = "VPN status is unavailable"
        }
    }

    @objc private func releaseOfflineBackend() {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Stop local Ackwrap", expirationHandler: nil)
        Task {
            try? await offlineBackend.stop()
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }

    private func restoreLocalBackend(message: String) {
        transition = true
        status.text = message
        Task {
            defer {
                self.transition = false
                self.toggle.setTitle("Connect VPN", for: .normal)
                self.toggle.isEnabled = true
            }
            do { self.showManagement(try await self.offlineBackend.start()) }
            catch { self.status.text = error.localizedDescription }
        }
    }

    private func showManagement(_ session: LocalSession) {
        guard session.endpoint != displayedURL,
              session.endpoint.scheme == "http", session.endpoint.host == "127.0.0.1" else { return }
        displayedURL = session.endpoint
        let properties: [HTTPCookiePropertyKey: Any] = [
            .name: "ackwrap_api_token", .value: session.token, .domain: "127.0.0.1",
            .path: "/api", HTTPCookiePropertyKey("HttpOnly"): "TRUE"
        ]
        guard let cookie = HTTPCookie(properties: properties) else { return }
        web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
            guard self.displayedURL == session.endpoint else { return }
            self.web.load(URLRequest(url: session.endpoint))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let local = url?.scheme == "http" && url?.host == "127.0.0.1" && url?.port == displayedURL?.port
        decisionHandler(local ? .allow : .cancel)
    }
}

private final class OfflineBackend {
    private let queue = DispatchQueue(label: "org.ackwrap.app-backend")
    private var session: LocalSession?

    func start() async throws -> LocalSession {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if let session = self.session { return session }
                    let session = try NativeBackend.start(context: 0, open: { _, _ in -1 }, close: { _ in 0 })
                    self.session = session
                    return session
                })
            }
        }
    }

    func stop() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.session = nil
                continuation.resume(with: Result { try NativeBackend.check(AckwrapStop()) })
            }
        }
    }
}
