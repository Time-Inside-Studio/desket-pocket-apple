import CryptoKit
import Foundation
import Security

#if canImport(Darwin)
    import Darwin
#endif

nonisolated enum PocketIdentity {
    static let bundleID = Bundle.main.bundleIdentifier ?? "app.desket.pocket"
}

nonisolated enum SyncNetwork: String, Sendable {
    case lan = "局域网"
    case tailscale = "Tailscale"
    case ipv6 = "IPv6"
    case internet = "公网直连"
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
    static let alternatePort = 39763
    static func reconnectRoutes(_ routes: [String]) -> [String] {
        var seen = Set<String>()
        let valid = routes.filter { raw in
            guard let p = parseEndpoint(raw), validPort(p), classify(p.host) != nil else { return false }
            return seen.insert(raw).inserted
        }
        let alternate = valid.compactMap { value -> String? in
            guard let p = parseEndpoint(value), p.port != 443 else { return nil }
            let next = formatEndpoint(host: p.host, port: p.port == servicePort ? alternatePort : servicePort)
            return seen.insert(next).inserted ? next : nil
        }
        return Array((valid + alternate).prefix(32))
    }
    static func validPort(_ endpoint: (host: String, port: Int)) -> Bool {
        isServicePort(endpoint.port) || (endpoint.port == 443 && classify(endpoint.host) == .internet)
    }
    static func isServicePort(_ port: Int) -> Bool { port == servicePort || port == alternatePort }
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
            guard ipv4Bytes(host) != nil || isDomain(host) else { return nil }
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

    static func stripZone(_ host: String) -> String {
        let noZone = String(host.prefix { $0 != "%" })
        if noZone.lowercased().hasPrefix("::ffff:") {
            let tail = String(noZone.dropFirst(7))
            if ipv4Bytes(tail) != nil { return tail }
        }
        return noZone
    }

    static func sameScope(peer: String, listener: String, allowLoopback: Bool = false) -> Bool {
        guard let hostNet = classify(listener, allowLoopback: allowLoopback),
              let peerNet = classify(peer, allowLoopback: allowLoopback) else { return false }
        if hostNet == .internet || hostNet == .lan { return peerNet == .internet || peerNet == .lan }
        if hostNet == .ipv6 { return peerNet == .ipv6 || peerNet == .lan }
        return peerNet == hostNet
    }

    static var mode: String { UserDefaults.standard.string(forKey: "sync.mode") ?? "auto" }
    static var cellular: Bool { UserDefaults.standard.object(forKey: "sync.cellular") as? Bool ?? true }
    static func permits(_ host: String) -> Bool {
        switch mode {
        case "lan": return classify(host) == .lan
        case "direct": return !host.lowercased().hasPrefix("dk-")
        default: return true
        }
    }
    static func relayAddress(_ fingerprint: String) -> String? {
        guard mode == "auto", let host = UserDefaults.standard.string(forKey: "sync.relay"), isDomain(host), host.count <= 54,
              let pin = BoundCode.decodeBase64URL(fingerprint), pin.count == 32 else { return nil }
        return "dk-" + pin.prefix(16).map { String(format: "%02x", $0) }.joined() + "." + host + ":443"
    }

    static func isDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 90, labels.count >= 2, let suffix = labels.last, suffix.count >= 2,
              suffix.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    static func classify(_ host: String, allowLoopback: Bool = false) -> SyncNetwork? {
        let clean = stripZone(host)
        if let v4 = ipv4Bytes(clean) {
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
            if v4[0] == 0 || v4[0] == 127 || v4[0] >= 224 || v4[0] == 169 && v4[1] == 254 { return nil }
            if v4[0] == 192 && v4[1] == 0 && [0, 2].contains(v4[2]) { return nil }
            if v4[0] == 198 && ([18, 19].contains(v4[1]) || v4[1] == 51 && v4[2] == 100) { return nil }
            if v4[0] == 203 && v4[1] == 0 && v4[2] == 113 { return nil }
            return .internet
        }
        if isDomain(clean) { return .internet }
        if let v6 = ipv6Bytes(clean) {
            if v6[0..<10].allSatisfy({ $0 == 0 }) && v6[10] == 0xFF && v6[11] == 0xFF {
                let mapped = "\(v6[12]).\(v6[13]).\(v6[14]).\(v6[15])"
                return classify(mapped, allowLoopback: allowLoopback)
            }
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

    // A cellular or VPN interface can have an RFC 1918 address too. Only publish
    // Wi-Fi, Ethernet or a personal hotspot bridge as the local listener.
    static func listenerAddresses(_ links: [(name: String, ip: String)]) -> [String] {
        var seen = Set<String>()
        func rank(_ name: String, _ ip: String) -> Int {
            let physical = name == "en0" ? 0 : name.hasPrefix("en") ? 1 : 2
            return (ipv4Bytes(ip) == nil ? 4 : 0) + (classify(ip) == .tailscale ? 3 : physical)
        }
        return links.filter { name, ip in
            let lan = classify(ip) == .lan && (name.hasPrefix("en") || name.hasPrefix("bridge"))
            let global = (classify(ip) == .ipv6 || classify(ip) == .internet) &&
                (name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("pdp_ip"))
            return (lan || global || (name.hasPrefix("utun") && classify(ip) == .tailscale)) && seen.insert(ip).inserted
        }.sorted { rank($0.name, $0.ip) < rank($1.name, $1.ip) }.map(\.ip)
    }
    static func listenerAddress(_ links: [(name: String, ip: String)]) -> String? { listenerAddresses(links).first }
    static func listenerAddresses() -> [String] {
        let links = localInterfaces().filter { cellular || !$0.name.hasPrefix("pdp_ip") }
        let hosts = listenerAddresses(links.map { ($0.name, $0.ip) }).filter(permits)
        if hosts.isEmpty, mode == "auto", isDomain(UserDefaults.standard.string(forKey: "sync.relay") ?? "") {
            return ["127.0.0.1"]
        }
        return hosts
    }

    /// Enumerates routable local IPv4/IPv6 addresses (LAN, Tailscale, Global IPv6).
    static func localAddresses() -> [(ip: String, network: SyncNetwork, prefix: Int)] {
        localInterfaces().map { ($0.ip, $0.network, $0.prefix) }
    }

    private static func localInterfaces() -> [(name: String, ip: String, network: SyncNetwork, prefix: Int)] {
        var result: [(String, String, SyncNetwork, Int)] = []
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
            result.append((String(cString: cur.pointee.ifa_name), ip, net, prefix))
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
            guard let p = parseEndpoint(ep), validPort(p) || allowLoopback else { return false }
            return classify(p.host, allowLoopback: allowLoopback) != nil
        }
        let all = fresh + previous.filter { ep in
            guard let p = parseEndpoint(ep), validPort(p) || allowLoopback else { return false }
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
    private let root: String
    private var selectionKey: String { "selection." + root }
    private var devicesKey: String { "trusted." + root }
    private let member: String?
    var selection: String { member ?? defaults.string(forKey: selectionKey) ?? "peer" }
    private func namespace(_ id: String) -> String { id == "peer" ? root : id + "." + root }
    private var prefix: String { namespace(selection) }
    var devices: [String] {
        (defaults.stringArray(forKey: devicesKey) ?? (address.isEmpty ? [] : ["peer"])).filter { !PocketGroup.shared.removed($0) }
    }
    func contains(_ fingerprint: String) -> Bool {
        devices.contains(fingerprint) || (devices.contains("peer") && defaults.string(forKey: root + "fingerprint") == fingerprint)
    }
    func label(_ id: String) -> String {
        let key = namespace(id)
        let endpoint = defaults.string(forKey: key + "address") ?? ""
        let fingerprint = defaults.string(forKey: key + "fingerprint") ?? id
        return endpoint + " (" + String(fingerprint.prefix(6)) + ")"
    }
    // Background exchanges must never change the device targeted by manual actions.
    func forMember(_ id: String) -> PeerStore {
        let store = PeerStore(defaults: defaults, prefix: root, keychainService: keychainService,
                              useKeychain: useKeychain, member: id)
        if !useKeychain { store.memoryCreds = memoryCreds }
        return store
    }
    func select(_ id: String) {
        guard devices.contains(id) else { return }
        defaults.set(id, forKey: selectionKey)
    }
    func add(fingerprint: String, bearer: String, endpoint: String, selectNew: Bool = true, replacing: Bool = false) throws {
        if replacing {
            forgetMember(fingerprint)
        }
        let known = devices
        guard !contains(fingerprint) else { throw PocketError("此设备已在组内，请从列表选择") }
        try writeCredentials(fingerprint: fingerprint, bearer: bearer, account: fingerprint)
        let key = namespace(fingerprint)
        defaults.set(fingerprint, forKey: key + "fingerprint")
        defaults.set(endpoint, forKey: key + "address")
        defaults.set(known + [fingerprint], forKey: devicesKey)
        if selectNew || known.isEmpty { defaults.set(fingerprint, forKey: selectionKey) }
    }

    func forgetMember(_ fingerprint: String) {
        guard !fingerprint.isEmpty else { return }
        if useKeychain { BackgroundResourceTransfer.forget(fingerprint) }
        let rawList = defaults.stringArray(forKey: devicesKey) ?? (defaults.string(forKey: root + "address")?.isEmpty == false ? ["peer"] : [])
        var matched = [String]()
        for id in rawList {
            let fp = defaults.string(forKey: namespace(id) + "fingerprint") ?? id
            if id == fingerprint || fp == fingerprint {
                matched.append(id)
            }
        }
        if matched.isEmpty && defaults.string(forKey: root + "fingerprint") == fingerprint {
            matched.append("peer")
        }
        for id in matched {
            let ns = namespace(id)
            if useKeychain {
                var query = secQuery
                query[kSecAttrAccount as String] = id
                SecItemDelete(query as CFDictionary)
            } else {
                memoryCreds[id] = nil
            }
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(ns) {
                defaults.removeObject(forKey: key)
            }
        }
        let remaining = rawList.filter { !matched.contains($0) && !PocketGroup.shared.removed($0) }
        defaults.set(remaining, forKey: devicesKey)
        if matched.contains(selection) || !remaining.contains(selection) {
            defaults.set(remaining.first ?? "peer", forKey: selectionKey)
        }
    }
    private let keychainService: String
    private let useKeychain: Bool
    private var memoryCreds: [String: (fingerprint: String, bearer: String)] = [:]

    init(
        defaults: UserDefaults = .standard, prefix: String = "pocket.peer.",
        keychainService: String = "desket.pocket.pairing", useKeychain: Bool = true, member: String? = nil
    ) {
        self.member = member
        self.defaults = defaults
        self.root = prefix
        self.keychainService = keychainService
        self.useKeychain = useKeychain
        if member == nil { migrateOptions() }
    }

    private var secQuery: JSON {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: selection,
        ]
    }

    var address: String {
        get { defaults.string(forKey: prefix + "address") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "address") }
    }

    // Outside the legacy peer namespace so removing the last device keeps group preferences.
    private var groupKey: String { "group." + root }
    var scopes: Set<String> {
        get {
            if let saved = defaults.stringArray(forKey: groupKey + "scopes") {
                return SyncScopeKind.savedScopes(Set(saved))
            }
            return SyncScopeKind.defaults
        }
        set { defaults.set(SyncScopeKind.grants(for: newValue).sorted(), forKey: groupKey + "scopes") }
    }

    var automatic: Bool {
        get { defaults.object(forKey: groupKey + "automatic") as? Bool ?? true }
        set { defaults.set(newValue, forKey: groupKey + "automatic") }
    }

    var needsReview: Bool {
        get { defaults.bool(forKey: groupKey + "needsReview") }
        set { defaults.set(newValue, forKey: groupKey + "needsReview") }
    }

    private func migrateOptions() {
        guard defaults.object(forKey: groupKey + "scopes") == nil else { return }
        let legacy = devices.map(namespace)
        let received = !(defaults.dictionary(forKey: "pocket.listener.v1") ?? [:]).isEmpty
        // Never silently extend an older device's authorization when combining preferences.
        let ranges = legacy.map { Set(defaults.stringArray(forKey: $0 + "scopes") ?? ["preferences", "worldbook", "model"]) }
        automatic = legacy.allSatisfy { defaults.bool(forKey: $0 + "automatic") }
        needsReview = received || legacy.count > 1 || legacy.contains { defaults.bool(forKey: $0 + "needsReview") }
        scopes = ranges.reduce(SyncScopeKind.defaults) { $0.intersection(SyncScopeKind.savedScopes($1)) }
    }

    var endpoints: [String] {
        get { defaults.stringArray(forKey: prefix + "endpoints") ?? [] }
        set { defaults.set(newValue, forKey: prefix + "endpoints") }
    }

    var lastNetwork: String {
        get { defaults.string(forKey: prefix + "lastNetwork") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "lastNetwork") }
    }

    var platform: String {
        get { defaults.string(forKey: prefix + "platform") ?? "" }
        set { if ["PC", "Android", "iOS"].contains(newValue) { defaults.set(newValue, forKey: prefix + "platform") } }
    }
    var lastSyncSummary: String {
        get { defaults.string(forKey: prefix + "lastSync") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "lastSync") }
    }

    /// Public SHA-256 fingerprint of the paired desktop leaf certificate (cached for background TLS pinning).
    var serverFingerprint: String {
        get { defaults.string(forKey: prefix + "fingerprint") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "fingerprint") }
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
        if !useKeychain { return memoryCreds[selection] }
        guard !PocketGroup.shared.removed(serverFingerprint) else { return nil }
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
        try writeCredentials(fingerprint: fingerprint, bearer: bearer, account: selection)
        serverFingerprint = fingerprint
    }

    private func writeCredentials(fingerprint: String, bearer: String, account: String) throws {
        var secQuery = self.secQuery
        secQuery[kSecAttrAccount as String] = account
        if !useKeychain {
            memoryCreds[account] = (fingerprint, bearer)
            return
        }
        let data = Data("\(fingerprint).\(bearer)".utf8)
        let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let fields: JSON = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessible,
        ]
        var code = SecItemUpdate(secQuery as CFDictionary, fields as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(secQuery.merging(fields) { _, b in b } as CFDictionary, nil)
        } else if code != errSecSuccess {
            // Migrate existing item if accessibility attribute changed
            SecItemDelete(secQuery as CFDictionary)
            code = SecItemAdd(secQuery.merging(fields) { _, b in b } as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw PocketError("保存配对凭据失败") }
    }

    var isPaired: Bool { !address.isEmpty && credentials() != nil }

    func baseline(for key: String) -> String? { defaults.string(forKey: prefix + "base." + key) }
    func fields(for key: String) -> [String: String]? { defaults.dictionary(forKey: prefix + "fields." + key) as? [String: String] }
    func setBaseline(_ value: String?, for key: String, snapshot: JSON? = nil) {
        setRemoteRevision(nil, for: key)
        defaults.set(snapshot.flatMap(SyncProtocol.fieldHashes), forKey: prefix + "fields." + key)
        if let value { defaults.set(value, forKey: prefix + "base." + key) }
        else { defaults.removeObject(forKey: prefix + "base." + key) }
    }

    func remoteRevision(for key: String) -> String? { defaults.string(forKey: prefix + "rev." + key) }
    func setRemoteRevision(_ value: String?, for key: String) {
        if let value { defaults.set(value, forKey: prefix + "rev." + key) }
        else { defaults.removeObject(forKey: prefix + "rev." + key) }
    }

    func clearAll() {
        if useKeychain { BackgroundResourceTransfer.forget(serverFingerprint) }
        let remaining = devices.filter { $0 != selection }
        if useKeychain { SecItemDelete(secQuery as CFDictionary) } else { memoryCreds[selection] = nil }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.set(remaining, forKey: devicesKey)
        defaults.set(remaining.first ?? "peer", forKey: selectionKey)
    }
}

