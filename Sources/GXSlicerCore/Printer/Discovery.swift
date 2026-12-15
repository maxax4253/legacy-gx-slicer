import Darwin
import Foundation

/// A printer found on the network.
public struct FoundPrinter: Identifiable, Hashable, Sendable {
    public var host: String
    /// The printer's name: from its discovery answer, or from asking it (M115).
    public var name: String?
    /// Its machine type, when it was asked (M115).
    public var type: String? = nil
    public var port: UInt16
    public var id: String { "\(host):\(port)" }

    public init(host: String, name: String?, type: String? = nil, port: UInt16) {
        self.host = host; self.name = name; self.type = type; self.port = port
    }

    public var title: String { name.map { "\($0) – \(host)" } ?? host }
}

/// Finds Voxel (and other Flashforge-family) printers on the local network, two ways:
///
/// 1. Discovery message: the same "who's there?" datagram FlashPrint sends to the multicast
///    group 225.0.0.9, port 19000. Printers answer with their name.
/// 2. If routers block that: a quick check of every address on this Mac's own subnet for
///    something accepting connections on the printer port 8899. Each one that does is then asked
///    what it is (M115, read-only), so the list shows real names and leaves out anything that
///    isn't a printer. Nothing on a printer can change.
public enum PrinterDiscovery {
    public static let multicastGroup = "225.0.0.9"
    public static let discoveryPort: UInt16 = 19000

    public struct Target: Sendable {
        public var host: String
        public var port: UInt16
        public init(host: String, port: UInt16) { self.host = host; self.port = port }
    }

    /// Searches for about `seconds`. `printerPort` is the TCP port printers are reported on.
    public static func search(seconds: Double = 2.5,
                              targets: [Target] = [Target(host: multicastGroup, port: discoveryPort),
                                                   Target(host: "255.255.255.255", port: discoveryPort)],
                              scanSubnet: Bool = true,
                              printerPort: UInt16 = VoxelProtocol.port,
                              skipAsking: Set<String> = []) async -> [FoundPrinter] {
        async let answered = Task.detached { ask(targets: targets, seconds: seconds) }.value
        async let scanned = scanSubnet ? Task.detached { scan(port: printerPort, seconds: min(seconds, 1.5)) }.value : []
        var byHost = [String: FoundPrinter]()
        for (host, name) in await answered { byHost[host] = FoundPrinter(host: host, name: name, port: printerPort) }
        // Ask the hosts that only showed up in the scan what they are, all at once.
        let unknown = await scanned.filter { byHost[$0] == nil }
        await withTaskGroup(of: FoundPrinter?.self) { group in
            for host in unknown {
                group.addTask {
                    // The printer the app is already talking to: don't disturb it, just list it.
                    if skipAsking.contains(host) { return FoundPrinter(host: host, name: nil, port: printerPort) }
                    guard let info = VoxelClient.identify(host: host, port: printerPort) else { return nil }
                    return FoundPrinter(host: host, name: info.name ?? info.type, type: info.type, port: printerPort)
                }
            }
            for await f in group { if let f { byHost[f.host] = f } }
        }
        return byHost.values.sorted { ($0.name == nil ? 1 : 0, $0.host) < ($1.name == nil ? 1 : 0, $1.host) }
    }

    /// Asks one address directly (for "Add by IP address"). nil if no printer answers there.
    public static func lookUp(host: String, port: UInt16 = VoxelProtocol.port) async -> FoundPrinter? {
        await Task.detached {
            VoxelClient.identify(host: host, port: port, timeout: 4).map {
                FoundPrinter(host: host, name: $0.name ?? $0.type, type: $0.type, port: port)
            }
        }.value
    }

    // MARK: Discovery message

    /// Sends the discovery datagram and collects answers: (sender address, printer name).
    static func ask(targets: [Target], seconds: Double) -> [(String, String)] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        var ttl: UInt8 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }

        // 20 bytes, as FlashPrint-family tools send; printers answer whatever the content.
        let message = [UInt8](repeating: 0, count: 20)
        for t in targets {
            var to = sockaddr_in()
            to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            to.sin_family = sa_family_t(AF_INET)
            to.sin_port = t.port.bigEndian
            to.sin_addr.s_addr = inet_addr(t.host)
            _ = message.withUnsafeBytes { buf in
                withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var found = [(String, String)]()
        let deadline = Date().addingTimeInterval(seconds)
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { break }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, Int32(left * 1000)) > 0 else { break }
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            let host = String(cString: inet_ntoa(from.sin_addr))
            if let name = printerName(in: Array(buf[0..<n])), !found.contains(where: { $0.0 == host }) {
                found.append((host, name))
            }
        }
        return found
    }

    /// The name at the start of a discovery answer (text up to the first zero byte).
    /// Our own outgoing message (all zeros) has none, so it's ignored if it loops back.
    public static func printerName(in reply: [UInt8]) -> String? {
        let text = reply.prefix { $0 != 0 }
        guard text.count >= 1, text.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
        let s = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    // MARK: Subnet check

    /// This Mac's IPv4 networks (address, netmask), skipping loopback and very large networks.
    static func localNetworks() -> [(UInt32, UInt32)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out = [(UInt32, UInt32)]()
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let i = cur {
            defer { cur = i.pointee.ifa_next }
            let flags = Int32(i.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET),
                  let m = i.pointee.ifa_netmask else { continue }
            let addr = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            // At most 1024 addresses; skip self-assigned 169.254 networks.
            guard mask >= 0xFFFF_FC00, addr >> 16 != 0xA9FE else { continue }
            out.append((addr, mask))
        }
        return out
    }

    /// Addresses on this Mac's networks that accept a connection on `port`.
    static func scan(port: UInt16, seconds: Double) -> [String] {
        var hosts = [UInt32]()
        for (addr, mask) in localNetworks() {
            let net = addr & mask, broadcast = net | ~mask
            var h = net + 1
            while h < broadcast { if h != addr { hosts.append(h) }; h += 1 }
        }
        var open = [String]()
        // In batches, so we never hold too many sockets at once.
        for batch in stride(from: 0, to: hosts.count, by: 200).map({ Array(hosts[$0..<min($0 + 200, hosts.count)]) }) {
            var fds = [(Int32, UInt32)]()
            for h in batch {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                guard fd >= 0 else { continue }
                var one: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
                var a = sockaddr_in()
                a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                a.sin_family = sa_family_t(AF_INET)
                a.sin_port = port.bigEndian
                a.sin_addr.s_addr = h.bigEndian
                let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                if r == 0 || errno == EINPROGRESS { fds.append((fd, h)) } else { close(fd) }
            }
            let deadline = Date().addingTimeInterval(seconds)
            var pending = fds
            while !pending.isEmpty, deadline.timeIntervalSinceNow > 0 {
                var polls = pending.map { pollfd(fd: $0.0, events: Int16(POLLOUT), revents: 0) }
                guard poll(&polls, nfds_t(polls.count), Int32(deadline.timeIntervalSinceNow * 1000)) > 0 else { break }
                var still = [(Int32, UInt32)]()
                for (k, p) in polls.enumerated() {
                    if p.revents == 0 { still.append(pending[k]); continue }
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(p.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    if err == 0 {
                        let ina = in_addr(s_addr: pending[k].1.bigEndian)
                        open.append(String(cString: inet_ntoa(ina)))
                    }
                    close(p.fd)
                }
                pending = still
            }
            for (fd, _) in pending { close(fd) }
        }
        return open
    }
}
