import CryptoKit
import Foundation
import Security

#if canImport(Darwin)
    import Darwin
#endif

nonisolated enum SyncNetwork: String, Sendable {
    case lan = "局域网"
    case tailscale = "Tailscale"
    case ipv6 = "IPv6"
    case loopback = "本机"
}

nonisolated struct DiscoveredPeer: Identifiable, Equatable, Sendable {
    let address: String
    let fingerprint: String
    var id: String { fingerprint + "@" + address }
    var shortFingerprint: String { String(fingerprint.prefix(10)) }
}

nonisolated enum PocketNet {
    static let servicePort = 39761
    static let discoveryPort: UInt16 = 39762

    static func parseEndpoint(_ raw: String) -> (host: String, port: Int)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 96, !s.contains("%") else { return nil }
        if s.hasPrefix("[") {
            guard let close = s.firstIndex(of: "]") else { return nil }
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = String(s[s.index(after: close)...])
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else { return nil }
            guard ipv6Bytes(host) != nil else { return nil }
            return (host.lowercased(), port)
        } else {
            let parts = s.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
            let host = String(parts[0])
            guard ipv4Bytes(host) != nil else { return nil }
            return (host, port)
        }
    }

    static func formatEndpoint(host: String, port: Int) -> String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    static func ipv4Bytes(_ ip: String) -> [UInt8]? {
        var addr = in_addr()
        guard ip.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        let v = UInt32(bigEndian: addr.s_addr)
        return [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func ipv6Bytes(_ ip: String) -> [UInt8]? {
        guard !ip.contains("%") else { return nil }
        var addr = in6_addr()
        guard ip.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func classify(_ host: String, allowLoopback: Bool = false) -> SyncNetwork? {
        if let v4 = ipv4Bytes(host) {
            if allowLoopback && v4[0] == 127 { return .loopback }
            // Tailscale CGNAT 100.64.0.0/10 excluding service ranges
            if v4[0] == 100 && (v4[1] & 0xC0) == 0x40 {
                if v4[1] == 100 && (v4[2] == 0 || v4[2] == 100) { return nil }
                if v4[1] == 115 && (v4[2] == 92 || v4[2] == 93) { return nil }
                return .tailscale
            }
            if v4[0] == 10 { return .lan }
            if v4[0] == 192 && v4[1] == 168 { return .lan }
            if v4[0] == 172 && (16...31).contains(v4[1]) { return .lan }
            return nil
        }
        if let v6 = ipv6Bytes(host) {
            if allowLoopback && v6.dropLast().allSatisfy({ $0 == 0 }) && v6.last == 1 { return .loopback }
            // Tailscale IPv6 fd7a:115c:a1e0::/48
            if v6[0] == 0xFD && v6[1] == 0x7A && v6[2] == 0x11 && v6[3] == 0x5C && v6[4] == 0xA1 && v6[5] == 0xE0 {
                return .tailscale
            }
            // ULA fc00::/7
            if (v6[0] & 0xFE) == 0xFC { return .lan }
            // Global unicast 2000::/3
            if (v6[0] & 0xE0) == 0x20 { return .ipv6 }
            return nil
        }
        return nil
    }

    static func sameIPv4Subnet(_ a: String, _ b: String, prefixBits: Int = 24) -> Bool {
        guard let ba = ipv4Bytes(a), let bb = ipv4Bytes(b), (1...32).contains(prefixBits) else { return false }
        let mask: UInt32 = prefixBits == 32 ? 0xFFFF_FFFF : (~UInt32(0) << (32 - prefixBits))
        let va = (UInt32(ba[0]) << 24) | (UInt32(ba[1]) << 16) | (UInt32(ba[2]) << 8) | UInt32(ba[3])
        let vb = (UInt32(bb[0]) << 24) | (UInt32(bb[1]) << 16) | (UInt32(bb[2]) << 8) | UInt32(bb[3])
        return (va & mask) == (vb & mask)
    }

    /// Enumerates routable local IPv4/IPv6 addresses (LAN, Tailscale, Global IPv6).
    static func localAddresses() -> [(ip: String, network: SyncNetwork, prefix: Int)] {
        var result: [(String, SyncNetwork, Int)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var seen = Set<String>()
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            defer { ptr = cur.pointee.ifa_next }
            guard let addr = cur.pointee.ifa_addr else { continue }
            let flags = Int32(cur.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(addr.pointee.sa_len)
            guard getnameinfo(addr, len, &hostBuf, socklen_t(hostBuf.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let raw = String(cString: hostBuf)
            let ip = raw.split(separator: "%").first.map(String.init) ?? raw
            guard let net = classify(ip), seen.insert(ip).inserted else { continue }
            var prefix = 24
            if family == AF_INET, let maskPtr = cur.pointee.ifa_netmask {
                let sin = maskPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                prefix = UInt32(bigEndian: sin.sin_addr.s_addr).nonzeroBitCount
            }
            result.append((ip, net, prefix))
        }
        return result
    }

    static func orderPairingEndpoints(
        _ endpoints: [String], local: [(ip: String, network: SyncNetwork, prefix: Int)]? = nil,
        allowLoopback: Bool = false
    ) -> [String] {
        let localAddrs = local ?? localAddresses()
        let hasTailscale = localAddrs.contains { $0.network == .tailscale }
        let localLAN = localAddrs.filter { $0.network == .lan && ipv4Bytes($0.ip) != nil }

        func score(_ ep: String) -> Int {
            guard let parsed = parseEndpoint(ep), let net = classify(parsed.host, allowLoopback: allowLoopback) else {
                return 99
            }
            if net == .lan && localLAN.contains(where: { sameIPv4Subnet($0.ip, parsed.host, prefixBits: $0.prefix) }) {
                return 0
            }
            if net == .tailscale { return hasTailscale ? 1 : 4 }
            if net == .lan || net == .loopback { return 2 }
            return 3
        }

        let filtered = endpoints.filter { ep in
            guard let p = parseEndpoint(ep), let net = classify(p.host, allowLoopback: allowLoopback) else {
                return false
            }
            return net != .tailscale || hasTailscale
        }
        let pool = filtered.isEmpty ? endpoints : filtered
        return pool.enumerated().sorted { a, b in
            let sa = score(a.element)
            let sb = score(b.element)
            return sa == sb ? a.offset < b.offset : sa < sb
        }.map(\.element)
    }

    static func cachedRoutes(
        current: String, advertised: [String], previous: [String], allowLoopback: Bool = false
    ) -> [String] {
        let fresh = ([current] + advertised).filter { ep in
            guard let p = parseEndpoint(ep), p.port == servicePort || allowLoopback else { return false }
            return classify(p.host, allowLoopback: allowLoopback) != nil
        }
        let all = fresh + previous.filter { ep in
            guard let p = parseEndpoint(ep), p.port == servicePort || allowLoopback else { return false }
            return classify(p.host, allowLoopback: allowLoopback) != nil
        }
        func firstMatching(_ predicate: (String, SyncNetwork) -> Bool) -> String? {
            all.first { ep in
                guard let p = parseEndpoint(ep), let net = classify(p.host, allowLoopback: allowLoopback) else {
                    return false
                }
                return predicate(p.host, net)
            }
        }
        let preserved = [
            firstMatching { host, net in net == .tailscale && ipv4Bytes(host) != nil },
            firstMatching { host, net in net == .tailscale && ipv6Bytes(host) != nil },
            firstMatching { _, net in net == .ipv6 },
        ].compactMap { $0 }

        var seen = Set<String>()
        var out: [String] = []
        for ep in preserved + fresh {
            if seen.insert(ep).inserted {
                out.append(ep)
                if out.count >= 24 { break }
            }
        }
        return out
    }
}

/// Persistent storage for paired desktop credentials (Keychain) and sync metadata/baselines (UserDefaults).
nonisolated final class PeerStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix: String
    private let keychainService: String
    private let useKeychain: Bool
    private var memoryCreds: (fingerprint: String, bearer: String)?

    init(
        defaults: UserDefaults = .standard, prefix: String = "pocket.peer.",
        keychainService: String = "desket.pocket.pairing", useKeychain: Bool = true
    ) {
        self.defaults = defaults
        self.prefix = prefix
        self.keychainService = keychainService
        self.useKeychain = useKeychain
    }

    private var secQuery: JSON {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "peer",
        ]
    }

    var address: String {
        get { defaults.string(forKey: prefix + "address") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "address") }
    }

    var scopes: Set<String> {
        get {
            if let arr = defaults.stringArray(forKey: prefix + "scopes") { return Set(arr) }
            return ["preferences", "worldbook", "model"]
        }
        set { defaults.set(Array(newValue).sorted(), forKey: prefix + "scopes") }
    }

    var automatic: Bool {
        get { defaults.object(forKey: prefix + "automatic") as? Bool ?? false }
        set { defaults.set(newValue, forKey: prefix + "automatic") }
    }

    var needsReview: Bool {
        get { defaults.bool(forKey: prefix + "needsReview") }
        set { defaults.set(newValue, forKey: prefix + "needsReview") }
    }

    var endpoints: [String] {
        get { defaults.stringArray(forKey: prefix + "endpoints") ?? [] }
        set { defaults.set(newValue, forKey: prefix + "endpoints") }
    }

    var lastNetwork: String {
        get { defaults.string(forKey: prefix + "lastNetwork") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "lastNetwork") }
    }

    var lastSyncSummary: String {
        get { defaults.string(forKey: prefix + "lastSync") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "lastSync") }
    }

    var checkedAt: Double {
        get { defaults.double(forKey: prefix + "checkedAt") }
        set { defaults.set(newValue, forKey: prefix + "checkedAt") }
    }

    var failures: Int {
        get { defaults.integer(forKey: prefix + "failures") }
        set { defaults.set(min(10, max(0, newValue)), forKey: prefix + "failures") }
    }

    var hiddenGroups: Set<String> {
        get { Set(defaults.stringArray(forKey: prefix + "hiddenGroups") ?? []) }
        set {
            let trimmed = Array(newValue).suffix(1000)
            defaults.set(Array(trimmed), forKey: prefix + "hiddenGroups")
        }
    }

    func credentials() -> (fingerprint: String, bearer: String)? {
        if !useKeychain { return memoryCreds }
        var lookup = secQuery
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
            let raw = String(data: data, encoding: .utf8)
        else { return nil }
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    func saveCredentials(fingerprint: String, bearer: String) throws {
        if !useKeychain {
            memoryCreds = (fingerprint, bearer)
            return
        }
        let data = Data("\(fingerprint).\(bearer)".utf8)
        let fields: JSON = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var code = SecItemUpdate(secQuery as CFDictionary, fields as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(secQuery.merging(fields) { _, b in b } as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw PocketError("保存配对凭据失败") }
    }

    var isPaired: Bool { !address.isEmpty && credentials() != nil }

    func baseline(for key: String) -> String? { defaults.string(forKey: prefix + "base." + key) }
    func setBaseline(_ value: String?, for key: String) {
        if let value { defaults.set(value, forKey: prefix + "base." + key) }
        else { defaults.removeObject(forKey: prefix + "base." + key) }
    }

    func remoteRevision(for key: String) -> String? { defaults.string(forKey: prefix + "rev." + key) }
    func setRemoteRevision(_ value: String?, for key: String) {
        if let value { defaults.set(value, forKey: prefix + "rev." + key) }
        else { defaults.removeObject(forKey: prefix + "rev." + key) }
    }

    func clearAll() {
        if useKeychain { SecItemDelete(secQuery as CFDictionary) } else { memoryCreds = nil }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Custom URLSessionDelegate enforcing leaf certificate validity + constant-time SHA-256 fingerprint pinning
/// and rejecting HTTP redirects.
nonisolated final class PinnedTLSDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let expectedPin: Data

    init(fingerprint: String) throws {
        guard let pin = BoundCode.decodeBase64URL(fingerprint), pin.count == 32 else {
            throw PocketError("配对证书指纹格式无效")
        }
        expectedPin = pin
    }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
            let leaf = chain.first
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = Data(SHA256.hash(data: der))
        guard constantTimeEqual(digest, expectedPin) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Check leaf certificate validity window (notBefore <= now <= notAfter) via SecTrustSetAnchorCertificates
        SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var cfError: CFError?
        // Note: self-signed desktop cert has CN="Desket Pocket" without SAN for arbitrary LAN IPs,
        // so use basic X.509 policy (validates signature & validity dates) after pinning leaf SHA-256.
        SecTrustSetPolicies(trust, SecPolicyCreateBasicX509())
        guard SecTrustEvaluateWithError(trust, &cfError) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    private func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

nonisolated struct PeerError: LocalizedError {
    enum Kind { case forbidden, network, protocolError }
    let kind: Kind
    let message: String
    var errorDescription: String? { message }
}

/// HTTPS JSON client speaking `/desket/v1/<route>` with SHA-256 certificate pinning.
nonisolated struct PocketPeerClient: Sendable {
    let allowLoopback: Bool
    init(allowLoopback: Bool = false) { self.allowLoopback = allowLoopback }

    func post(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        route: String,
        body: JSON = [:],
        fastConnect: Bool = false
    ) async throws -> JSON {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            let net = PocketNet.classify(parsed.host, allowLoopback: allowLoopback)
        else { throw PeerError(kind: .protocolError, message: "无效的电脑地址") }
        guard let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/\(route)")
        else { throw PeerError(kind: .protocolError, message: "无效的同步地址") }

        let timeout: TimeInterval
        switch route {
        case "resources": timeout = 120
        case "changes": timeout = 105
        case "hello": timeout = net == .tailscale ? 4 : 2
        default: timeout = fastConnect ? (net == .tailscale ? 4 : 2.5) : 10
        }

        let payload = try JSONSerialization.data(withJSONObject: body)
        guard payload.count <= 2 * 1024 * 1024 else {
            throw PeerError(kind: .protocolError, message: "请求体超过 2 MiB 上限")
        }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.httpBody = payload

        let delegate = try PinnedTLSDelegate(fingerprint: fingerprint)
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 15)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw PeerError(kind: .network, message: error.localizedDescription)
        }
        guard data.count <= 2 * 1024 * 1024 else {
            throw PeerError(kind: .protocolError, message: "电脑响应超过 2 MiB 上限")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 {
            let msg = (try? data.object().string("error")) ?? ""
            throw PeerError(kind: .forbidden, message: msg.isEmpty ? "配对已失效或未获授权" : msg)
        }
        guard status == 200 else {
            let msg = (try? data.object().string("error")) ?? ""
            throw PeerError(kind: .protocolError, message: msg.isEmpty ? "电脑返回 HTTP \(status)" : msg)
        }
        return try data.object()
    }
}

/// Best-effort UDP 39762 LAN discovery listener. Gracefully no-ops if iOS denies multicast/broadcast binding.
nonisolated final class PocketDiscovery: @unchecked Sendable {
    private let queue = DispatchQueue(label: "desket.pocket.discovery")
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var peers: [String: (peer: DiscoveredPeer, seen: Date)] = [:]
    private var onUpdate: (@Sendable ([DiscoveredPeer]) -> Void)?

    func start(onUpdate: @escaping @Sendable ([DiscoveredPeer]) -> Void) {
        queue.async { [weak self] in
            guard let self, self.fd < 0 else { return }
            self.onUpdate = onUpdate
            let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard sock >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(sock, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK) }

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = PocketNet.discoveryPort.bigEndian
            addr.sin_addr.s_addr = INADDR_ANY.bigEndian
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(sock)
                return
            }
            self.fd = sock
            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: self.queue)
            src.setEventHandler { [weak self] in self?.readPending() }
            src.setCancelHandler { close(sock) }
            self.source = src
            src.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.source?.cancel()
            self.source = nil
            self.fd = -1
            self.peers.removeAll()
            self.onUpdate = nil
        }
    }

    func currentPeers() -> [DiscoveredPeer] {
        queue.sync {
            prune()
            return peers.values.sorted { $0.seen > $1.seen }.map(\.peer)
        }
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-15)
        peers = peers.filter { $0.value.seen >= cutoff }
        if peers.count > 256 {
            let keep = peers.sorted { $0.value.seen > $1.value.seen }.prefix(256)
            peers = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    private func readPending() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 1024)
        var sender = sockaddr_in()
        var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while true {
            let n = withUnsafeMutablePointer(to: &sender) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buf, buf.count, 0, $0, &senderLen)
                }
            }
            if n <= 0 { break }
            guard n < 1024 else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sinAddr = sender.sin_addr
            guard inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(ipBuf.count)) != nil else { continue }
            let ip = String(cString: ipBuf)
            guard PocketNet.classify(ip) == .lan else { continue }
            let data = Data(buf[0..<n])
            guard let obj = try? data.object(),
                obj.string("protocol") == "desket-pocket-v1",
                let fp = obj["fingerprint"] as? String,
                BoundCode.decodeBase64URL(fp)?.count == 32
            else { continue }
            let peer = DiscoveredPeer(address: "\(ip):\(PocketNet.servicePort)", fingerprint: fp)
            peers[peer.id] = (peer, Date())
            prune()
            let snapshot = peers.values.sorted { $0.seen > $1.seen }.map(\.peer)
            onUpdate?(snapshot)
        }
    }
}
