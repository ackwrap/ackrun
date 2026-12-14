import Foundation
import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let lifecycle = DispatchQueue(label: "org.ackwrap.tunnel-lifecycle")
    private let tunnelLock = NSLock()
    private let log = Logger(subsystem: "org.ackwrap.mobile", category: "vpn")
    private lazy var reader = PacketFlowReader(flow: packetFlow)
    private var bridge: PacketFlowBridge?
    private var meshOnly = false
    private var session: LocalSession?

    private var hasMeshTunnelOnly: Bool {
        tunnelLock.lock()
        defer { tunnelLock.unlock() }
        return bridge != nil && meshOnly
    }

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        lifecycle.async {
            do {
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
                    }
                )
                do {
                    try NativeBackend.check(AckwrapConnectVPN())
                } catch {
                    guard self.hasMeshTunnelOnly else { throw error }
                    self.log.error("Proxy startup failed. Keeping the AckTier tunnel active.")
                }
                completionHandler(nil)
            } catch {
                self.shutdown()
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        lifecycle.async {
            self.shutdown()
            completionHandler()
        }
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

    private func shutdown() {
        do { try NativeBackend.check(AckwrapStop()) }
        catch { log.error("Could not shut down the local backend") }
        _ = closeTunnel()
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
