import UIKit
import WebKit

final class VPNViewController: UIViewController, WKNavigationDelegate {
    private let vpn = VPNController()
    private let web: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()
    private var displayedURL: URL?
    private var displayedToken: String?

    override func loadView() {
        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        web.navigationDelegate = self
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isOpaque = false
        applyTheme("dark")
        web.configuration.userContentController.add(MobileBridge(self), name: "ackwrap")
        vpn.onChange = { [weak self] state in self?.render(state) }
        vpn.start()
    }

    private func applyTheme(_ theme: String) {
        overrideUserInterfaceStyle = theme == "light" ? .light : .dark
        web.backgroundColor = theme == "light" ? .white : UIColor(red: 17/255, green: 18/255, blue: 20/255, alpha: 1)
        web.scrollView.backgroundColor = web.backgroundColor
        setNeedsStatusBarAppearanceUpdate()
    }

    private func render(_ state: VPNController.State) {
        if let session = state.session, session.endpoint != displayedURL || session.token != displayedToken {
            showManagement(session)
        } else if displayedURL != nil {
            publishState()
        }
        if let error = state.error, state.session == nil {
            showFailure(error)
        }
    }

    private func showFailure(_ error: String) {
        guard presentedViewController == nil else { return }
        let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        let alert = UIAlertController(title: "Ackwrap", message: error, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: zh ? "重试" : "Retry", style: .default) { [weak self] _ in
            self?.displayedURL = nil
            self?.vpn.retry()
        })
        if vpn.state.connected {
            alert.addAction(UIAlertAction(title: zh ? "断开 VPN" : "Disconnect VPN", style: .destructive) { [weak self] _ in
                self?.vpn.disconnect()
            })
        }
        present(alert, animated: true)
    }

    // AppLayout reads this bridge synchronously before mounting its mobile controls.
    private func installBridge() {
        let scripts = web.configuration.userContentController
        scripts.removeAllUserScripts()
        let status = (try? JSONSerialization.data(withJSONObject: vpn.state.status)) ?? Data()
        let source = """
            window.AckwrapMobile = {
              state: \(String(decoding: status, as: UTF8.self)),
              getVpnState() { return JSON.stringify(this.state) },
              toggleVpn() { window.webkit.messageHandlers.ackwrap.postMessage('toggle') },
              connectVpn() { window.webkit.messageHandlers.ackwrap.postMessage('connect') },
              disconnectVpn() { window.webkit.messageHandlers.ackwrap.postMessage('disconnect') },
              setTheme(theme) { window.webkit.messageHandlers.ackwrap.postMessage(theme) }
            }
            """
        scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    private func publishState() {
        web.callAsyncJavaScript("""
            if (window.AckwrapMobile) {
              window.AckwrapMobile.state = state
              window.dispatchEvent(new CustomEvent('ackwrap-mobile-vpn', { detail: state }))
            }
            """, arguments: ["state": vpn.state.status], in: nil, in: .page, completionHandler: nil)
    }

    private final class MobileBridge: NSObject, WKScriptMessageHandler {
        weak var owner: VPNViewController?

        init(_ owner: VPNViewController) { self.owner = owner }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard let owner, message.frameInfo.isMainFrame, origin.protocol == "http",
                  origin.host == "127.0.0.1", origin.port == owner.displayedURL?.port,
                  let command = message.body as? String else { return }
            switch command {
            case "dark", "light": owner.applyTheme(command)
            case "toggle": owner.vpn.state.connected ? owner.vpn.disconnect() : owner.vpn.connect()
            case "connect": owner.vpn.connect()
            case "disconnect": owner.vpn.disconnect()
            default: break
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        publishState()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, !vpn.state.pending else { return }
        showFailure(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        displayedURL = nil
        vpn.retry()
    }

    private func showManagement(_ session: LocalSession) {
        guard session.endpoint != displayedURL || session.token != displayedToken,
              session.endpoint.scheme == "http", session.endpoint.host == "127.0.0.1" else { return }
        let properties: [HTTPCookiePropertyKey: Any] = [
            .name: "ackwrap_api_token", .value: session.token, .domain: "127.0.0.1",
            .path: "/api", HTTPCookiePropertyKey("HttpOnly"): "TRUE"
        ]
        guard let cookie = HTTPCookie(properties: properties) else { return }
        displayedURL = session.endpoint
        displayedToken = session.token
        installBridge()
        web.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) {
            guard self.displayedURL == session.endpoint, self.displayedToken == session.token else { return }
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
