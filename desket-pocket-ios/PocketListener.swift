import CryptoKit
import Foundation
import Network
import Observation
import Security

// Security.framework keeps the private P-256 key in the application keychain.
// The certificate is used only with the fingerprint in a one-time invitation.
private enum ListenerIdentity {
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

    static func load() throws -> (sec_identity_t, String) {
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
        return (tls, urlToken(Data(digest)))
    }
}

private func urlToken(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

@Observable final class PocketListener {
    private let storeKey = "pocket.listener.v1"
    private var trusted: [String: String] = UserDefaults.standard.dictionary(forKey: "pocket.listener.v1") as? [String: String] ?? [:]
    var devices: [String] { trusted.keys.sorted() }
    private var selected = ""
    private var allowed = Set<String>()
    private var endpoint = ""
    private var server: NWListener?
    private var packages: ReceivingPackages?
    private var transfers = Set<ObjectIdentifier>()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var watchers: [ObjectIdentifier: NWConnection] = [:]
    private var cursor = UUID().uuidString
    private weak var app: Pocket?
    var active: Bool { server != nil }
    private var pending: JSON?
    private var outcome: JSON?
    private(set) var preview = ""
    private(set) var invitation = ""
    private(set) var status = ""

    func forget(_ id: String) {
        if selected == id { stop() }
        trusted[id] = nil
        UserDefaults.standard.set(trusted, forKey: storeKey)
    }
    func stop() {
        guard active else { return }
        if let packages { Task { await packages.close() } }
        packages = nil
        transfers.removeAll()
        server?.cancel()
        server = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        watchers.removeAll()
        selected = ""
        invitation = ""
        status = ""
        pending = nil
        outcome = nil
        preview = ""
        cursor = UUID().uuidString
        if let app {
            app.sync.receiving = false
            if app.foreground {
                app.sync.restartSchedulers(app: app)
                app.sync.scheduleMutationSync(immediate: true, app: app)
            }
        }
    }
    private func dispatch(_ route: String, body: JSON) throws -> JSON {
        let scope = body.object("scope")
        guard let app, app.foreground, allowed.contains(scope.string("kind")) else { throw PocketError("请核对授权范围") }
        if scope.string("kind") == "model" { return try app.sync.receiveModel(route, body: body, app: app) }
        return try app.receivePeer(["route": route, "owner": selected, "body": body])
    }
    func decide(_ approve: Bool) {
        guard let request = pending else { return }
        let accepted = approve && (try? dispatch("apply", body: request.object("body"))) != nil
        outcome = ["id": request.string("id"), "state": accepted ? "applied" : "rejected"]
        pending = nil
        preview = ""
        status = accepted ? "已接收变更" : "已保留本机内容"
        if accepted { changed() }
    }
    func changed() {
        cursor = UUID().uuidString
        for connection in Array(watchers.values) { send(connection, ["cursor": cursor]) }
    }
    func start(_ id: String?, scopes: Set<String>, app: Pocket) {
        guard !active, app.foreground, !app.busy, !app.sync.running, !scopes.isEmpty else { return }
        do {
            guard let ip = PocketNet.localAddresses().first(where: { $0.network == .lan && PocketNet.ipv4Bytes($0.ip) != nil })?.ip else {
                throw PocketError("请先连接局域网")
            }
            let (identity, fingerprint) = try ListenerIdentity.load()
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
            let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: UInt16(PocketNet.servicePort))!)
            let listener = try NWListener(using: parameters)
            packages = try ReceivingPackages(library: app.packageLibrary)
            server = listener
            self.app = app
            app.sync.receiving = true
            app.sync.stopSchedulers()
            app.sync.stopDiscovery()
            selected = id ?? ""
            allowed = scopes
            endpoint = "\(ip):\(PocketNet.servicePort)"
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, server === listener else { return }
                    switch state {
                    case .ready:
                        status = "正在接收 · \(endpoint)"
                        if id == nil {
                            invitation = endpoint + "#" + fingerprint + "." + urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
                            try? await Task.sleep(for: .seconds(900))
                            if server === listener && !invitation.isEmpty { stop() }
                        }
                    case .failed(let error): stop(); status = error.localizedDescription
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                Task { @MainActor in
                    guard let self, let listener, server === listener, connections.count < 8,
                          case .hostPort(let host, _) = connection.endpoint,
                          PocketNet.classify(String(String(describing: host).prefix { $0 != "%" })) == .lan else { connection.cancel(); return }
                    let key = ObjectIdentifier(connection)
                    connections[key] = connection
                    connection.start(queue: .main)
                    receive(connection, Data())
                    try? await Task.sleep(for: .seconds(10))
                    if transfers.contains(key) { try? await Task.sleep(for: .seconds(590)) }
                    if connections[key] != nil && watchers[key] == nil { close(connection) }
                }
            }
            listener.start(queue: .main)
        } catch { status = error.localizedDescription }
    }

    private func close(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        watchers[key] = nil
        transfers.remove(key)
        connections[key] = nil
        connection.cancel()
    }
    private func send(_ connection: NWConnection, _ body: JSON) {
        watchers[ObjectIdentifier(connection)] = nil
        guard let bytes = try? JSONSerialization.data(withJSONObject: body), bytes.count <= 2097152 else { close(connection); return }
        let code = body["error"] == nil ? "200 OK" : "400 Bad Request"
        let header = "HTTP/1.1 \(code)\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + bytes, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(connection) }
        })
    }
    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, done, error in
            Task { @MainActor in
                guard let self, connections[ObjectIdentifier(connection)] != nil else { return }
                guard let chunk, error == nil else { close(connection); return }
                let data = buffer + chunk
                do {
                    if try !parse(connection, data) {
                        if done { close(connection) } else { receive(connection, data) }
                    }
                } catch { send(connection, ["error": String(error.localizedDescription.prefix(180))]) }
            }
        }
    }
    private func parse(_ connection: NWConnection, _ data: Data) throws -> Bool {
        let invalid = PocketError("无效的同步请求")
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > 8192 { throw invalid }
            return false
        }
        guard end.lowerBound <= 8192, let raw = String(data: data[..<end.lowerBound], encoding: .utf8) else { throw invalid }
        let lines = raw.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ")
        guard path.count == 3, ["POST", "GET", "PUT"].contains(String(path[0])), path[1].hasPrefix("/desket/v1/"), path[2] == "HTTP/1.1" else { throw invalid }
        let route = String(path[1].dropFirst("/desket/v1/".count))
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, headers[parts[0].lowercased()] == nil else { throw invalid }
            headers[parts[0].lowercased()] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        guard headers["origin"] == nil, headers["transfer-encoding"] == nil,
              let auth = headers["authorization"], auth.hasPrefix("Bearer "), auth.utf8.count == 50 else { throw invalid }
        let bearer = String(auth.dropFirst(7))
        if route != "pair" {
            guard !selected.isEmpty, trusted[selected] == urlToken(Data(SHA256.hash(data: Data(bearer.utf8)))) else { throw invalid }
        }
        if path[0] != "POST" {
            guard route.hasPrefix("resources/file?id="), let packages else { throw invalid }
            let key = ObjectIdentifier(connection)
            transfers.insert(key)
            let id = String(route.dropFirst("resources/file?id=".count))
            Task {
                do {
                    let response = try await packages.stream(connection, method: String(path[0]), id: id,
                                                             headers: headers, initial: Data(data[end.upperBound...]))
                    if let response { send(connection, response) } else { close(connection) }
                } catch { close(connection) }
            }
            return true
        }
        guard headers["content-type"] == "application/json", let size = Int(headers["content-length"] ?? ""),
              (2...2097152).contains(size) else { throw invalid }
        if data.count < end.upperBound + size { return false }
        guard data.count == end.upperBound + size else { throw invalid }
        let body = try Data(data[end.upperBound...]).object()
        if route == "pair" {
            guard !invitation.isEmpty, invitation.hasSuffix("." + bearer) else { throw invalid }
            let secret = urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            let platform = body.string("platform")
            let label = ["PC", "Android", "iOS"].contains(platform) ? platform : "Pocket"
            selected = label + " · " + String(UUID().uuidString.prefix(8))
            trusted[selected] = urlToken(Data(SHA256.hash(data: Data(secret.utf8))))
            UserDefaults.standard.set(trusted, forKey: storeKey)
            invitation = ""
            status = "已连接 " + selected
            send(connection, ["token": secret, "addresses": [endpoint]])
            return true
        }
        switch route {
        case "resources":
            guard let packages else { throw invalid }
            let key = ObjectIdentifier(connection)
            transfers.insert(key)
            Task {
                guard connections[key] != nil else { return }
                do {
                    let response = try await packages.request(body, allowed: allowed)
                    if response.number("added") > 0 { app?.reloadPackagesFromDisk() }
                    send(connection, response)
                } catch { send(connection, ["error": error.localizedDescription]) }
            }
        case "hello":
            var hello: JSON = ["platform": "iOS", "addresses": [endpoint], "scopes": Array(allowed), "automatic": true,
                               "needsReview": false, "cursor": cursor, "capabilities": ["turns", "careSnapshot", "careAction"]]
            if let current = app?.current { hello["activeCharacter"] = ["id": current.identity, "version": current.version] }
            send(connection, hello)
        case "groups":
            guard allowed.contains("groups"), let app else { throw invalid }
            try app.groups.load()
            let records = app.groups.records.filter(SyncProtocol.isSyncableGroupRecord)
            switch body.string("op") {
            case "index": send(connection, ["ids": records.map { $0.string("id") }])
            case "read":
                guard let row = records.first(where: { $0.string("id") == body.string("id") }) else { throw invalid }
                send(connection, ["record": SyncProtocol.sanitizedGroupForUpload(row)])
            case "append":
                let row = SyncProtocol.sanitizedGroupForUpload(body.object("record"))
                guard SyncProtocol.isSyncableGroupRecord(row), !row.string("id").isEmpty else { throw invalid }
                let count = app.groups.records.count
                try app.groups.importSynced(row)
                send(connection, ["added": app.groups.records.count > count])
            default: throw invalid
            }
        case "changes":
            if body.string("cursor") != cursor { send(connection, ["cursor": cursor]); return true }
            let key = ObjectIdentifier(connection)
            watchers[key] = connection
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(85))
                guard let self, watchers[key] === connection else { return }
                send(connection, ["cursor": cursor])
            }
        case "push":
            let scope = body.object("scope")
            guard pending == nil, let kind = SyncScopeKind(rawValue: scope.string("kind")),
                  SyncScopeKind.threeWayScopes.contains(kind) else { throw invalid }
            let previous = try dispatch("revision", body: ["scope": scope])
            guard previous.string("revision") == body.string("revision") else { throw PocketError("请重新核对本机内容") }
            let id = UUID().uuidString
            pending = ["id": id, "body": body]
            preview = selected + " · " + kind.label + " " + scope.string("characterId") + "\n" + SyncProtocol.summary(kind: kind, value: body.object("value"))
            send(connection, ["id": id])
        case "status", "cancel":
            let id = body.string("id")
            if pending?.string("id") == id && route == "cancel" { decide(false) }
            let state = pending?.string("id") == id ? "pending" : (outcome?.string("id") == id ? outcome?.string("state") : nil)
            send(connection, ["state": state ?? "unknown"])
        default:
            send(connection, try dispatch(route, body: body))
        }
        return true
    }
}
