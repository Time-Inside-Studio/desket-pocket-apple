import CryptoKit
import Foundation
import Network
import Observation
import Security

@Observable final class PocketListener {
    private var tunnel: SyncRelay?
    private let browser = GroupBrowser()
    private let group = PocketGroup.shared
    private var challenges: [String: (nonce: String, until: Date)] = [:]
    private let storeKey = "pocket.listener.v1"
    private var trusted: [String: String] = UserDefaults.standard.dictionary(forKey: "pocket.listener.v1") as? [String: String] ?? [:]
    var devices: [String] { trusted.keys.filter { !group.removed(group.link($0)) }.sorted() }
    private var allowed = Set<String>()
    private var servers: [String: NWListener] = [:]
    private var hosts = [String]()
    private(set) var endpoints = [String]()
    private var manual = UserDefaults.standard.stringArray(forKey: "pocket.qr.hosts") ?? []
    var selectedEndpoints: [String] {
        if let route = PocketNet.relayAddress(fingerprint) { return Array(directEndpoints.prefix(3)) + [route] }
        return directEndpoints
    }
    private var directEndpoints: [String] {
        let live = manual.filter(endpoints.contains)
        if !live.isEmpty { return Array(live.prefix(4)) }
        var result = Array(endpoints.prefix(1))
        for kind in [SyncNetwork.ipv6, .tailscale] {
            if let endpoint = endpoints.first(where: { item in
                guard let parsed = PocketNet.parseEndpoint(item) else { return false }
                return PocketNet.classify(parsed.host) == kind
            }), !result.contains(endpoint) { result.append(endpoint) }
        }
        return Array((result + endpoints.filter { !result.contains($0) }).prefix(4))
    }
    func choose(_ values: [String]) {
        manual = values
        UserDefaults.standard.set(values, forKey: "pocket.qr.hosts")
        updateCode()
    }
    private func updateCode() {
        if let suffix = invitation.firstIndex(of: "#") {
            invitation = selectedEndpoints.joined(separator: ",") + String(invitation[suffix...])
        }
    }
    private var packages: [String: ReceivingPackages] = [:]
    private var fingerprint = ""
    private var ready = false
    private var inviting = false
    private var expiry: Task<Void, Never>?
    private var pendingOwner = ""
    private var outcomes: [String: JSON] = [:]
    private var transfers = Set<ObjectIdentifier>()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var watchers: [ObjectIdentifier: NWConnection] = [:]
    private var wsPeers: [ObjectIdentifier: (connection: NWConnection, owner: String)] = [:]
    private var pendingChanges: [String: Set<String>] = [:]
    private var flushTask: Task<Void, Never>?
    private var wsBuffers: [ObjectIdentifier: Data] = [:]
    private(set) var connectedDevices: Set<String> = []
    private var cursor = UUID().uuidString
    private weak var app: Pocket?
    var active: Bool { !servers.isEmpty }
    private var pending: JSON?
    private(set) var joined = ""
    private(set) var preview = ""
    private(set) var invitation = ""
    private(set) var status = ""

