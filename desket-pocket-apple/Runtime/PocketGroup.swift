import Foundation
import Network
import Security
import CryptoKit

// Security.framework keeps the private P-256 key in the application keychain.
// The TLS certificate also identifies this device during group introductions.
nonisolated enum ListenerIdentity {
    private static let label = "desket.pocket.listener.v1"
    private static func element(_ tag: UInt8, _ value: Data) -> Data {
        let size = value.count
        let length: [UInt8]
        if size < 128 { length = [UInt8(size)] }
        else if size < 256 { length = [0x81, UInt8(size)] }
        else { length = [0x82, UInt8(size >> 8), UInt8(size & 255)] }
        return Data([tag] + length) + value
    }

    private static func issue() throws {
        let privateAttrs: JSON = [kSecAttrIsPermanent as String: true,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                  kSecAttrApplicationTag as String: Data(label.utf8)]
        let attrs: JSON = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                           kSecAttrKeySizeInBits as String: 256, kSecPrivateKeyAttrs as String: privateAttrs]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(key),
              let raw = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw PocketError("创建设备密钥失败")
        }
        let algorithm = element(0x30, Data([6, 8, 42, 134, 72, 206, 61, 4, 3, 2])) // ecdsa-with-SHA256
        let commonName = Data([6, 3, 85, 4, 3]) + element(12, Data("Desket Pocket".utf8))
        let name = element(0x30, element(0x31, element(0x30, commonName)))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyMMddHHmmss'Z'"
        func time(_ seconds: TimeInterval) -> Data {
            element(23, Data(format.string(from: Date(timeIntervalSinceNow: seconds)).utf8))
        }
        let validity = element(0x30, time(-86400) + time(5 * 365 * 86400))
        let ec = element(0x30, Data([6, 7, 42, 134, 72, 206, 61, 2, 1, 6, 8, 42, 134, 72, 206, 61, 3, 1, 7]))
        let publicInfo = element(0x30, ec + element(3, Data([0]) + raw))
        let serial = element(2, Data([1]) + Data(SHA256.hash(data: raw).prefix(15)))
        let body = element(0x30, serial + algorithm + name + validity + name + publicInfo)
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, body as CFData, &error) as Data? else {
            throw PocketError("设备证书签名失败")
        }
        let der = element(0x30, body + algorithm + element(3, Data([0]) + signature))
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { throw PocketError("设备证书无效") }
        let record: JSON = [kSecClass as String: kSecClassCertificate, kSecValueRef as String: certificate,
                            kSecAttrLabel as String: label]
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw PocketError("保存设备证书失败") }
    }

    static func load() throws -> (sec_identity_t, String, SecIdentity, Data) {
        let query: JSON = [kSecClass as String: kSecClassIdentity, kSecAttrLabel as String: label,
                           kSecReturnRef as String: true]
        var found: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound {
            try issue()
            status = SecItemCopyMatching(query as CFDictionary, &found)
        }
        guard status == errSecSuccess, let found, CFGetTypeID(found) == SecIdentityGetTypeID() else {
            throw PocketError("读取设备身份失败")
        }
        let identity = found as! SecIdentity
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert,
              let tls = sec_identity_create(identity) else { throw PocketError("读取设备证书失败") }
        let digest = SHA256.hash(data: SecCertificateCopyData(cert) as Data)
        return (tls, urlToken(Data(digest)), identity, SecCertificateCopyData(cert) as Data)
    }
}