/// Verifies a leaf certificate whose 256-bit SHA-256 fingerprint has already matched the pin.
/// Prefers SecTrustEvaluateWithError, with a DER validity-window fallback for AndroidKeyStore
/// self-signed certs (which may carry long validity windows or non-standard KeyMint self-signatures).
nonisolated private func verifyPinnedLeafTrust(_ trust: SecTrust, leaf: SecCertificate, der: Data) -> Bool {
    SecTrustSetAnchorCertificates(trust, [leaf] as CFArray)
    SecTrustSetAnchorCertificatesOnly(trust, true)
    SecTrustSetPolicies(trust, SecPolicyCreateBasicX509())
    var cfError: CFError?
    if SecTrustEvaluateWithError(trust, &cfError) { return true }
    return verifyDERValidityWindow(der)
}

nonisolated private func verifyDERValidityWindow(_ der: Data) -> Bool {
    let bytes = Array(der)
    func readTLV(_ idx: Int) -> (tag: UInt8, valueStart: Int, valueEnd: Int, next: Int)? {
        guard idx < bytes.count else { return nil }
        let tag = bytes[idx]
        var pos = idx + 1
        guard pos < bytes.count else { return nil }
        let firstLen = bytes[pos]
        pos += 1
        let length: Int
        if firstLen < 0x80 {
            length = Int(firstLen)
        } else {
            let count = Int(firstLen & 0x7f)
            guard count >= 1, count <= 4, pos + count <= bytes.count else { return nil }
            var acc = 0
            for _ in 0..<count { acc = (acc << 8) | Int(bytes[pos]); pos += 1 }
            length = acc
        }
        guard pos + length <= bytes.count else { return nil }
        return (tag, pos, pos + length, pos + length)
    }
    func parseASN1Time(_ tag: UInt8, _ start: Int, _ end: Int) -> Date? {
        guard let str = String(bytes: bytes[start..<end], encoding: .ascii) else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        if tag == 0x17 { // UTCTime YYMMDDHHMMSSZ
            fmt.dateFormat = "yyMMddHHmmss'Z'"
        } else if tag == 0x18 { // GeneralizedTime YYYYMMDDHHMMSSZ
            fmt.dateFormat = "yyyyMMddHHmmss'Z'"
        } else {
            return nil
        }
        return fmt.date(from: str)
    }
    // Certificate ::= SEQUENCE { tbsCertificate SEQUENCE { [0] version?, serial, sigAlg, issuer, validity SEQUENCE { notBefore, notAfter }, ... } }
    guard let certSeq = readTLV(0), certSeq.tag == 0x30,
          let tbs = readTLV(certSeq.valueStart), tbs.tag == 0x30 else { return false }
    var cursor = tbs.valueStart
    if let first = readTLV(cursor), first.tag == 0xA0 { cursor = first.next } // optional version [0]
    guard let serial = readTLV(cursor),
          let sigAlg = readTLV(serial.next),
          let issuer = readTLV(sigAlg.next),
          let validity = readTLV(issuer.next), validity.tag == 0x30,
          let notBeforeTLV = readTLV(validity.valueStart),
          let notAfterTLV = readTLV(notBeforeTLV.next),
          let notBefore = parseASN1Time(notBeforeTLV.tag, notBeforeTLV.valueStart, notBeforeTLV.valueEnd),
          let notAfter = parseASN1Time(notAfterTLV.tag, notAfterTLV.valueStart, notAfterTLV.valueEnd)
    else { return false }
    let now = Date()
    return now >= notBefore && now <= notAfter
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
        guard verifyPinnedLeafTrust(trust, leaf: leaf, der: der) else {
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
    let revoked: Bool
    init(kind: Kind, message: String, revoked: Bool = false) {
        self.kind = kind
        self.message = message
        self.revoked = revoked
    }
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
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            let net = PocketNet.classify(parsed.host, allowLoopback: allowLoopback)
        else { throw PeerError(kind: .protocolError, message: "无效的电脑地址") }
        guard let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/\(route)")
        else { throw PeerError(kind: .protocolError, message: "无效的同步地址") }

        let timeout: TimeInterval
        switch route {
        case "resources": timeout = 120
        case "changes": timeout = 105
        case "leave": timeout = 1.5
        case "hello": timeout = net == .tailscale ? 4 : 2.5
        case "pair": timeout = fastConnect ? (net == .tailscale ? 6 : 5) : 10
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
        config.allowsCellularAccess = PocketNet.cellular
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
            let message: String
            switch (error as? URLError)?.code {
            case .cannotFindHost, .dnsLookupFailed: message = "设备地址暂时不可达，请更新地址或重新发现设备"
            case .cannotConnectToHost: message = "连接被拒绝，请检查对方的同步开关、端口与防火墙"
            case .serverCertificateUntrusted, .userCancelledAuthentication, .secureConnectionFailed:
                message = "设备身份验证失败，请核对设备后重新配对"
            case .dataNotAllowed: message = "请连接无线局域网或允许使用移动数据"
            default: message = "设备暂未响应，请确认设备在线或使用中继"
            }
            throw PeerError(kind: .network, message: message)
        }
        guard data.count <= 2 * 1024 * 1024 else {
            throw PeerError(kind: .protocolError, message: "电脑响应超过 2 MiB 上限")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 {
            let obj = try? data.object()
            let msg = obj?.string("error") ?? ""
            let revoked = obj?.flag("revoked") == true || msg.contains("移出") || msg.contains("授权")
            throw PeerError(kind: .forbidden, message: msg.isEmpty ? "配对已失效或未获授权" : msg, revoked: revoked)
        }
        guard status == 200 else {
            let obj = try? data.object()
            let msg = obj?.string("error") ?? ""
            let revoked = obj?.flag("revoked") == true || msg.contains("移出")
            if revoked {
                throw PeerError(kind: .forbidden, message: msg.isEmpty ? "设备已移出组" : msg, revoked: true)
            }
            throw PeerError(kind: .protocolError, message: msg.isEmpty ? "电脑返回 HTTP \(status)" : msg)
        }
        let result = try data.object()
        let bodyError = result.string("error")
        if !bodyError.isEmpty {
            let isAuthError = result.flag("revoked") || bodyError.contains("授权") || bodyError.contains("重新配对") || bodyError.contains("移出")
            throw PeerError(kind: isAuthError ? .forbidden : .protocolError, message: bodyError, revoked: result.flag("revoked") || bodyError.contains("移出"))
        }
        return result
    }

    final class LiveSocket: @unchecked Sendable {
        private let session: URLSession
        private let task: URLSessionWebSocketTask
        init(session: URLSession, task: URLSessionWebSocketTask) {
            self.session = session
            self.task = task
        }
        func send(_ payload: JSON) {
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes),
                  let text = String(data: data, encoding: .utf8) else { return }
            task.send(.string(text)) { _ in }
        }
        func close() {
            task.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
    }

    func watchSocket(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        onOpen: @escaping @MainActor @Sendable (LiveSocket) -> Void,
        onEvent: @escaping @MainActor @Sendable (JSON) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) async throws {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            PocketNet.classify(parsed.host, allowLoopback: allowLoopback) != nil,
            let url = URL(string: "wss://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/ws")
        else { throw PeerError(kind: .protocolError, message: "无效的实时连接地址") }

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")

        let delegate = try PinnedTLSDelegate(fingerprint: fingerprint)
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = PocketNet.cellular
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let wsTask = session.webSocketTask(with: request)
        let live = LiveSocket(session: session, task: wsTask)
        wsTask.resume()
        defer { live.close(); onClose() }

        // URLSession queues writes until the upgrade succeeds. Waiting for a control
        // pong before receive() can stall behind the server's initial events.ready.
        try await wsTask.send(.string(#"{"type":"ping"}"#))
        try Task.checkCancellation()
        await onOpen(live)

        let pingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                wsTask.sendPing { error in
                    if error != nil { live.close() }
                }
            }
        }
        defer { pingTask.cancel() }

        while !Task.isCancelled {
            let message = try await wsTask.receive()
            let text: String?
            switch message {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8)
            @unknown default: text = nil
            }
            if let text, let data = text.data(using: .utf8), let obj = try? data.object() {
                let kind = obj.string("type")
                if kind == "ping" {
                    live.send(["type": "pong"])
                } else if kind != "pong" {
                    await onEvent(obj)
                }
            }
        }
    }

    static func sha256File(_ url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try fh.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func downloadFile(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        id: String,
        target: URL,
        offset: Int64,
        expectedEtag: String?,
        totalSize: Int64,
        resumeDataURL: URL?,
        onProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Int64 {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            PocketNet.classify(parsed.host, allowLoopback: allowLoopback) != nil,
            let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/resources/file?id=\(id)")
        else { throw PeerError(kind: .protocolError, message: "无效的资源下载地址") }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.allowsCellularAccess = PocketNet.cellular
        request.httpMethod = "GET"
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            if let expectedEtag, !expectedEtag.isEmpty {
                request.setValue("\"\(expectedEtag)\"", forHTTPHeaderField: "If-Range")
            }
        }
        let manager = BackgroundResourceTransfer.manager(for: fingerprint, background: !allowLoopback)
        return try await manager.download(
            request: request,
            fingerprint: fingerprint,
            target: target,
            baseOffset: offset,
            totalSize: totalSize,
            resumeDataURL: resumeDataURL,
            onProgress: onProgress
        )
    }

    func uploadFile(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        id: String,
        source: URL,
        offset: Int64,
        totalSize: Int64,
        scratchDir: URL,
        onProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> Int64 {
        guard offset >= 0, offset <= totalSize else {
            throw PeerError(kind: .protocolError, message: "上传偏移无效")
        }
        if offset == totalSize { return totalSize }
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            PocketNet.classify(parsed.host, allowLoopback: allowLoopback) != nil,
            let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/resources/file?id=\(id)")
        else { throw PeerError(kind: .protocolError, message: "无效的资源上传地址") }

        let fileToSend: URL
        var tempTail: URL?
        if offset == 0 {
            fileToSend = source
        } else {
            let tailURL = scratchDir.appendingPathComponent("tail-\(id)-\(offset).bin")
            try? FileManager.default.removeItem(at: tailURL)
            FileManager.default.createFile(atPath: tailURL.path, contents: nil)
            let reader = try FileHandle(forReadingFrom: source)
            let writer = try FileHandle(forWritingTo: tailURL)
            defer {
                try? reader.close()
                try? writer.close()
            }
            try reader.seek(toOffset: UInt64(offset))
            while true {
                guard let chunk = try reader.read(upToCount: 256 * 1024), !chunk.isEmpty else { break }
                try writer.write(contentsOf: chunk)
            }
            fileToSend = tailURL
            tempTail = tailURL
        }
        defer {
            if let tempTail { try? FileManager.default.removeItem(at: tempTail) }
        }

        let remaining = totalSize - offset
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.allowsCellularAccess = PocketNet.cellular
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue(String(offset), forHTTPHeaderField: "X-Upload-Offset")
        request.setValue(String(remaining), forHTTPHeaderField: "Content-Length")

        let manager = BackgroundResourceTransfer.manager(for: fingerprint, background: !allowLoopback)
        return try await manager.upload(
            request: request,
            fileURL: fileToSend,
            fingerprint: fingerprint,
            baseOffset: offset,
            totalSize: totalSize,
            onProgress: onProgress
        )
    }

    func downloadObject(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        packageHash: String,
        sha256: String,
        expectedBytes: Int64,
        target: URL
    ) async throws {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            PocketNet.classify(parsed.host, allowLoopback: allowLoopback) != nil,
            let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/resources/object?hash=\(packageHash)&sha=\(sha256)")
        else { throw PeerError(kind: .protocolError, message: "无效的对象下载地址") }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.allowsCellularAccess = PocketNet.cellular
        request.httpMethod = "GET"
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")

        let delegate = try PinnedTLSDelegate(fingerprint: fingerprint)
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = PocketNet.cellular
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (tempURL, response) = try await session.download(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let detail: String? = (try? Data(contentsOf: tempURL)).flatMap {
                (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["error"] as? String
            }.flatMap { $0.isEmpty ? nil : $0 }
            try? FileManager.default.removeItem(at: tempURL)
            throw PeerError(kind: .protocolError, message: detail.map { "对象下载失败 HTTP \(status)：\($0)" } ?? "对象下载失败 HTTP \(status)")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let actualSize = (attrs[.size] as? Int64) ?? Int64((attrs[.size] as? Int) ?? 0)
        let actualSha = try Self.sha256File(tempURL)
        guard actualSize == expectedBytes && actualSha == sha256 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw PocketError("对象校验失败")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
        try fm.moveItem(at: tempURL, to: target)
    }

    func uploadObject(
        endpoint: String,
        fingerprint: String,
        bearer: String,
        transferID: String,
        sha256: String,
        source: URL,
        expectedBytes: Int64
    ) async throws {
        guard let parsed = PocketNet.parseEndpoint(endpoint),
            allowLoopback || PocketNet.validPort(parsed) && PocketNet.permits(parsed.host),
            PocketNet.classify(parsed.host, allowLoopback: allowLoopback) != nil,
            let url = URL(string: "https://\(PocketNet.formatEndpoint(host: parsed.host, port: parsed.port))/desket/v1/resources/object?id=\(transferID)&sha=\(sha256)")
        else { throw PeerError(kind: .protocolError, message: "无效的对象上传地址") }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.allowsCellularAccess = PocketNet.cellular
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue(String(expectedBytes), forHTTPHeaderField: "Content-Length")

        let delegate = try PinnedTLSDelegate(fingerprint: fingerprint)
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = PocketNet.cellular
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (data, response) = try await session.upload(for: request, fromFile: source)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg = (try? data.object().string("error")) ?? ""
            throw PeerError(kind: .protocolError, message: msg.isEmpty ? "对象上传失败 HTTP \(status)" : msg)
        }
    }
}

nonisolated struct UploadOffsetMismatchError: Error, Sendable {
    let serverWritten: Int64
}

/// Manages binary resource downloads & uploads using `URLSessionConfiguration.background` on iOS
/// so large `.petpkg` transfers continue reliably in the background past the 30-second app suspension
/// limit on all iOS versions (including iOS 17/18/26+), while enforcing pinned SHA-256 TLS validation
/// and byte-accurate resumable transfers.
nonisolated final class BackgroundResourceTransfer: NSObject, URLSessionDelegate, URLSessionTaskDelegate,
    URLSessionDownloadDelegate, URLSessionDataDelegate, @unchecked Sendable
{
    static let sessionIdentifier = PocketIdentity.bundleID + ".resource-sync"

    private static let managersLock = NSLock()
    nonisolated(unsafe) private static var managers: [String: BackgroundResourceTransfer] = [:]
    static func manager(for fingerprint: String, background: Bool) -> BackgroundResourceTransfer {
        let key = (background ? "background." : "ephemeral.") + fingerprint
        return managersLock.withLock {
            if let existing = managers[key] { return existing }
            let manager = BackgroundResourceTransfer(useBackgroundSession: background, fingerprint: fingerprint)
            managers[key] = manager
            return manager
        }
    }
    static func forget(_ fingerprint: String) {
        let removed = managersLock.withLock {
            ["background.", "ephemeral."].compactMap { managers.removeValue(forKey: $0 + fingerprint) }
        }
        for manager in removed {
            let session = manager.lock.withLock { manager._session }
            session?.invalidateAndCancel()
        }
    }
    @MainActor static func resume(identifier: String, handler: @escaping @MainActor () -> Void) {
        let prefix = sessionIdentifier + "."
        guard identifier.hasPrefix(prefix) else { handler(); return }
        let fingerprint = String(identifier.dropFirst(prefix.count))
        guard PeerStore().contains(fingerprint), BoundCode.decodeBase64URL(fingerprint)?.count == 32 else { handler(); return }
        manager(for: fingerprint, background: true).registerBackgroundCompletion(identifier: identifier, handler: handler)
    }

    private struct DownloadJob {
        let fingerprint: String
        let target: URL
        let baseOffset: Int64
        let totalSize: Int64
        let resumeDataURL: URL?
        let onProgress: (@Sendable (Int64) -> Void)?
        let continuation: CheckedContinuation<Int64, Error>
        var finalBytes: Int64?
        var moveError: Error?
    }

    private struct UploadJob {
        let fingerprint: String
        let baseOffset: Int64
        let totalSize: Int64
        let onProgress: (@Sendable (Int64) -> Void)?
        let continuation: CheckedContinuation<Int64, Error>
        var responseData = Data()
    }

    private let lock = NSLock()
    private let useBackground: Bool
    private var _session: URLSession?

    private func getSession() -> URLSession {
        lock.withLock {
            if let existing = _session { return existing }
            let config: URLSessionConfiguration
            #if os(iOS)
                if useBackground, Bundle.main.bundleIdentifier != nil {
                    config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier + "." + activeFingerprint)
                    config.isDiscretionary = false
                    config.sessionSendsLaunchEvents = true
                } else {
                    config = URLSessionConfiguration.ephemeral
                }
            #else
                config = URLSessionConfiguration.ephemeral
            #endif
            config.waitsForConnectivity = false
            config.allowsCellularAccess = PocketNet.cellular
            config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            config.urlCache = nil
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 3600
            let queue = OperationQueue()
            queue.name = "desket.pocket.bgtransfer"
            queue.maxConcurrentOperationCount = 1
            let created = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            _session = created
            return created
        }
    }

    private var downloadJobs: [Int: DownloadJob] = [:]
    private var uploadJobs: [Int: UploadJob] = [:]
    private let activeFingerprint: String
    private var backgroundCompletionHandler: (@MainActor () -> Void)?

    private init(useBackgroundSession: Bool, fingerprint: String) {
        activeFingerprint = fingerprint
        self.useBackground = useBackgroundSession
        super.init()
    }

    @MainActor
    func registerBackgroundCompletion(identifier: String, handler: @escaping @MainActor () -> Void) {
        guard identifier == Self.sessionIdentifier + "." + activeFingerprint else {
            handler()
            return
        }
        lock.withLock {
            backgroundCompletionHandler = handler
        }
        // Touch session so URLSession reconnects to any pending background tasks
        _ = getSession()
    }

    func download(
        request: URLRequest,
        fingerprint: String,
        target: URL,
        baseOffset: Int64,
        totalSize: Int64,
        resumeDataURL: URL?,
        onProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> Int64 {
        let taskBox = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task: URLSessionDownloadTask
                var effectiveOffset = baseOffset
                if let resumeDataURL,
                    baseOffset == 0,
                    let savedResume = try? Data(contentsOf: resumeDataURL),
                    !savedResume.isEmpty
                {
                    try? FileManager.default.removeItem(at: resumeDataURL)
                    task = getSession().downloadTask(withResumeData: savedResume)
                    effectiveOffset = 0
                } else {
                    task = getSession().downloadTask(with: request)
                }
                task.taskDescription = "dl|\(target.path)|\(effectiveOffset)|\(totalSize)"
                taskBox.set(task)
                lock.withLock {
                    downloadJobs[task.taskIdentifier] = DownloadJob(
                        fingerprint: fingerprint,
                        target: target,
                        baseOffset: effectiveOffset,
                        totalSize: totalSize,
                        resumeDataURL: resumeDataURL,
                        onProgress: onProgress,
                        continuation: continuation
                    )
                }
                task.resume()
            }
        } onCancel: {
            if let task = taskBox.get() as? URLSessionDownloadTask {
                task.cancel { data in
                    if let data, let resumeDataURL {
                        try? data.write(to: resumeDataURL, options: .atomic)
                    }
                }
            } else {
                taskBox.get()?.cancel()
            }
        }
    }

    func upload(
        request: URLRequest,
        fileURL: URL,
        fingerprint: String,
        baseOffset: Int64,
        totalSize: Int64,
        onProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> Int64 {
        let taskBox = TaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = getSession().uploadTask(with: request, fromFile: fileURL)
                taskBox.set(task)
                lock.withLock {
                    uploadJobs[task.taskIdentifier] = UploadJob(
                        fingerprint: fingerprint,
                        baseOffset: baseOffset,
                        totalSize: totalSize,
                        onProgress: onProgress,
                        continuation: continuation
                    )
                }
                task.resume()
            }
        } onCancel: {
            taskBox.get()?.cancel()
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        func set(_ t: URLSessionTask) { lock.withLock { task = t } }
        func get() -> URLSessionTask? { lock.withLock { task } }
    }

    // MARK: - TLS Pinning & Redirect Blocking

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let fp = activeFingerprint
        guard !fp.isEmpty,
            let expectedPin = BoundCode.decodeBase64URL(fp), expectedPin.count == 32,
            challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
            let leaf = chain.first
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = Data(SHA256.hash(data: der))
        guard digest.count == expectedPin.count else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        var diff: UInt8 = 0
        for i in 0..<digest.count { diff |= digest[i] ^ expectedPin[i] }
        guard diff == 0 else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        guard verifyPinnedLeafTrust(trust, leaf: leaf, der: der) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    // MARK: - Progress Callbacks

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let (baseOffset, totalSize, callback) = lock.withLock { () -> (Int64, Int64, (@Sendable (Int64) -> Void)?) in
            guard let job = downloadJobs[downloadTask.taskIdentifier] else { return (0, 0, nil) }
            return (job.baseOffset, job.totalSize, job.onProgress)
        }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let effectiveBase = (status == 206) ? baseOffset : 0
        callback?(min(totalSize, effectiveBase + totalBytesWritten))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let (baseOffset, totalSize, callback) = lock.withLock { () -> (Int64, Int64, (@Sendable (Int64) -> Void)?) in
            guard let job = uploadJobs[task.taskIdentifier] else { return (0, 0, nil) }
            return (job.baseOffset, job.totalSize, job.onProgress)
        }
        callback?(min(totalSize, baseOffset + totalBytesSent))
    }

    // MARK: - Download File Persistence

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let fm = FileManager.default
        let job = lock.withLock { downloadJobs[downloadTask.taskIdentifier] }

        // Cold-relaunch path: app was terminated while background download ran; persist finished bytes to cache
        // so the next sync verifies SHA-256 and installs immediately without re-downloading.
        if job == nil {
            guard status == 200 || status == 206,
                let desc = downloadTask.taskDescription,
                desc.hasPrefix("dl|")
            else { return }
            let parts = desc.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 4, let baseOffset = Int64(parts[2]) else { return }
            let target = URL(fileURLWithPath: String(parts[1]))
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if status == 206 && baseOffset > 0 {
                if !fm.fileExists(atPath: target.path) { fm.createFile(atPath: target.path, contents: nil) }
                if let writer = try? FileHandle(forUpdating: target),
                    let reader = try? FileHandle(forReadingFrom: location)
                {
                    defer { try? writer.close(); try? reader.close() }
                    try? writer.truncate(atOffset: UInt64(baseOffset))
                    _ = try? writer.seekToEnd()
                    while let chunk = try? reader.read(upToCount: 256 * 1024), !chunk.isEmpty {
                        try? writer.write(contentsOf: chunk)
                    }
                }
            } else {
                try? fm.removeItem(at: target)
                try? fm.moveItem(at: location, to: target)
            }
            return
        }
        guard let job else { return }

        if status == 416 {
            let existing = (try? job.target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            lock.withLock {
                if existing == job.totalSize {
                    downloadJobs[downloadTask.taskIdentifier]?.finalBytes = existing
                } else {
                    downloadJobs[downloadTask.taskIdentifier]?.moveError = PeerError(
                        kind: .protocolError, message: "断点续传范围失效，请重试")
                }
            }
            return
        }
        if status == 403 {
            lock.withLock {
                downloadJobs[downloadTask.taskIdentifier]?.moveError = PeerError(
                    kind: .forbidden, message: "配对已失效或未获授权")
            }
            return
        }
        guard status == 200 || status == 206 else {
            let errMsg = (try? Data(contentsOf: location).object().string("error")) ?? ""
            lock.withLock {
                downloadJobs[downloadTask.taskIdentifier]?.moveError = PeerError(
                    kind: .protocolError, message: errMsg.isEmpty ? "下载资源包失败 (HTTP \(status))" : errMsg)
            }
            return
        }

        do {
            try fm.createDirectory(at: job.target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if status == 206 && job.baseOffset > 0 {
                if !fm.fileExists(atPath: job.target.path) {
                    fm.createFile(atPath: job.target.path, contents: nil)
                }
                let writer = try FileHandle(forUpdating: job.target)
                let reader = try FileHandle(forReadingFrom: location)
                defer {
                    try? writer.close()
                    try? reader.close()
                }
                try writer.truncate(atOffset: UInt64(job.baseOffset))
                try writer.seekToEnd()
                while true {
                    guard let chunk = try reader.read(upToCount: 256 * 1024), !chunk.isEmpty else { break }
                    try writer.write(contentsOf: chunk)
                }
            } else {
                if fm.fileExists(atPath: job.target.path) {
                    try fm.removeItem(at: job.target)
                }
                try fm.moveItem(at: location, to: job.target)
            }
            let finalSize = (try job.target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            lock.withLock {
                downloadJobs[downloadTask.taskIdentifier]?.finalBytes = finalSize
            }
        } catch {
            lock.withLock {
                downloadJobs[downloadTask.taskIdentifier]?.moveError = error
            }
        }
    }

    // MARK: - Upload Response Collection

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            guard uploadJobs[dataTask.taskIdentifier] != nil else { return }
            if uploadJobs[dataTask.taskIdentifier]!.responseData.count + data.count <= 256 * 1024 {
                uploadJobs[dataTask.taskIdentifier]!.responseData.append(data)
            }
        }
    }

    // MARK: - Task Completion & Background Session Drain

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let job = lock.withLock({ downloadJobs.removeValue(forKey: task.taskIdentifier) }) {
            if let error {
                let nsErr = error as NSError
                if let resumeData = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
                    !resumeData.isEmpty,
                    let resumeURL = job.resumeDataURL
                {
                    try? resumeData.write(to: resumeURL, options: .atomic)
                }
                job.continuation.resume(throwing: PeerError(kind: .network, message: error.localizedDescription))
            } else if let moveError = job.moveError {
                job.continuation.resume(throwing: moveError)
            } else if let finalBytes = job.finalBytes {
                job.continuation.resume(returning: finalBytes)
            } else {
                job.continuation.resume(throwing: PeerError(kind: .protocolError, message: "下载结果缺失"))
            }
            return
        }

        if let job = lock.withLock({ uploadJobs.removeValue(forKey: task.taskIdentifier) }) {
            if let error {
                job.continuation.resume(throwing: PeerError(kind: .network, message: error.localizedDescription))
                return
            }
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = try? job.responseData.object()
            if status == 403 {
                let msg = parsed?.string("error") ?? ""
                job.continuation.resume(
                    throwing: PeerError(kind: .forbidden, message: msg.isEmpty ? "配对已失效或未获授权" : msg))
                return
            }
            if status == 409, let parsed, parsed["written"] != nil {
                let written = Int64(parsed.number("written"))
                job.continuation.resume(throwing: UploadOffsetMismatchError(serverWritten: written))
                return
            }
            guard status == 200, let parsed, parsed["error"] == nil else {
                let msg = parsed?.string("error") ?? ""
                job.continuation.resume(
                    throwing: PeerError(kind: .protocolError, message: msg.isEmpty ? "上传资源包失败 (HTTP \(status))" : msg))
                return
            }
            let written = Int64(parsed.number("written"))
            job.continuation.resume(returning: written)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = lock.withLock { () -> (@MainActor () -> Void)? in
            let h = backgroundCompletionHandler
            backgroundCompletionHandler = nil
            return h
        }
        if let handler {
            Task { @MainActor in handler() }
        }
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
