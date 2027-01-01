import Darwin
import Foundation
import NetworkExtension
import os

struct TunnelSettings: Decodable {
    let addresses: [String]
    let routes: [String]
    let excludeRoutes: [String]?
    let dns: [String]?
    let mtu: Int
    let splitOnly: Bool?

    private enum CodingKeys: String, CodingKey {
        case addresses, routes, dns, mtu
        case excludeRoutes = "exclude_routes"
        case splitOnly = "split_only"
    }

    private struct Prefix {
        let address: String
        let bits: Int
        var isIPv6: Bool { address.contains(":") }
        var mask: String {
            let value = bits == 0 ? 0 : UInt32.max << (32 - bits)
            return [24, 16, 8, 0].map { String((value >> $0) & 255) }.joined(separator: ".")
        }
        var route4: NEIPv4Route {
            bits == 0 ? NEIPv4Route.default() : NEIPv4Route(destinationAddress: address, subnetMask: mask)
        }
        var route6: NEIPv6Route {
            bits == 0 ? NEIPv6Route.default() : NEIPv6Route(destinationAddress: address, networkPrefixLength: NSNumber(value: bits))
        }

        init(_ value: String) throws {
            let fields = value.split(separator: "/", maxSplits: 1)
            guard fields.count == 2, let length = Int(fields[1]) else {
                throw VPNError("Invalid packet tunnel prefix")
            }
            address = String(fields[0])
            bits = length
            guard (0...(isIPv6 ? 128 : 32)).contains(bits) else {
                throw VPNError("Invalid packet tunnel prefix length")
            }
        }
    }

    func networkSettings() throws -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: mtu)
        let addresses = try addresses.map(Prefix.init)
        let routes = try routes.map(Prefix.init)
        let excluded = try (excludeRoutes ?? []).map(Prefix.init)
        let v4 = addresses.filter { !$0.isIPv6 }
        if !v4.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: v4.map(\.address), subnetMasks: v4.map(\.mask))
            ipv4.includedRoutes = routes.filter { !$0.isIPv6 }.map(\.route4)
            ipv4.excludedRoutes = excluded.filter { !$0.isIPv6 }.map(\.route4)
            settings.ipv4Settings = ipv4
        }
        let v6 = addresses.filter(\.isIPv6)
        if !v6.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: v6.map(\.address), networkPrefixLengths: v6.map { NSNumber(value: $0.bits) })
            ipv6.includedRoutes = routes.filter(\.isIPv6).map(\.route6)
            ipv6.excludedRoutes = excluded.filter(\.isIPv6).map(\.route6)
            settings.ipv6Settings = ipv6
        }
        if let dns, !dns.isEmpty {
            let resolver = NEDNSSettings(servers: dns)
            // Match sing-box for Apple: a default IPv4 route already makes
            // this the default resolver. Only split routes need a catch-all.
            if settings.ipv4Settings?.includedRoutes?.contains(where: { $0.destinationSubnetMask == "0.0.0.0" }) != true {
                resolver.matchDomains = [""]
                resolver.matchDomainsNoSearch = true
            }
            settings.dnsSettings = resolver
        }
        return settings
    }
}

final class PacketFlowBridge {
    private let flow: NEPacketTunnelFlow
    private let queue = DispatchQueue(label: "org.ackwrap.packet-flow", autoreleaseFrequency: .workItem)
    private let ownedDescriptor: Int32
    private let flowDescriptor: Int32
    private let mtu: Int
    private var readSource: DispatchSourceRead?
    private var reportedWriteFailure = false
    private let log = Logger(subsystem: "org.ackwrap.mobile", category: "packet-flow")

    init(flow: NEPacketTunnelFlow, mtu: Int) throws {
        let descriptors = try Self.makeChannel(mtu: mtu)
        self.flow = flow
        self.mtu = mtu
        ownedDescriptor = descriptors[0]
        flowDescriptor = descriptors[1]
    }