    private static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let addr): return PocketNet.stripZone(addr.debugDescription)
        case .ipv6(let addr): return PocketNet.stripZone(addr.debugDescription)
        case .name(let name, _): return PocketNet.stripZone(name)
        @unknown default: return PocketNet.stripZone(String(describing: host))
        }
    }

    func forget(_ id: String) {
        if let app {
            Task { await app.forgetDevice(incomingID: id) }
            return
        }
        let pin = group.link(id)
        group.forget(pin)
        group.unlink(id)
        trusted[id] = nil
        UserDefaults.standard.set(trusted, forKey: storeKey)
        group.resetIfEmpty()
    }

    @discardableResult
    func notifyAndForget(owner: String? = nil, pin: String? = nil, notify: Bool = true) async -> String {
        let resolvedPin = (pin?.isEmpty == false ? pin : owner.map { group.link($0) }) ?? ""
        let matchedOwners = trusted.keys.filter { key in
            (owner != nil && key == owner) || (!resolvedPin.isEmpty && group.link(key) == resolvedPin)
        }
        let matchedConns = wsPeers.values.filter { entry in
            matchedOwners.contains(entry.owner) || (!resolvedPin.isEmpty && group.link(entry.owner) == resolvedPin)
        }
        if notify && !matchedConns.isEmpty,
           let payload = try? JSONSerialization.data(withJSONObject: ["type": "removed", "by": fingerprint]) {
            for entry in matchedConns {
                sendWsFrame(entry.connection, opcode: 0x1, payload: payload)
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        for entry in matchedConns {
            close(entry.connection)
        }
        if !matchedOwners.isEmpty {
            for id in matchedOwners {
                trusted[id] = nil
                group.unlink(id)
            }
            UserDefaults.standard.set(trusted, forKey: storeKey)
        }
        return resolvedPin
    }

    func restart(app: Pocket) {
        stop()
        if app.foreground && app.hasSyncGroup && app.sync.automatic && !app.sync.needsReview {
            start(app: app)
        }
    }

    func cancelInvitation() {
        inviting = false
        invitation = ""
        expiry?.cancel()
        expiry = nil
        if devices.isEmpty && app?.sync.paired != true && active { stop() }
    }

    private func issueInvitation() {
        guard inviting, ready else { return }
        invitation = selectedEndpoints.joined(separator: ",") + "#" + fingerprint + "." + urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(900)) } catch { return }
            self?.cancelInvitation()
            self?.status = "二维码已过期，请重新展码"
        }
    }

    func configureRelay(_ host: String, mode: String, cellular: Bool, app: Pocket) {
        UserDefaults.standard.set(mode, forKey: "sync.mode")
        UserDefaults.standard.set(cellular, forKey: "sync.cellular")
        app.sync.restartSchedulers(app: app)
        UserDefaults.standard.set(host, forKey: "sync.relay")
        if active {
            let show = inviting
            stop()
            start(app: app, invite: show)
        }
    }

    func stop() {
        tunnel?.stop()
        tunnel = nil
        inviting = false
        ready = false
        expiry?.cancel()
        expiry = nil
        for session in packages.values { Task { await session.close() } }
        packages.removeAll()
        transfers.removeAll()
        servers.values.forEach { $0.cancel() }
        servers.removeAll()
        challenges.removeAll()
        browser.stop()
        group.endpoints = []
        endpoints.removeAll()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        watchers.removeAll()
        flushTask?.cancel()
        flushTask = nil
        pendingChanges.removeAll()
        for entry in wsPeers.values { app?.deviceEvents.detach(entry.connection) }
        wsPeers.removeAll()
        wsBuffers.removeAll()
        connectedDevices.removeAll()
        pendingOwner = ""
        invitation = ""
        status = ""
        pending = nil
        outcomes.removeAll()
        preview = ""
        cursor = UUID().uuidString
    }
    private func dispatch(_ route: String, body: JSON, owner: String) throws -> JSON {
        guard devices.contains(owner) else { throw PocketError("设备已移出组") }
        let scope = body.object("scope")
        guard let app, app.foreground, allowed.contains(scope.string("kind")) else { throw PocketError("请核对授权范围") }
        if scope.string("kind") == "model" { return try app.sync.receiveModel(route, body: body, app: app) }
        return try app.receivePeer(["route": route, "owner": owner, "body": body])
    }
    func decide(_ approve: Bool) {
        guard let request = pending else { return }
        let credential = request["apiKey"] != nil
        let accepted: Bool
        if credential {
            if approve, let app, devices.contains(pendingOwner), app.foreground, !app.savingModel, !app.sync.needsReview,
               app.sync.scopes.contains("model"), app.service.activeProviderID == request.string("provider"),
               app.service.base == request.string("baseUrl"),
               let saved = try? app.service.saving(key: request.string("apiKey"), clear: false) {
                app.service = saved
                if app.current != nil { app.command("model.settings", saved.settings) }
                accepted = true
            } else { accepted = false }
        } else {
            accepted = approve && (try? dispatch("apply", body: request.object("body"), owner: pendingOwner)) != nil
        }
        outcomes[pendingOwner] = ["id": request.string("id"), "state": accepted ? "applied" : "rejected"]
        pending = nil
        preview = ""
        status = accepted ? "已接收变更" : "已保留本机内容"
        if accepted { relay(kind: credential ? "model" : request.object("body").object("scope").string("kind"), source: pendingOwner) }
    }
    func changed(kind: String? = nil, source: String? = nil) {
        if let kind, !allowed.contains(kind) { return }
        cursor = UUID().uuidString
        for connection in Array(watchers.values) {
            var poll: JSON = ["cursor": cursor]
            if let kind, !kind.isEmpty { poll["kind"] = kind }
            send(connection, poll)
        }
        for entry in wsPeers.values where entry.owner != source {
            pendingChanges[entry.owner, default: []].insert(kind ?? "")
        }
        guard !pendingChanges.isEmpty, flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(DeviceEvents.changeWindowMs))
            guard let self, !Task.isCancelled else { return }
            for entry in self.wsPeers.values {
                guard let kinds = self.pendingChanges[entry.owner] else { continue }
                var event: JSON = ["type": "change", "cursor": self.cursor]
                if !kinds.contains("") {
                    if kinds.count == 1 { event["kind"] = kinds.first }
                    else { event["kinds"] = kinds.sorted() }
                }
                self.sendJSON(entry.connection, event)
            }
            self.pendingChanges.removeAll()
            self.flushTask = nil
        }
    }
    private func relay(kind: String? = nil, source: String? = nil) {
        changed(kind: kind, source: source)
        if let app { app.sync.scheduleMutationSync(kind: kind, app: app) }
    }
    func networkChanged(app: Pocket) {
        guard app.foreground, !app.sync.needsReview else { return }
        if active, hosts == PocketNet.listenerAddresses() { return }
        let show = inviting
        if active { stop() }
        if show || (app.sync.automatic && app.hasSyncGroup) { start(app: app, invite: show) }
    }

    func start(app: Pocket, invite: Bool = false) {
        guard app.foreground, !app.sync.needsReview else { return }
        if invite {
            joined = ""
            status = ""
            inviting = true
        }
        if active {
            if ready || !endpoints.isEmpty {
                if invite { issueInvitation() }
                return
            }
            stop()
            if invite { inviting = true }
        }
        let savedPort = UserDefaults.standard.integer(forKey: "pocket.listener.port")
        let port = !devices.isEmpty && PocketNet.isServicePort(savedPort) ? savedPort : PocketNet.servicePort
        listen(app: app, port: port, retry: true)
    }

    private func listen(app: Pocket, port: Int, retry: Bool) {
        allowed = app.sync.scopes
        do {
            hosts = PocketNet.listenerAddresses()
            guard !hosts.isEmpty else {
                throw PocketError("请先连接 Wi-Fi 或有线局域网，再展码")
            }
            let (identity, fingerprint, _, _) = try ListenerIdentity.load()
            group.pin = fingerprint
            self.app = app
            self.fingerprint = fingerprint
            status = ""
            for ip in hosts {
                try bind(ip, identity: identity, port: port, retry: retry)
            }
        } catch { stop(); status = error.localizedDescription }
    }

    private func bind(_ ip: String, identity: sec_identity_t, port: Int, retry: Bool) throws {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: UInt16(port))!)
        let listener = try NWListener(using: parameters)
        if ip == hosts.first, PocketNet.classify(ip) == .lan {
            let salt = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
            listener.service = NWListener.Service(name: PocketGroup.alias(fingerprint, salt), type: "_desket-sync._tcp")
        }
        servers[ip] = listener
        let endpoint = PocketNet.formatEndpoint(host: ip, port: port)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            Task { @MainActor [weak self, weak listener] in
                guard let self, let listener, servers[ip] === listener else { return }
                switch state {
                case .ready:
                    endpoints = hosts.filter { $0 != "127.0.0.1" }.map { PocketNet.formatEndpoint(host: $0, port: port) }.filter { $0 == endpoint || self.endpoints.contains($0) }
                    group.endpoints = selectedEndpoints
                    if let app, app.sync.automaticReady { app.sync.scheduleMutationSync(app: app) }
                    if ready { updateCode(); return }
                    ready = true
                    if PocketNet.mode == "auto", let host = UserDefaults.standard.string(forKey: "sync.relay"), PocketNet.isDomain(host),
                       let localPort = NWEndpoint.Port(rawValue: UInt16(port)) {
                        tunnel = SyncRelay(host: host, identity: identity, target: .hostPort(host: NWEndpoint.Host(ip), port: localPort))
                        tunnel?.start()
                    }
                    browser.start { [weak self] pin in
                        if let app = self?.app { app.sync.memberFound(pin, app: app) }
                    }
                    UserDefaults.standard.set(port, forKey: "pocket.listener.port")
                    issueInvitation()
                case .failed(.posix(.EADDRINUSE)) where servers.count == 1 || ip == hosts.first:
                    let invite = inviting
                    stop()
                    if retry, let app = self.app, app.foreground {
                        inviting = invite
                        let next = port == PocketNet.servicePort ? PocketNet.alternatePort : PocketNet.servicePort
                        listen(app: app, port: next, retry: false)
                    } else { status = "同步端口被占用，请稍后重试" }
                case .failed where servers.count > 1:
                    servers[ip] = nil
                    endpoints.removeAll { $0 == endpoint }
                    group.endpoints = selectedEndpoints
                    if endpoints.isEmpty { ready = false; invitation = "" } else { updateCode() }
                case .failed(let error): stop(); status = error.localizedDescription
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor [weak self, weak listener, weak connection] in
                guard let self, let listener, let connection else { return }
                guard servers[ip] === listener, connections.count < 24,
                      case .hostPort(let host, _) = connection.endpoint,
                      PocketNet.permits(Self.hostString(host)),
                      PocketNet.sameScope(peer: Self.hostString(host), listener: ip, allowLoopback: ip == "127.0.0.1") else { connection.cancel(); return }
                let key = ObjectIdentifier(connection)
                connections[key] = connection
                connection.stateUpdateHandler = { [weak self, weak connection] state in
                    if case .failed = state {
                        Task { @MainActor [weak self, weak connection] in
                            if let connection { self?.close(connection) }
                        }
                    } else if case .cancelled = state {
                        Task { @MainActor [weak self, weak connection] in
                            if let connection { self?.close(connection) }
                        }
                    }
                }
                connection.start(queue: .main)
                receive(connection, Data())
                try? await Task.sleep(for: .seconds(10))
                if transfers.contains(key) { try? await Task.sleep(for: .seconds(590)) }
                if connections[key] != nil && watchers[key] == nil && wsPeers[key] == nil { close(connection) }
            }
        }
        listener.start(queue: .main)
    }

    private func close(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        watchers[key] = nil
        if wsPeers.removeValue(forKey: key) != nil {
            app?.deviceEvents.detach(connection)
            wsBuffers[key] = nil
            connectedDevices = Set(wsPeers.values.map(\.owner))
        }
        transfers.remove(key)
        connections[key] = nil
        connection.cancel()
    }
    private func sendJSON(_ connection: NWConnection, _ value: JSON) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes) {
            sendWsFrame(connection, opcode: 0x1, payload: data)
        }
    }
    private func sendWsFrame(_ connection: NWConnection, opcode: UInt8, payload: Data) {
        var frame = Data([0x80 | (opcode & 0x0f)])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count < 65536 {
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xff))
            frame.append(UInt8(payload.count & 0xff))
        } else { return }
        frame.append(payload)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }
    private func receiveWs(_ connection: NWConnection, owner: String) {
        let key = ObjectIdentifier(connection)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] chunk, _, done, error in
            Task { @MainActor [weak self, weak connection] in
                guard let self, let connection, self.wsPeers[key] != nil else { return }
                guard let chunk, error == nil else { self.close(connection); return }
                var buf = (self.wsBuffers[key] ?? Data()) + chunk
                while buf.count >= 2 {
                    let b0 = buf[buf.startIndex], b1 = buf[buf.startIndex + 1]
                    let opcode = b0 & 0x0f
                    let masked = (b1 & 0x80) != 0
                    var len = Int(b1 & 0x7f)
                    var offset = 2
                    if len == 126 {
                        guard buf.count >= 4 else { break }
                        len = (Int(buf[buf.startIndex + 2]) << 8) | Int(buf[buf.startIndex + 3])
                        offset = 4
                    } else if len == 127 {
                        self.close(connection); return
                    }
                    if len > 65536 { self.close(connection); return }
                    let total = offset + (masked ? 4 : 0) + len
                    guard buf.count >= total else { break }
                    let maskKey = masked ? Array(buf[(buf.startIndex + offset)..<(buf.startIndex + offset + 4)]) : []
                    offset += masked ? 4 : 0
                    var payload = Data(buf[(buf.startIndex + offset)..<(buf.startIndex + offset + len)])
                    if masked {
                        for i in 0..<payload.count { payload[i] ^= maskKey[i & 3] }
                    }
                    buf.removeFirst(total)
                    switch opcode {
                    case 0x8:
                        self.sendWsFrame(connection, opcode: 0x8, payload: Data())
                        self.close(connection)
                        return
                    case 0x9:
                        self.sendWsFrame(connection, opcode: 0xA, payload: payload)
                    case 0xA:
                        break
                    case 0x1:
                        if let obj = try? payload.object() {
                            let kind = obj.string("type")
                            if kind == "ping", let pong = try? JSONSerialization.data(withJSONObject: ["type": "pong"]) {
                                self.sendWsFrame(connection, opcode: 0x1, payload: pong)
                            } else if kind == "removed" {
                                let pin = self.group.link(owner)
                                self.close(connection)
                                self.app?.handleRemoteRemoval(pin: pin, owner: owner)
                                return
                            } else if kind == "events.ready", obj.number("v") == 1 {
                                let pin = self.group.link(owner)
                                self.app?.deviceEvents.attach(connection, peer: pin, active: { [weak self] in
                                    guard let self else { return false }
                                    return self.wsPeers[key]?.owner == owner && self.group.link(owner) == pin && self.devices.contains(owner)
                                }, write: { [weak self, weak connection] frame in
                                    if let connection { self?.sendJSON(connection, frame) }
                                })
                            } else if kind == "event" {
                                self.app?.deviceEvents.receive(connection, frame: obj)
                            }
                        }
                    default: break
                    }
                }
                self.wsBuffers[key] = buf
                if done { self.close(connection) } else { self.receiveWs(connection, owner: owner) }
            }
        }
    }
    private func send(_ connection: NWConnection, _ body: JSON, status: String? = nil) {
        watchers[ObjectIdentifier(connection)] = nil
        guard let bytes = try? JSONSerialization.data(withJSONObject: body), bytes.count <= 2097152 else { close(connection); return }
        let code = status ?? (body["error"] == nil ? "200 OK" : (body.flag("revoked") ? "403 Forbidden" : "400 Bad Request"))
        let header = "HTTP/1.1 \(code)\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        // Send with .finalMessage + isComplete: true so Network.framework flushes all bytes and sends a graceful
        // TLS close_notify + TCP FIN instead of aborting with TCP RST via immediate connection.cancel().
        connection.send(content: Data(header.utf8) + bytes, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self, weak connection] _ in
            Task { @MainActor [weak self, weak connection] in
                try? await Task.sleep(for: .milliseconds(1500))
                if let connection { self?.close(connection) }
            }
        })
    }
    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, done, error in
            Task { @MainActor [weak self] in
                guard let self, connections[ObjectIdentifier(connection)] != nil else { return }
                guard let chunk, error == nil else { close(connection); return }
                let data = buffer + chunk
                do {
                    if try !parse(connection, data) {
                        if done { close(connection) } else { receive(connection, data) }
                    }
                } catch let err as PeerError where err.kind == .forbidden || err.revoked {
                    send(connection, ["error": String(err.localizedDescription.prefix(180)), "revoked": err.revoked], status: "403 Forbidden")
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
        let uniqueHeaders: Set<String> = ["authorization", "content-length", "content-type", "host", "sec-websocket-key"]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { throw invalid }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            if uniqueHeaders.contains(key), headers[key] != nil { throw invalid }
            headers[key] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        guard headers["origin"] == nil, headers["transfer-encoding"] == nil,
              let auth = headers["authorization"], auth.hasPrefix("Bearer "), auth.utf8.count == 50 else { throw invalid }
        let bearer = String(auth.dropFirst(7))
        let digest = urlToken(Data(SHA256.hash(data: Data(bearer.utf8))))
        let owner = trusted.first(where: { $0.value == digest })?.key ?? ""
        let isPublicRoute = ["pair", "challenge", "member", "wake"].contains(route) && path[0] == "POST"
        if !isPublicRoute && (owner.isEmpty || group.removed(group.link(owner))) {
            send(connection, ["error": "设备未获授权", "revoked": true], status: "403 Forbidden")
            return true
        }
        if path[0] == "GET" && route == "ws" {
            guard !owner.isEmpty, let wsKey = headers["sec-websocket-key"] else { throw invalid }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            let key = ObjectIdentifier(connection)
            wsPeers[key] = (connection, owner)
            wsBuffers[key] = Data(data[end.upperBound...])
            connectedDevices = Set(wsPeers.values.map(\.owner))
            connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] err in
                Task { @MainActor [weak self] in
                    guard let self, self.wsPeers[key] != nil else { return }
                    if err != nil { self.close(connection); return }
                    self.sendJSON(connection, DeviceEvents.ready)
                    self.receiveWs(connection, owner: owner)
                }
            })
            return true
        }
        if path[0] != "POST" {
            guard let app else { throw invalid }
            if packages[owner] == nil { packages[owner] = try ReceivingPackages(library: app.packageLibrary) }
            guard let packages = packages[owner] else { throw invalid }
            let key = ObjectIdentifier(connection)
            transfers.insert(key)
            if route.hasPrefix("resources/object?") {
                var query: [String: String] = [:]
                for part in route.dropFirst("resources/object?".count).split(separator: "&") {
                    let kv = part.split(separator: "=", maxSplits: 1)
                    if kv.count == 2 { query[String(kv[0])] = String(kv[1]) }
                }
                let allowedScopes = allowed
                let initial = Data(data[end.upperBound...])
                let method = String(path[0])
                Task {
                    do {
                        let response = try await packages.streamObject(connection, method: method, query: query, headers: headers, initial: initial, allowed: allowedScopes)
                        if let response { send(connection, response) } else { close(connection) }
                    } catch { send(connection, ["error": error.localizedDescription]) }
                }
                return true
            }
            guard route.hasPrefix("resources/file?id=") else { throw invalid }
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
        let contentType = headers["content-type"]?.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard contentType == "application/json", let size = Int(headers["content-length"] ?? ""),
              (2...2097152).contains(size) else { throw invalid }
        if data.count < end.upperBound + size { return false }
        guard data.count == end.upperBound + size else { throw invalid }
        let body = try Data(data[end.upperBound...]).object()
        if route == "challenge" {
            guard group.known(bearer) else { throw invalid }
            let nonce = urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            challenges[bearer] = (nonce, Date().addingTimeInterval(30))
            send(connection, ["nonce": nonce, "wake": true])
            return true
        }
        if route == "member" || route == "wake" {
            guard let challenge = challenges.removeValue(forKey: bearer), challenge.until >= Date(),
                group.verify(bearer, nonce: challenge.nonce, body: body) else { throw invalid }
            if route == "wake" {
                guard let app, app.sync.automatic, !app.sync.needsReview, app.sync.coordinator.store.contains(bearer) else { throw invalid }
                let hints = PocketNet.reconnectRoutes(Array((body["endpoints"] as? [String] ?? []).prefix(4)))
                _ = group.discovered(bearer, routes: hints)
                app.sync.memberFound(bearer, app: app)
                send(connection, ["ok": true])
                return true
            }
            let member = devices.first { group.link($0) == bearer } ?? "Desket - " + String(bearer.prefix(8))
            let secret = urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            trusted[member] = urlToken(Data(SHA256.hash(data: Data(secret.utf8))))
            group.link(member, bearer)
            UserDefaults.standard.set(trusted, forKey: storeKey)
            changed()
            send(connection, ["token": secret])
            return true
        }
        if route == "pair" {
            guard inviting, !invitation.isEmpty, invitation.hasSuffix("." + bearer) else { throw invalid }
            let secret = urlToken(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            let platform = body.string("platform")
            let label = ["PC", "Android", "iOS"].contains(platform) ? platform : "Pocket"
            let member = label + " - " + String(UUID().uuidString.prefix(8))
            let incomingMesh = body.object("mesh")
            let sourcePin = incomingMesh.string("self")
            try group.receive(incomingMesh, owner: member, joining: true)
            if !sourcePin.isEmpty {
                for existing in trusted.keys where existing != member && group.link(existing) == sourcePin {
                    for entry in wsPeers.values where entry.owner == existing { close(entry.connection) }
                    trusted[existing] = nil
                    group.unlink(existing)
                }
            }
            group.rememberPlatform(member, label)
            trusted[member] = urlToken(Data(SHA256.hash(data: Data(secret.utf8))))
            UserDefaults.standard.set(trusted, forKey: storeKey)
            inviting = false
            expiry?.cancel()
            invitation = ""
            joined = member
            status = member + " 已加入设备组"
            changed()
            if let app { app.sync.restartSchedulers(app: app) }
            send(connection, ["token": secret, "addresses": selectedEndpoints, "mesh": group.packet()])
            return true
        }
        switch route {
        case "leave":
            let pin = group.link(owner)
            send(connection, ["ok": true])
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(80))
                self?.app?.handleRemoteRemoval(pin: pin, owner: owner)
            }
        case "resources":
            guard let app, !allowed.isDisjoint(with: ["characters", "collections"]) else { throw invalid }
            if packages[owner] == nil { packages[owner] = try ReceivingPackages(library: app.packageLibrary) }
            guard let packages = packages[owner] else { throw invalid }
            let key = ObjectIdentifier(connection)
            transfers.insert(key)
            Task {
                guard connections[key] != nil else { return }
                do {
                    let response = try await packages.request(body, allowed: allowed)
                    if response.number("added") > 0 || response.number("pending") > 0 { app.reloadPackagesFromDisk(); relay() }
                    send(connection, response)
                } catch { send(connection, ["error": error.localizedDescription]) }
            }
        case "hello":
            let updated = try group.receive(body.object("mesh"), owner: owner, established: true)
            group.rememberPlatform(owner, body.string("platform"))
            if updated { relay() }
            if let app, app.sync.automatic, !app.sync.needsReview,
               updated {
                Task { await app.sync.connectMeshIfNeeded(app: app) }
            }
            var hello: JSON = ["mesh": group.packet(), "platform": "iOS", "addresses": selectedEndpoints, "scopes": Array(SyncScopeKind.grants(for: allowed)), "automatic": app?.sync.automatic == true, "group": true,
                               "needsReview": false, "cursor": cursor, "capabilities": ["ws", "turns", "multiReply", "careSnapshot", "careAction", "objects", "modelKeysV1"]]
            hello["otherMembers"] = max(0, devices.count - 1) + (app?.sync.devices.count ?? 0)
            if let current = app?.current { hello["activeCharacter"] = ["id": current.identity, "version": current.version] }
            send(connection, hello)
        case "groups":
            guard allowed.contains("groups"), let app else { throw invalid }
            try app.groups.load()
            let records = app.groups.records.filter(SyncProtocol.isSyncableGroupRecord)
            switch body.string("op") {
            case "index":
                let heads = Dictionary(uniqueKeysWithValues: records.map { ($0.string("id"), SyncProtocol.groupHead($0)) })
                send(connection, ["ids": Array(heads.keys), "heads": heads])
            case "read":
                guard let row = records.first(where: { $0.string("id") == body.string("id") }) else { throw invalid }
                send(connection, ["record": SyncProtocol.sanitizedGroupForUpload(row)])
            case "append":
                let row = SyncProtocol.sanitizedGroupForUpload(body.object("record"))
                guard SyncProtocol.isSyncableGroupRecord(row), !row.string("id").isEmpty else { throw invalid }
                let hidden = app.sync.coordinator.store.hiddenGroups.contains(row.string("id"))
                let changed = hidden ? false : try app.groups.importSynced(row)
                if changed { relay(kind: "groups", source: owner) }
                send(connection, ["added": changed])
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
        case "modelkeys":
            guard let app, devices.contains(owner), !group.removed(group.link(owner)), allowed.contains("model") else { throw invalid }
            do {
                send(connection, try app.sync.localModelKeys(body, app: app, incoming: true))
                if body.string("op") == "put" { relay(kind: "model", source: owner) }
            } catch { send(connection, ["error": "模型服务或密钥已变化，请稍后同步"]) }
        case "credentials":
            guard let app, app.foreground, !app.sync.needsReview, app.sync.scopes.contains("model"), pending == nil,
                  !app.service.base.isEmpty, body.string("baseUrl") == app.service.base else {
                throw PocketError("请在两端选择同一服务并开启模型配置同步")
            }
            let token = body.string("apiKey").trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...4000).contains(token.count), !token.contains(where: { $0.isNewline || $0.asciiValue == 0 }) else { throw invalid }
            let id = UUID().uuidString
            pendingOwner = owner
            pending = ["id": id, "provider": app.service.activeProviderID, "baseUrl": app.service.base, "apiKey": token]
            preview = "\(owner) 请求替换当前模型服务的访问密钥\n\(app.service.base)"
            send(connection, ["id": id])
        case "push":
            let scope = body.object("scope")
            guard pending == nil, let kind = SyncScopeKind(rawValue: scope.string("kind")),
                  SyncScopeKind.threeWayScopes.contains(kind) else { throw invalid }
            let previous = try dispatch("revision", body: ["scope": scope], owner: owner)
            guard previous.string("revision") == body.string("revision") else { throw PocketError("请重新核对本机内容") }
            let id = UUID().uuidString
            pendingOwner = owner
            pending = ["id": id, "body": body]
            preview = owner + " / " + kind.label + " " + scope.string("characterId") + "\n" + SyncProtocol.summary(kind: kind, value: body.object("value"))
            send(connection, ["id": id])
        case "status", "cancel":
            let id = body.string("id")
            let waiting = pendingOwner == owner && pending?.string("id") == id
            if waiting && route == "cancel" { decide(false) }
            let outcome = outcomes[owner]
            let state = waiting && pending != nil ? "pending" : (outcome?.string("id") == id ? outcome?.string("state") : nil)
            send(connection, ["state": state ?? "unknown"])
        default:
            let result = try dispatch(route, body: body, owner: owner)
            if route == "apply" || route == "care" || result.number("added") > 0 {
                relay(kind: body.object("scope").string("kind"), source: owner)
            }
            send(connection, result)
        }
        return true
    }
}

