import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var channel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let icon = NSApp.applicationIconImage.copy() as? NSImage
    icon?.size = NSSize(width: 18, height: 18)
    statusItem.button?.image = icon
    statusItem.button?.toolTip = "Ackwrap"
    let channel = FlutterMethodChannel(
      name: "ackwrap/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "setDesktopLanguage" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let labels = call.arguments as? [String: String] else {
        result(FlutterError(code: "invalid_arguments", message: nil, details: nil))
        return
      }
      self?.updateMenu(labels)
      result(nil)
    }
    self.channel = channel

    super.awakeFromNib()
  }

  private func updateMenu(_ labels: [String: String]) {
    let menu = NSMenu()
    for (key, fallback, action) in [
      ("open", "Open panel", #selector(showPanel)),
      ("stop", "Stop core", #selector(stopCore)),
      ("quit", "Quit panel", #selector(quitPanel)),
    ] {
      if key == "quit" { menu.addItem(.separator()) }
      let item = NSMenuItem(title: labels[key] ?? fallback, action: action, keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    statusItem.menu = menu
  }

  @objc private func showPanel() {
    makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc private func stopCore() {
    showPanel()
    channel?.invokeMethod("stopCore", arguments: nil)
  }

  @objc private func quitPanel() {
    NSApp.terminate(nil)
  }
}
