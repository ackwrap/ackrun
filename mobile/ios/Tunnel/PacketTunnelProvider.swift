import Foundation
import Network
import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lifecycle = DispatchQueue(label: "org.ackwrap.tunnel-lifecycle", autoreleaseFrequency: .workItem)
    private let tunnelLock = NSLock()
    private let log = Logger(subsystem: "org.ackwrap.mobile", category: "vpn")
    private lazy var reader = PacketFlowReader(flow: packetFlow)
    private var bridge: PacketFlowBridge?
    private var meshOnly = false
    private var session: LocalSession?
    private var monitor: NWPathMonitor?
    private var widgetListener: Int32?
    private var lastWidgetRead = Date.distantPast

    // Hand the extension's underlying Wi-Fi/cellular path to the existing
    // mobile network monitor. The Go host owns and frees the returned string.
    private func currentNetwork() -> UnsafeMutablePointer<CChar>? {
        // Like sing-box for Apple, use the path's preference order. A cellular
        // path can require a connection before usesInterfaceType becomes true.
        guard let path = monitor?.currentPath, path.status != .unsatisfied,
              let link = path.availableInterfaces.first(where: {
                  $0.index > 0 && $0.type != .loopback && !$0.name.hasPrefix("utun")
              }) else { return strdup("[]") }
        let transport: String
        switch link.type {
        case .cellular: transport = "cellular"
        case .wifi: transport = "wifi"
        case .wiredEthernet: transport = "ethernet"
        default: transport = "other"
        }
        let network: [String: Any] = ["name": link.name, "index": link.index,
                                      "transport": transport, "metered": path.isExpensive]
        guard let data = try? JSONSerialization.data(withJSONObject: [network]) else { return nil }
        return strdup(String(decoding: data, as: UTF8.self))
    }

    private var hasMeshTunnelOnly: Bool {
        tunnelLock.lock()
        defer { tunnelLock.unlock() }
        return bridge != nil && meshOnly
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        lifecycle.async {
            do {
                let monitor = NWPathMonitor()
                self.monitor = monitor
                var previousPath: Network.NWPath?
                monitor.pathUpdateHandler = { [log = self.log] path in
                    log.info("VPN underlying path ready=\(path.status == .satisfied) IPv4=\(path.supportsIPv4) IPv6=\(path.supportsIPv6)")
                    // Wake the core on late paths and handovers. It reads currentPath
                    // during initialization even if the first callback arrived early.
                    AckwrapNetworkChanged()
                    if let old = previousPath, old != path { WidgetBridge.reload() }
                    previousPath = path
                }
                monitor.start(queue: DispatchQueue(label: "org.ackwrap.network-path"))
                self.session = try NativeBackend.start(
                    context: UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()),
                    open: { context, settings in
                        guard let pointer = UnsafeRawPointer(bitPattern: context), let settings else { return -1 }
                        let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(pointer).takeUnretainedValue()
                        return provider.openTunnel(settings)
                    },
                    close: { context in
                        guard let pointer = UnsafeRawPointer(bitPattern: context) else { return -1 }
                        let provider = Unmanaged<PacketTunnelProvider>.fromOpaque(pointer).takeUnretainedValue()
                        return provider.closeTunnel()
                    },
                    networks: { context in
                        guard let pointer = UnsafeRawPointer(bitPattern: context) else { return nil }
                        // This periodic callback runs on Go-owned threads with no UIKit run loop.
                        return autoreleasepool {
                            Unmanaged<PacketTunnelProvider>.fromOpaque(pointer).takeUnretainedValue().currentNetwork()
                        }
                    }
                )
                // Until NWPath is available, the provider uses Darwin's default route.
                do {
                    try NativeBackend.check(AckwrapConnectVPN())
                } catch {
                    guard self.hasMeshTunnelOnly else { throw error }
                    self.log.error("Proxy startup failed. Keeping the AckTier tunnel active.")
                }
                TunnelExit.started()
                self.startWidgetUpdates()
                completionHandler(nil)
            } catch {
                TunnelStartFailure.record(error, attempt: options?["attempt"] as? String, backendReady: self.session != nil)
                self.shutdown()
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        log.notice("VPN provider stopped, reason=\(reason.rawValue, privacy: .public)")
        lifecycle.async {
            TunnelExit.stopped(reason)
            self.shutdown()
            completionHandler()
        }
    }

    override func wake() {
        AckwrapNetworkChanged()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        lifecycle.async {
            guard messageData == Data("local-session".utf8), var session = self.session else {
                completionHandler?(nil)
                return
            }
            session.meshOnly = self.hasMeshTunnelOnly
            completionHandler?(try? JSONEncoder().encode(session))
        }
    }

    private func startWidgetUpdates() {
        // A widget timeline can request counters, but never a session or an
        // action. Read only on demand and coalesce concurrent widget sizes.
        var token: Int32 = 0
        let status = notify_register_dispatch(WidgetBridge.request, &token, lifecycle) { [weak self] _ in
            guard let self, self.session != nil, Date().timeIntervalSince(self.lastWidgetRead) >= 3,
                  let id = WidgetBridge.connection else { return }
            self.lastWidgetRead = Date()
            // Read both counters on the lifecycle queue, serialized with shutdown.
            var uploaded: Int64 = 0
            var downloaded: Int64 = 0
            if AckwrapReadTrafficTotals(&uploaded, &downloaded) == 1 {
                WidgetBridge.publish(.init(connection: id, uploaded: uploaded, downloaded: downloaded))
            } else {
                WidgetBridge.clearTraffic(for: id)
            }
            WidgetBridge.acknowledge()
        }
        if status == NOTIFY_STATUS_OK { widgetListener = token }
        WidgetBridge.connected()
    }

    private func shutdown() {
        if let widgetListener { notify_cancel(widgetListener) }
        widgetListener = nil
        lastWidgetRead = .distantPast
        WidgetBridge.disconnected()
        do { try NativeBackend.check(AckwrapStop()) }
        catch { log.error("Could not shut down the local backend") }
        _ = closeTunnel()
        monitor?.cancel()
        monitor = nil
        session = nil
    }

    private func openTunnel(_ json: UnsafePointer<CChar>) -> Int32 {
        tunnelLock.lock()
        defer { tunnelLock.unlock() }
        do {
            let settings = try JSONDecoder().decode(TunnelSettings.self, from: Data(String(cString: json).utf8))
            let network = try settings.networkSettings()
            let next = try PacketFlowBridge(flow: packetFlow, mtu: settings.mtu)
            let descriptor = next.start()
            do {
                try apply(network)
            } catch {
                next.stop()
                throw error
            }
            // Keep the previous bridge until the OS accepts the new routes.
            let previous = bridge
            bridge = next
            meshOnly = settings.splitOnly == true
            reader.attach(next)
            previous?.stop()
            return descriptor
        } catch {
            log.error("System refused to configure Packet Tunnel")
            return -1
        }
    }

    private func closeTunnel() -> Int32 {
        tunnelLock.lock()
        defer { tunnelLock.unlock() }
        guard let bridge else { return 0 }
        reader.attach(nil)
        bridge.stop()
        self.bridge = nil
        meshOnly = false
        do {
            try apply(nil)
            return 0
        } catch {
            log.error("System refused to clear Packet Tunnel settings")
            return -1
        }
    }

    private func apply(_ settings: NEPacketTunnelNetworkSettings?) throws {
        let completed = DispatchSemaphore(value: 0)
        var failure: Error?
        setTunnelNetworkSettings(settings) { error in
            failure = error
            completed.signal()
        }
        guard completed.wait(timeout: .now() + 10) == .success else {
            throw VPNError("Timed out setting up the system VPN")
        }
        if let failure { throw failure }
    }
}