// A service name is only a hint. The TLS layer still pins the full certificate.
@MainActor private final class GroupBrowser: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private var browser: NetServiceBrowser?
    private var resolving = [String: NetService]()
    private var update: ((String) -> Void)?
    func start(_ update: @escaping (String) -> Void) {
        stop()
        self.update = update
        let browser = NetServiceBrowser()
        self.browser = browser
        browser.delegate = self
        browser.searchForServices(ofType: "_desket-sync._tcp.", inDomain: "local.")
    }
    func stop() {
        browser?.stop()
        browser = nil
        resolving.values.forEach { $0.stop() }
        resolving.removeAll()
        update = nil
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard self.browser === browser, resolving.count < 32, PocketGroup.shared.match(service.name) != nil else { return }
        resolving[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 4)
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) { resolving[sender.name] = nil }
    func netServiceDidResolveAddress(_ sender: NetService) {
        defer { resolving[sender.name] = nil }
        guard resolving[sender.name] === sender, PocketNet.isServicePort(sender.port),
              let member = PocketGroup.shared.match(sender.name) else { return }
        let endpoints = (sender.addresses ?? []).compactMap { data -> String? in
            data.withUnsafeBytes { buffer in
                guard let address = buffer.bindMemory(to: sockaddr.self).first else { return nil }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard address.sa_len <= data.count, let base = buffer.baseAddress,
                      getnameinfo(base.assumingMemoryBound(to: sockaddr.self), socklen_t(address.sa_len), &host,
                                  socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
                let ip = String(cString: host).components(separatedBy: "%").first ?? ""
                guard PocketNet.classify(ip) == .lan else { return nil }
                return PocketNet.formatEndpoint(host: ip, port: sender.port)
            }
        }
        guard !endpoints.isEmpty else { return }
        _ = PocketGroup.shared.discovered(member, routes: endpoints)
        update?(member)
    }
}