nonisolated func urlToken(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

nonisolated final class PocketGroup: @unchecked Sendable {
    static let shared = PocketGroup()
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var wakeAt: [String: Date] = [:]
    func wakeNow(_ member: String) { lock.withLock { wakeAt[member] = nil } }
    func platform(_ owner: String) -> String { defaults.string(forKey: "mesh.platform." + owner) ?? "" }
    func rememberPlatform(_ owner: String, _ platform: String) {
        if ["PC", "Android", "iOS"].contains(platform) { defaults.set(platform, forKey: "mesh.platform." + owner) }
    }
    private var unlinkedSince: [String: Date] = [:]
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var id: String { defaults.string(forKey: "mesh.id") ?? "" }
    var pin: String {
        get { defaults.string(forKey: "mesh.pin") ?? "" }
        set { defaults.set(newValue, forKey: "mesh.pin") }
    }
    var endpoints: [String] {
        get { defaults.stringArray(forKey: "mesh.endpoints") ?? [] }
        set { defaults.set(Array(newValue.prefix(4)), forKey: "mesh.endpoints") }
    }
    private var peers: [String: [String]] { defaults.dictionary(forKey: "mesh.peers") as? [String: [String]] ?? [:] }
    private var blocked: Set<String> { Set(defaults.stringArray(forKey: "mesh.removed") ?? []) }
    private var epochs: [String: Int] {
        guard let raw = defaults.dictionary(forKey: "mesh.epochs") else { return [:] }
        var out: [String: Int] = [:]
        for (k, v) in raw where valid(k) {
            if let num = v as? Int, num >= 0, num <= 1_000_000 { out[k] = num }
            else if let num = v as? NSNumber, num.intValue >= 0, num.intValue <= 1_000_000 { out[k] = num.intValue }
        }
        return out
    }
    func link(_ owner: String) -> String { defaults.string(forKey: "mesh.owner." + owner) ?? "" }
    func link(_ owner: String, _ member: String) { defaults.set(member, forKey: "mesh.owner." + owner) }
    func unlink(_ owner: String) {
        defaults.removeObject(forKey: "mesh.owner." + owner)
        defaults.removeObject(forKey: "mesh.platform." + owner)
    }
    func nearby(_ member: String) -> [String] { defaults.stringArray(forKey: "mesh.near." + member) ?? [] }
    func routes(_ member: String) -> [String] { removed(member) ? [] : (peers[member] ?? []) }
    func match(_ name: String) -> String? {
        guard name.count == 36, name.hasPrefix("dk-") else { return nil }
        let salt = String(name.dropFirst(3).prefix(16))
        return peers.keys.first { Self.alias($0, salt) == name }
    }
    func discovered(_ member: String, routes: [String]) -> Bool {
        guard known(member), !routes.isEmpty, routes != nearby(member) else { return false }
        defaults.set(Array(routes.prefix(4)), forKey: "mesh.near." + member)
        return true
    }
    func removed(_ member: String) -> Bool { blocked.contains(member) }
    func known(_ member: String) -> Bool { !removed(member) && peers[member] != nil }
    func resetIfEmpty() {
        lock.lock(); defer { lock.unlock() }
        let listenerEmpty = (defaults.dictionary(forKey: "pocket.listener.v1") ?? [:]).isEmpty
        let outboundList = defaults.stringArray(forKey: "trusted.pocket.peer.") ?? []
        let activeOutbound = outboundList.filter { !blocked.contains($0) }
        guard listenerEmpty, activeOutbound.isEmpty else { return }
        if !outboundList.isEmpty { defaults.removeObject(forKey: "trusted.pocket.peer.") }
        defaults.removeObject(forKey: "mesh.id")
        defaults.removeObject(forKey: "mesh.peers")
        defaults.removeObject(forKey: "mesh.removed")
        defaults.removeObject(forKey: "mesh.epochs")
    }
    func removeLocally(_ member: String) {
        guard !member.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var current = peers
        current[member] = nil
        defaults.set(current, forKey: "mesh.peers")
        defaults.removeObject(forKey: "mesh.near." + member)
    }
    func forget(_ member: String) {
        guard !member.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        var current = peers
        current[member] = nil
        defaults.set(current, forKey: "mesh.peers")
        defaults.removeObject(forKey: "mesh.near." + member)
        var nextEpochs = epochs
        for item in blocked where valid(item) && nextEpochs[item] == nil { nextEpochs[item] = 1 }
        if valid(member) {
            let prev = nextEpochs[member] ?? 0
            nextEpochs[member] = prev % 2 == 1 ? prev : prev + 1
        }
        let nextRemoved = Set(nextEpochs.filter { $0.value % 2 == 1 }.keys).union(valid(member) ? [member] : [])
        defaults.set(nextEpochs, forKey: "mesh.epochs")
        defaults.set(Array(nextRemoved), forKey: "mesh.removed")
    }
    static func alias(_ pin: String, _ salt: String) -> String {
        "dk-" + salt + "-" + Data((salt + pin).utf8).digest.prefix(16)
    }
    private func valid(_ value: String) -> Bool { value.count == 43 && BoundCode.decodeBase64URL(value)?.count == 32 }
    func packet() -> JSON {
        guard !pin.isEmpty else { return [:] }
        let activePeers = peers.filter { !blocked.contains($0.key) }
        if activePeers.isEmpty {
            return ["id": "", "self": pin, "endpoints": endpoints, "removed": [] as [String], "peers": [] as [JSON]]
        }
        var out: JSON = ["id": id, "self": pin, "endpoints": endpoints, "removed": Array(blocked),
                "peers": activePeers.map { ["pin": $0.key, "endpoints": Array($0.value.prefix(4))] as JSON }]
        let currentEpochs = epochs
        if !currentEpochs.isEmpty { out["epochs"] = currentEpochs }
        return out
    }
    @discardableResult func receive(_ data: JSON, expected: String = "", owner: String = "", joining: Bool = false, established: Bool = false) throws -> Bool {
        guard !data.isEmpty, !pin.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        let source = data.string("self"), group = data.string("id")
        let known = expected.isEmpty ? link(owner) : expected
        let otherPeers = peers.keys.filter { $0 != source }
        let canAdoptGroup = joining && otherPeers.isEmpty && valid(group)
        guard valid(source), source != pin, known.isEmpty || source == known,
              group.isEmpty || (valid(group) && (established || id.isEmpty || group == id || canAdoptGroup)) else {
            throw PocketError("设备组身份不匹配")
        }
        var nextEpochs = epochs
        for item in blocked where valid(item) && nextEpochs[item] == nil { nextEpochs[item] = 1 }
        var inputEpochs: [String: Int] = [:]
        if let rawEpochs = data["epochs"] as? [String: Any] {
            for (k, v) in rawEpochs where valid(k) {
                if inputEpochs.count >= 128 { break }
                if let n = v as? Int, n >= 0, n <= 1_000_000 { inputEpochs[k] = n }
                else if let n = v as? NSNumber, n.intValue >= 0, n.intValue <= 1_000_000 { inputEpochs[k] = n.intValue }
            }
        }
        if joining {
            // Explicit QR pairing pardons a previously removed device by bumping its epoch to an even number.
            let sourceVer = max(nextEpochs[source] ?? 0, inputEpochs[source] ?? 0)
            if sourceVer > 0 {
                nextEpochs[source] = sourceVer % 2 == 1 ? sourceVer + 1 : sourceVer
            }
            let selfVer = max(nextEpochs[pin] ?? 0, inputEpochs[pin] ?? 0)
            if selfVer > 0 {
                nextEpochs[pin] = selfVer % 2 == 1 ? selfVer + 1 : selfVer
            }
        } else {
            for (k, v) in inputEpochs {
                if (nextEpochs[k] ?? 0) < v && (nextEpochs.count < 128 || nextEpochs[k] != nil) {
                    nextEpochs[k] = v
                }
            }
            for item in (data["removed"] as? [String] ?? []).prefix(128).filter(valid) {
                if nextEpochs[item] == nil && nextEpochs.count < 128 { nextEpochs[item] = 1 }
            }
        }
        let removed = Set(nextEpochs.filter { $0.value % 2 == 1 }.keys)
        guard removed.count <= 128 else { throw PocketError("组内移除记录过多") }
        if !joining {
            guard !removed.contains(source), !removed.contains(pin) else {
                throw PeerError(kind: .forbidden, message: "设备已移出组", revoked: true)
            }
        }
        var rows = peers.filter { !removed.contains($0.key) }
        func add(_ key: String, _ addresses: Any?) {
            guard valid(key), key != pin, !removed.contains(key), rows[key] != nil || rows.count < 32 else { return }
            var seen = Set<String>()
            let routes = (addresses as? [String] ?? []).prefix(4).filter {
                guard seen.insert($0).inserted else { return false }
                guard let p = PocketNet.parseEndpoint($0) else { return false }
                return PocketNet.validPort(p) && PocketNet.classify(p.host) != nil
            }
            if let existing = rows[key] {
                if !routes.isEmpty {
                    if key == source || existing.isEmpty {
                        rows[key] = Array((routes + existing.filter { !routes.contains($0) }).prefix(8))
                    } else {
                        let unseen = routes.filter { !existing.contains($0) }
                        if !unseen.isEmpty {
                            let combined = Array(existing.prefix(4)) + unseen + Array(existing.dropFirst(4))
                            rows[key] = Array(combined.prefix(8))
                        }
                    }
                }
            } else {
                rows[key] = Array(routes.prefix(4))
            }
        }
        add(source, data["endpoints"])
        if !joining { for row in data.rows("peers").prefix(32) { add(row.string("pin"), row["endpoints"]) } }
        if !owner.isEmpty { link(owner, source) }
        let groupID: String
        if canAdoptGroup {
            groupID = group
        } else {
            groupID = [id, group].filter { !$0.isEmpty }.min() ?? pin
        }
        if rows == peers && removed == blocked && nextEpochs == epochs && groupID == id { return false }
        defaults.set(groupID, forKey: "mesh.id")
        defaults.set(rows, forKey: "mesh.peers")
        defaults.set(Array(removed), forKey: "mesh.removed")
        if nextEpochs.isEmpty { defaults.removeObject(forKey: "mesh.epochs") }
        else { defaults.set(nextEpochs, forKey: "mesh.epochs") }
        return true
    }
    private func proof(_ caller: String, _ target: String, _ nonce: String) -> Data {
        Data(["desket-group-v1", id, caller, target, nonce].joined(separator: "|").utf8)
    }
    func verify(_ caller: String, nonce: String, body: JSON) -> Bool {
        guard known(caller), body.string("cert").count <= 8192, body.string("signature").count <= 128,
              let bytes = Data(base64Encoded: body.string("cert")), urlToken(Data(SHA256.hash(data: bytes))) == caller,
              let cert = SecCertificateCreateWithData(nil, bytes as CFData), let key = SecCertificateCopyKey(cert),
              let signature = Data(base64Encoded: body.string("signature")) else { return false }
        return SecKeyVerifySignature(key, .ecdsaSignatureMessageX962SHA256, proof(caller, pin, nonce) as CFData, signature as CFData, nil)
    }
    func needsConnection(_ store: PeerStore, live: Set<String>) -> Bool {
        guard !id.isEmpty, !pin.isEmpty else { return false }
        let incoming = Set((defaults.dictionary(forKey: "pocket.listener.v1") ?? [:]).keys.map { link($0) })
        return peers.keys.contains { target in
            !live.contains(target) && !store.contains(target) && known(target) &&
                (!incoming.contains(target) || lock.withLock { (wakeAt[target] ?? .distantPast) <= Date() })
        }
    }

    func connect(_ coordinator: SyncCoordinator, live: Set<String> = [], onError: (@Sendable (Error) -> Void)? = nil) async -> Bool {
        guard !id.isEmpty, !pin.isEmpty else { return false }
        let incoming = Set((defaults.dictionary(forKey: "pocket.listener.v1") ?? [:]).keys.map { link($0) })
        var added = false
        let now = Date()
        for (target, routes) in peers where known(target) {
            let wake = incoming.contains(target)
            if live.contains(target) || coordinator.store.contains(target) {
                lock.withLock { unlinkedSince[target] = nil }
                continue
            }
            if wake {
                let due = lock.withLock {
                    guard (wakeAt[target] ?? .distantPast) <= now else { return false }
                    wakeAt[target] = now.addingTimeInterval(60)
                    return true
                }
                if !due { continue }
            } else if target <= pin {
                let first = lock.withLock { () -> Date in
                    if let existing = unlinkedSince[target] { return existing }
                    unlinkedSince[target] = now
                    return now
                }
                // Let the lower-pin peer initiate first; fall back to bidirectional connect after 5s.
                if now.timeIntervalSince(first) < 5 { continue }
            }
            func tryEndpoints(_ list: [String]) async -> (connected: Bool, lastError: Error?) {
                var lastErr: Error?
                for endpoint in PocketNet.orderPairingEndpoints(list) {
                    guard !Task.isCancelled else { return (false, lastErr) }
                    do {
                        let response = try await coordinator.client.post(endpoint: endpoint, fingerprint: target, bearer: pin, route: "challenge", fastConnect: true)
                        if wake && !response.flag("wake") { return (true, nil) }
                        let nonce = response.string("nonce")
                        guard !Task.isCancelled, coordinator.store.automatic, !coordinator.store.needsReview,
                              !coordinator.store.contains(target), known(target) else { return (false, nil) }
                        guard valid(nonce) else { continue }
                        let (_, _, identity, cert) = try ListenerIdentity.load()
                        var key: SecKey?
                        guard SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key,
                            let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, proof(pin, target, nonce) as CFData, nil) as Data? else { continue }
                        if wake {
                            _ = try await coordinator.client.post(endpoint: endpoint, fingerprint: target, bearer: pin, route: "wake",
                                body: ["cert": cert.base64EncodedString(), "signature": signature.base64EncodedString(), "endpoints": endpoints], fastConnect: true)
                            return (true, nil)
                        }
                        let result = try await coordinator.client.post(endpoint: endpoint, fingerprint: target, bearer: pin, route: "member",
                            body: ["cert": cert.base64EncodedString(), "signature": signature.base64EncodedString()])
                        guard !Task.isCancelled, coordinator.store.automatic, !coordinator.store.needsReview,
                              known(target), !coordinator.store.contains(target), valid(result.string("token")) else { return (false, nil) }
                        try coordinator.store.add(fingerprint: target, bearer: result.string("token"), endpoint: endpoint, selectNew: false)
                        lock.withLock { unlinkedSince[target] = nil }
                        return (true, nil)
                    } catch {
                        lastErr = error
                        continue
                    }
                }
                return (false, lastErr)
            }
            var seen = Set<String>()
            let relay = PocketNet.relayAddress(target).map { [$0] } ?? []
            let cached = (nearby(target) + routes + relay).filter { seen.insert($0).inserted }
            var attempt = await tryEndpoints(coordinator.client.allowLoopback ? cached : PocketNet.reconnectRoutes(cached))
            if !attempt.connected && !Task.isCancelled && !coordinator.client.allowLoopback {
                let fresh = await Self.discoverPin(target, timeoutSeconds: 1.5)
                if !fresh.isEmpty {
                    _ = discovered(target, routes: fresh)
                    let unseen = fresh.filter { !cached.contains($0) }
                    if !unseen.isEmpty {
                        attempt = await tryEndpoints(unseen)
                    }
                }
            }
            if attempt.connected {
                if !wake { added = true }
            } else if let err = attempt.lastError {
                onError?(err)
            }
        }
        return added
    }

    static func discoverPin(_ targetPin: String, timeoutSeconds: Double = 2.2) async -> [String] {
        guard targetPin.count == 43 else { return [] }
        return await withCheckedContinuation { continuation in
            Task { @MainActor in
                let finder = PinBrowser(targetPin: targetPin) { endpoints in
                    continuation.resume(returning: endpoints)
                }
                finder.start(timeout: timeoutSeconds)
            }
        }
    }
}

