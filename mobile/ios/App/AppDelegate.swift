import Flutter
import FlutterPluginRegistrant
import UIKit

@main
final class AppDelegate: FlutterAppDelegate {}

final class SceneDelegate: FlutterSceneDelegate {
    private let engine = FlutterEngine(name: "Ackwrap")
    private let vpn = VPNController.shared
    private var channel: FlutterMethodChannel?

    override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                        options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        engine.run()
        GeneratedPluginRegistrant.register(with: engine)
        let channel = FlutterMethodChannel(name: "org.ackwrap.mobile/vpn", binaryMessenger: engine.binaryMessenger)
        self.channel = channel
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self else { return result(FlutterMethodNotImplemented) }
            switch call.method {
            case "state": break
            case "connect": self.vpn.connect()
            case "disconnect": self.vpn.disconnect()
            case "retry": self.vpn.retry()
            case "proxyChanged":
                WidgetBridge.reload()
                return result(nil)
            default: return result(FlutterMethodNotImplemented)
            }
            result(self.snapshot(self.vpn.state))
        }
        vpn.onChange = { [weak self] state in
            guard let self else { return }
            self.channel?.invokeMethod("changed", arguments: self.snapshot(state))
        }
        vpn.start()
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
        self.window = window
        window.makeKeyAndVisible()
        super.scene(scene, willConnectTo: session, options: connectionOptions)
    }

    private func snapshot(_ state: VPNController.State) -> [String: Any] {
        var result: [String: Any] = [
            "connected": state.connected, "pending": state.pending,
            "error": state.error ?? ""
        ]
        if state.session?.meshOnly == true {
            result["errorZh"] = "仅 AckTier 组网已连接，代理未连接。"
            result["errorEn"] = "AckTier mesh only. Proxy disconnected."
        }
        result["filesDir"] = try? NativeBackend.directory.path
        result["endpoint"] = state.session?.endpoint.absoluteString
        result["token"] = state.session?.token
        return result
    }
}
