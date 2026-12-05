import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var channel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = frame
    if let visibleFrame = (screen ?? NSScreen.main)?.visibleFrame {
      let width = min(windowFrame.width, visibleFrame.width)
      let height = min(windowFrame.height, visibleFrame.height)
      windowFrame = NSRect(
        x: visibleFrame.midX - width / 2, y: visibleFrame.midY - height / 2,
        width: width, height: height)
    }
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let icon = NSApp.applicationIconImage.copy() as? NSImage
    icon?.size = NSSize(width: 18, height: 18)
    statusItem.button?.image = icon
    statusItem.button?.toolTip = "Ackwrap"
    updateMenu([:])
    let channel = FlutterMethodChannel(
      name: "ackwrap/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "managedServiceConnection" {
        result(self?.managedServiceConnection())
        return
      }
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

  override func performClose(_ sender: Any?) {
    orderOut(sender)
  }

  private func managedServiceConnection() -> [String: Any]? {
    let uid = geteuid()
    guard uid != 0 else { return nil }
    let path = URL(fileURLWithPath: "/Library/Ackwrap/PanelConnections/\(uid).json")
    guard let file = try? FileHandle(forReadingFrom: path) else { return nil }
    defer { file.closeFile() }
    let bytes = file.readData(ofLength: 1025)
    guard bytes.count <= 1024,
      let record = String(data: bytes, encoding: .utf8),
      let fields = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
      let number = fields["pid"] as? Int, let pid = pid_t(exactly: number), pid > 0
    else { return nil }

    var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    let queryLength = u_int(query.count)
    var process = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&query, queryLength, &process, &size, nil, 0) == 0,
      size == MemoryLayout<kinfo_proc>.stride, process.kp_eproc.e_ucred.cr_uid == 0
    else { return nil }
    let name = withUnsafeBytes(of: process.kp_proc.p_comm) { bytes in
      String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
    return name == "ackwrap" ? ["pid": number, "record": record] : nil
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