@MainActor private final class PinBrowser: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let targetPin: String
    private var completion: (([String]) -> Void)?
    private var browser: NetServiceBrowser?
    private var resolving = [String: NetService]()
    private var found = [String]()
    private var timer: Task<Void, Never>?
    // Strong self-retention while active so ARC does not deallocate the browser before finish().
    private var retainedSelf: PinBrowser?

    init(targetPin: String, completion: @escaping ([String]) -> Void) {
        self.targetPin = targetPin
        self.completion = completion
    }

    func start(timeout: Double) {
        retainedSelf = self
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType: "_desket-sync._tcp.", inDomain: "local.")
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            self?.finish()
        }
    }

    private func finish() {
        timer?.cancel()
        timer = nil
        browser?.stop()
        browser = nil
        resolving.values.forEach { $0.stop() }
        resolving.removeAll()
        guard let cb = completion else {
            retainedSelf = nil
            return
        }
        completion = nil
        retainedSelf = nil
        cb(found)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser, service.name.count == 36, service.name.hasPrefix("dk-") else { return }
        let salt = String(service.name.dropFirst(3).prefix(16))
        guard PocketGroup.alias(targetPin, salt) == service.name else { return }
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 2)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving[sender.name] = nil
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        resolving[sender.name] = nil
        guard PocketNet.isServicePort(sender.port) else { return }
        for data in sender.addresses ?? [] {
            let ep: String? = data.withUnsafeBytes { buffer in
                guard let address = buffer.bindMemory(to: sockaddr.self).first,
                      address.sa_len <= data.count, let base = buffer.baseAddress else { return nil }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(base.assumingMemoryBound(to: sockaddr.self), socklen_t(address.sa_len), &host,
                                  socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
                let ip = String(cString: host).components(separatedBy: "%").first ?? ""
                guard PocketNet.classify(ip) != nil else { return nil }
                return PocketNet.formatEndpoint(host: ip, port: sender.port)
            }
            if let ep, !found.contains(ep) { found.append(ep) }
        }
        if !found.isEmpty { finish() }
    }
}