// Registration uses the device certificate. Forwarded bytes carry an independent pinned TLS session.
@MainActor private final class SyncRelay {
    private let host: String
    private let identity: sec_identity_t
    private let target: NWEndpoint
    private var sockets: [ObjectIdentifier: NWConnection] = [:]
    private var running = false

    init(host: String, identity: sec_identity_t, target: NWEndpoint) {
        self.host = host
        self.identity = identity
        self.target = target
    }

    func start() {
        running = true
        listen()
        for slot in 1...4 { retry(after: slot) }
    }

    func stop() {
        running = false
        sockets.values.forEach { $0.cancel() }
        sockets.removeAll()
    }

    private func retry(after seconds: Int) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.listen()
        }
    }

    private func listen() {
        guard running else { return }
        guard sockets.count < 32 else { retry(after: 2); return }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        if !PocketNet.cellular { parameters.prohibitedInterfaceTypes = [.cellular] }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: .https, using: parameters)
        let key = ObjectIdentifier(connection)
        sockets[key] = connection
        connection.start(queue: .main)
        let deadline = Task { [weak connection] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { connection?.cancel() }
        }
        Task { [weak self] in
            defer { deadline.cancel() }
            do {
                let size = try await Self.read(connection, count: 1)[0]
                guard (1...45).contains(size) else { throw PocketError("中继响应无效") }
                _ = try await Self.read(connection, count: Int(size))
                let start = try await Self.read(connection, count: 1)
                guard start.first == 1, let self, running else { throw PocketError("中继连接已结束") }
                let local = NWConnection(to: target, using: .tcp)
                sockets[ObjectIdentifier(local)] = local
                local.start(queue: .main)
                listen()
                forward(connection, local)
                forward(local, connection)
            } catch {
                connection.cancel()
                self?.sockets.removeValue(forKey: key)
                self?.retry(after: 3)
            }
        }
    }

    private static func read(_ connection: NWConnection, count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                if let data, data.count == count { continuation.resume(returning: data) }
                else { continuation.resume(throwing: URLError(.networkConnectionLost)) }
            }
        }
    }

    private func forward(_ source: NWConnection, _ destination: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, failure in
            guard let data, !data.isEmpty, failure == nil else {
                Task { @MainActor [weak self] in self?.close(source, destination) }
                return
            }
            destination.send(content: data, completion: .contentProcessed { [weak self] error in
                Task { @MainActor [weak self] in
                    if done || error != nil { self?.close(source, destination) }
                    else { self?.forward(source, destination) }
                }
            })
        }
    }

    private func close(_ a: NWConnection, _ b: NWConnection) {
        for connection in [a, b] {
            sockets.removeValue(forKey: ObjectIdentifier(connection))
            connection.cancel()
        }
    }
}