    static func makeChannel(mtu: Int) throws -> [Int32] {
        var descriptors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
            throw VPNError("Could not allocate the packet tunnel channel")
        }
        for descriptor in descriptors {
            var noSignal: Int32 = 1
            // Darwin limits each UNIX datagram by SO_SNDBUF. The default can
            // be smaller than the tunnel's MTU plus the address-family header.
            let length = socklen_t(MemoryLayout<Int32>.size)
            for option in [SO_SNDBUF, SO_RCVBUF] {
                var capacity: Int32 = 256 * 1024
                if setsockopt(descriptor, SOL_SOCKET, option, &capacity, length) != 0 {
                    capacity = Int32(mtu + 4)
                    guard setsockopt(descriptor, SOL_SOCKET, option, &capacity, length) == 0 else {
                        descriptors.forEach { _ = Darwin.close($0) }
                        throw VPNError("Could not size the packet tunnel channel")
                    }
                }
            }
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
                  fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, length) == 0 else {
                descriptors.forEach { _ = Darwin.close($0) }
                throw VPNError("Could not configure the packet tunnel channel")
            }
        }
        return descriptors
    }

    func start() -> Int32 {
        queue.sync {
            let source = DispatchSource.makeReadSource(fileDescriptor: flowDescriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.writeToDevice() }
            source.setCancelHandler { [flowDescriptor] in _ = Darwin.close(flowDescriptor) }
            readSource = source
            source.resume()
            return ownedDescriptor
        }
    }

    func stop() {
        queue.sync {
            guard let source = readSource else { return }
            readSource = nil
            source.cancel()
            Darwin.close(ownedDescriptor)
        }
    }

    func sendToCore(_ packets: [Data], protocols: [NSNumber]) {
        queue.sync {
            guard self.readSource != nil else { return }
            for (packet, family) in zip(packets, protocols) {
                var header = family.uint32Value.bigEndian
                var frame = withUnsafeBytes(of: &header) { Data($0) }
                frame.append(packet)
                let sent = frame.withUnsafeBytes {
                    send(self.flowDescriptor, $0.baseAddress, $0.count, 0)
                }
                if sent < 0 && !reportedWriteFailure {
                    let code = errno
                    reportedWriteFailure = true
                    log.error("Could not forward packet to core, errno=\(code)")
                }
            }
        }
    }

    private func writeToDevice() {
        var buffer = [UInt8](repeating: 0, count: mtu + 4)
        // Bound each drain so teardown can run under sustained traffic.
        var packets: [Data] = []
        var protocols: [NSNumber] = []
        for _ in 0..<64 {
            let count = buffer.withUnsafeMutableBytes {
                recv(flowDescriptor, $0.baseAddress, $0.count, 0)
            }
            if count <= 4 { break }
            let family = (Int32(buffer[2]) << 8) | Int32(buffer[3])
            if family == AF_INET || family == AF_INET6 {
                packets.append(Data(buffer[4..<count]))
                protocols.append(NSNumber(value: family))
            }
        }
        if !packets.isEmpty { _ = flow.writePackets(packets, withProtocols: protocols) }
    }
}

// The Network Extension permits one pending packet read. Keep that read
// associated with the provider, including while the core configuration reloads.
final class PacketFlowReader {
    private let flow: NEPacketTunnelFlow
    private let queue = DispatchQueue(label: "org.ackwrap.packet-reader", autoreleaseFrequency: .workItem)
    private var bridge: PacketFlowBridge?
    private var reading = false

    init(flow: NEPacketTunnelFlow) { self.flow = flow }

    func attach(_ bridge: PacketFlowBridge?) {
        queue.sync {
            self.bridge = bridge
            readIfNeeded()
        }
    }

    private func readIfNeeded() {
        guard bridge != nil, !reading else { return }
        reading = true
        flow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            self.queue.async {
                self.reading = false
                self.bridge?.sendToCore(packets, protocols: protocols)
                self.readIfNeeded()
            }
        }
    }
}
