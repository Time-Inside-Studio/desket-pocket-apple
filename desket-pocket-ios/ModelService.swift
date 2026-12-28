import Foundation
import Security

nonisolated private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

nonisolated struct ModelProvider: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var base: String
    var model: String
    var memory: String
    var enabled: Bool
    var hasKey: Bool = false
    // Legacy credentials stay in the original local account after a portable id migration.
    var credentialID: String? = nil
    // Never exported in model snapshots. An empty version has never held a key.
    var keyVersion: String? = nil
    var wireProtocol: String? = nil
    var storedVersion: String { keyVersion ?? (hasKey ? "0" : "") }
    var portableID: String { id == "legacy" ? "legacy-" + Data(base.utf8).digest : id }
}

nonisolated struct ChatHTTPError: LocalizedError {
    let status: Int
    var errorDescription: String? { status == 401 ? "访问密钥无效或与当前模型服务不匹配，请重新保存密钥" : "模型服务返回 HTTP \(status)" }
}

nonisolated struct ModelService: Codable, Sendable {
    nonisolated struct SamplingParameter: Sendable {
        let name: String
        let range: ClosedRange<Double>
        let rangeLabel: String
        let tip: String
    }
    static let samplingParameters = [
        SamplingParameter(name: "temperature", range: 0...2, rangeLabel: "0–2", tip: "sampling_temperature"),
        SamplingParameter(name: "top_p", range: 0...1, rangeLabel: "0–1", tip: "sampling_top_p"),
        SamplingParameter(name: "top_k", range: 1...9007199254740991, rangeLabel: "1+", tip: "sampling_top_k"),
        SamplingParameter(name: "frequency_penalty", range: -2...2, rangeLabel: "−2–2", tip: "sampling_frequency"),
        SamplingParameter(name: "presence_penalty", range: -2...2, rangeLabel: "−2–2", tip: "sampling_presence"),
    ]
    static func validatedSampling(_ draft: [String: String]) throws -> [String: Double] {
        var result: [String: Double] = [:]
        for parameter in samplingParameters {
            let text = (draft[parameter.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            guard let value = Double(text), value.isFinite, parameter.range.contains(value),
                  parameter.name != "top_k" || value.rounded() == value else {
                throw PocketError(parameter.name + " 参数无效")
            }
            result[parameter.name] = value
        }
        return result
    }
    static let routes = ["chat": "chat/completions", "responses": "responses", "messages": "messages", "interactions": "interactions"]
    var wireProtocol = "chat"
    var base = ""
    var model = ""
    var memory = ""
    var streaming = true
    var enabled = false
    var hasKey = false
    var providers: [ModelProvider] = []
    var activeProviderID = ""
    var sampling: [String: Double]? = nil

    private enum CodingKeys: String, CodingKey {
        case base, model, memory, streaming, enabled, hasKey, providers, activeProviderID, wireProtocol, sampling
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        base = try values.decodeIfPresent(String.self, forKey: .base) ?? ""
        wireProtocol = try values.decodeIfPresent(String.self, forKey: .wireProtocol) ?? "chat"
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        memory = try values.decodeIfPresent(String.self, forKey: .memory) ?? ""
        streaming = try values.decodeIfPresent(Bool.self, forKey: .streaming) ?? true
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        hasKey = try values.decodeIfPresent(Bool.self, forKey: .hasKey) ?? false
        providers = try values.decodeIfPresent([ModelProvider].self, forKey: .providers) ?? []
        activeProviderID = try values.decodeIfPresent(String.self, forKey: .activeProviderID) ?? ""
        sampling = try values.decodeIfPresent([String: Double].self, forKey: .sampling)
    }

    private func normalized() -> Self {
        var next = self
        if next.providers.isEmpty && (!next.base.isEmpty || !next.model.isEmpty || next.hasKey) {
            let id = next.activeProviderID.isEmpty ? "legacy" : next.activeProviderID
            next.providers = [ModelProvider(id: id, name: "当前服务", base: next.base, model: next.model, memory: next.memory, enabled: next.enabled, hasKey: next.hasKey, wireProtocol: next.wireProtocol == "chat" ? nil : next.wireProtocol)]
            next.activeProviderID = id
        }
        if !next.providers.contains(where: { $0.id == next.activeProviderID }) { next.activeProviderID = next.providers.first?.id ?? "" }
        if let row = next.providers.first(where: { $0.id == next.activeProviderID }) {
            next.wireProtocol = row.wireProtocol ?? "chat"
            next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        }
        return next
    }

    static func load(defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: "modelService") else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data))?.normalized() ?? Self()
    }

    var settings: JSON {
        var output: JSON = [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled, "streaming": streaming,
            "hasKey": hasKey, "protocol": wireProtocol,
        ]
        let current = normalized()
        if current.providers.count > 1 {
            output["activeProviderId"] = current.activeProviderID
            output["providers"] = current.providers.map { ["id": $0.id, "name": $0.name, "baseUrl": $0.base, "model": $0.model, "memoryModel": $0.memory, "enabled": $0.enabled, "hasKey": $0.hasKey, "protocol": $0.wireProtocol ?? "chat"] }
        }
        return output
    }

    var syncPayload: JSON {
        var output: JSON = [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled,
        ]
        let current = normalized()
        let rows = current.providers.filter { !$0.base.isEmpty }
        if let active = rows.first(where: { $0.id == current.activeProviderID }) {
            output["activeProviderId"] = active.portableID
            output["providers"] = rows.map { row -> JSON in
                var item: JSON = ["id": row.portableID, "name": row.name, "baseUrl": row.base, "model": row.model, "memoryModel": row.memory, "enabled": row.enabled]
                item["protocol"] = row.wireProtocol
                return item
            }
        }
        return output
    }

    private func query(for id: String) -> JSON {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "desket.pocket.model",
            kSecAttrAccount as String: id == "legacy" ? "chat" : "chat.\(id)",
        ]
    }

    private static func normalizedBase(_ input: String) -> String {
        var address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        return address.isEmpty || address.contains("://") ? address : "http://" + address
    }

    private static func localModelHost(_ host: String) -> Bool {
        if host == "localhost" || host == "localhost." { return true }
        let ip = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !ip.contains("%") else { return false }
        switch PocketNet.classify(ip, allowLoopback: true) {
        case .lan, .loopback: return true
        case .tailscale: return PocketNet.ipv6Bytes(ip).map { ($0[0] & 0xfe) == 0xfc } ?? false
        default: return false
        }
    }

    static func origin(of raw: String) throws -> (scheme: String, host: String, port: Int) {
        guard raw.count <= 500, let url = URL(string: raw, encodingInvalidCharacters: false),
            let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
            url.port.map({ (1...65535).contains($0) }) ?? true
        else { throw PocketError("请填写有效的服务地址") }
        guard scheme == "https" || (scheme == "http" && localModelHost(host)) else {
            throw PocketError("公网模型服务须使用 HTTPS，本机和局域网 IP 地址可使用 HTTP")
        }
        return (scheme, host, url.port ?? (scheme == "http" ? 80 : 443))
    }

    private func endpoint(_ route: String? = nil) throws -> (url: URL, provider: String) {
        let current = normalized()
        let info = try Self.origin(of: current.base)
        let defaultPort = info.scheme == "http" ? 80 : 443
        let provider = info.port == defaultPort ? info.host : "\(info.host):\(info.port)"
        guard let path = Self.routes[wireProtocol] else { throw PocketError("接口类型无效") }
        let suffix = Self.routes.values.first { current.base.hasSuffix("/" + $0) }
        let cleanBase = suffix.map { String(current.base.dropLast($0.count + 1)) } ?? current.base
        guard let target = URL(string: cleanBase)?.appendingPathComponent(route ?? path) else {
            throw PocketError("请填写有效的服务地址")
        }
        return (target, provider)
    }

    func readStoredKey() throws -> String? {
        let current = normalized()
        guard current.hasKey else { return nil }
        let account = current.providers.first { $0.id == current.activeProviderID }?.credentialID ?? current.activeProviderID
        var lookup = query(for: account)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
            let item = try? data.object()
        else { throw PocketError("请重新保存服务密钥") }
        let savedBase = item.string("base")
        if savedBase != current.base {
            let oldOrigin = try? Self.origin(of: savedBase)
            let newOrigin = try? Self.origin(of: current.base)
            guard let oldOrigin, let newOrigin, oldOrigin == newOrigin else {
                throw PocketError("请重新保存服务密钥")
            }
        }
        return item.string("key")
    }

    func saving(key: String, clear: Bool, providerID: String? = nil, providerName: String? = nil, defaults: UserDefaults = .standard) throws -> Self {
        // Normalizing the typed fields here would synthesize a second, legacy provider.
        var next = self
        next.base = Self.normalizedBase(base)
        next.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        next.memory = memory.trimmingCharacters(in: .whitespacesAndNewlines)
        next.enabled = enabled
        next.streaming = streaming
        guard Self.routes[wireProtocol] != nil else { throw PocketError("接口类型无效") }
        guard next.base.count <= 500, next.model.count <= 500, next.memory.count <= 500 else {
            throw PocketError("模型配置格式无效")
        }
        if enabled || !next.base.isEmpty || !next.memory.isEmpty || !key.isEmpty { _ = try Self.origin(of: next.base) }
        guard !enabled || !next.model.isEmpty else { throw PocketError("请输入文字聊天模型") }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.contains(where: { $0.isNewline || $0.asciiValue == 0 }), trimmedKey.count <= 4000 else {
            throw PocketError("密钥格式无效")
        }
        let selectedID = providerID ?? next.activeProviderID
        let id = selectedID.isEmpty ? UUID().uuidString : selectedID
        let oldProvider = providers.first { $0.id == id }
        let account = oldProvider?.credentialID ?? id
        let name = providerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard name.count <= 80 else { throw PocketError("服务名称不能超过 80 个字符") }
        if providerID != nil && next.base.isEmpty { throw PocketError("请填写服务地址") }
        next.hasKey = oldProvider?.hasKey ?? false
        let row = ModelProvider(id: id, name: name.isEmpty ? oldProvider?.name ?? "模型服务" : name,
            base: next.base, model: next.model, memory: next.memory, enabled: next.enabled,
            hasKey: next.hasKey, credentialID: oldProvider?.credentialID,
            keyVersion: oldProvider?.base == next.base ? oldProvider?.keyVersion : nil,
            wireProtocol: wireProtocol == "chat" ? nil : wireProtocol)
        next.providers.removeAll { $0.base.isEmpty && !$0.hasKey && $0.id != id }
        if let index = next.providers.firstIndex(where: { $0.id == id }) { next.providers[index] = row }
        else { next.providers.append(row) }
        next.activeProviderID = id
        if clear || !trimmedKey.isEmpty {
            try next.storeCredential(account: account, trimmedKey: trimmedKey, clear: clear)
            next.hasKey = !clear
            let previous = Int64((oldProvider?.storedVersion ?? "").prefix(13)) ?? 0
            let millis = max(Int64(Date().timeIntervalSince1970 * 1000), previous + 1)
            if let index = next.providers.firstIndex(where: { $0.id == id }) {
                next.providers[index].keyVersion = String(millis) + "-" + UUID().uuidString.lowercased()
            }
        } else if let old = oldProvider, old.hasKey && next.base != old.base {
            let oldOrigin = try? Self.origin(of: old.base)
            let newOrigin = try? Self.origin(of: next.base)
            guard let oldOrigin, let newOrigin, oldOrigin == newOrigin else {
                throw PocketError("服务地址已变更，请重新输入或清除密钥")
            }
            next.hasKey = true
        }
        if let index = next.providers.firstIndex(where: { $0.id == id }) { next.providers[index].hasKey = next.hasKey }
        defaults.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    private func storeCredential(account: String, trimmedKey: String, clear: Bool) throws {
        if clear {
            let code = SecItemDelete(query(for: account) as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw PocketError("清除密钥失败") }
        } else if !trimmedKey.isEmpty {
            let credential = try JSONEncoder().encode(["base": base, "key": trimmedKey])
            let fields: JSON = [
                kSecValueData as String: credential,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            var code = SecItemUpdate(query(for: account) as CFDictionary, fields as CFDictionary)
            if code == errSecItemNotFound {
                code = SecItemAdd(query(for: account).merging(fields) { _, b in b } as CFDictionary, nil)
            }
            guard code == errSecSuccess else { throw PocketError("保存密钥失败") }
        }
    }

    mutating func exchangeKey(_ body: JSON, defaults: UserDefaults = .standard) throws -> JSON {
        let rows = providers.filter { !$0.base.isEmpty }
        if body.string("op") == "index" {
            return ["providers": rows.map { ["id": $0.portableID, "baseUrl": $0.base, "version": $0.storedVersion] }]
        }
        let matches = rows.filter { $0.portableID == body.string("id") && $0.base == body.string("baseUrl") }
        let version = body.string("version")
        guard matches.count == 1, let row = matches.first,
              version == "0" || version.range(of: "^[1-9][0-9]{12}-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", options: .regularExpression) != nil && version.utf8.count == 50
        else { throw PocketError("模型服务已更改") }
        _ = try Self.origin(of: row.base)
        var selected = self
        selected.activeProviderID = row.id
        selected = selected.normalized()
        if body.string("op") == "get", row.storedVersion == version {
            guard row.hasKey else { return ["clear": true] }
            guard let key = try selected.readStoredKey(), !key.isEmpty else { throw PocketError("本机密钥不可用") }
            return ["apiKey": key]
        }
        guard body.string("op") == "put", body["expected"] as? String == row.storedVersion, version > row.storedVersion,
              let index = providers.firstIndex(where: { $0.id == row.id }) else { throw PocketError("密钥版本已变化") }
        let clear = body.flag("clear"), key = body.string("apiKey")
        guard clear ? (body["apiKey"] == nil && version != "0") : (!key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            key.utf16.count <= 4000 && !key.contains(where: { $0.isNewline || $0.asciiValue == 0 })) else { throw PocketError("密钥格式无效") }
        try selected.storeCredential(account: row.credentialID ?? row.id, trimmedKey: key, clear: clear)
        providers[index].keyVersion = version
        providers[index].hasKey = !clear
        if activeProviderID == row.id { hasKey = !clear }
        defaults.set(try JSONEncoder().encode(self), forKey: "modelService")
        return ["state": "applied"]
    }

    func selectingProvider(_ id: String, defaults: UserDefaults = .standard) throws -> Self {
        var next = normalized()
        guard let row = next.providers.first(where: { $0.id == id }) else { throw PocketError("模型服务不存在") }
        next.activeProviderID = row.id
        next.wireProtocol = row.wireProtocol ?? "chat"
        next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        defaults.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    func importingPortable(_ value: JSON, defaults: UserDefaults = .standard) throws -> Self {
        guard let incoming = value["providers"] as? [JSON] else {
            var next = self
            next.wireProtocol = "chat"
            next.base = value.string("baseUrl"); next.model = value.string("model"); next.memory = value.string("memoryModel"); next.enabled = value.flag("enabled")
            return try next.saving(key: "", clear: false, defaults: defaults)
        }
        let local = normalized()
        var next = local
        var rows: [ModelProvider] = []
        var ids = Set<String>()
        var accounts = Set<String>()
        for item in incoming {
            let base = item.string("baseUrl").trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            _ = try Self.origin(of: base)
            let id = item.string("id")
            let kind = item["protocol"] == nil ? "chat" : item.string("protocol")
            guard Self.routes[kind] != nil else { throw PocketError("接口类型无效") }
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= 200, ids.insert(id).inserted, item.string("name").count <= 80,
                  item.string("model").count <= 500, item.string("memoryModel").count <= 500,
                  !item.flag("enabled") || !item.string("model").isEmpty else { throw PocketError("模型服务配置无效") }
            let match = local.providers.first { $0.portableID == id || $0.id == id }
            let account = match?.credentialID ?? match?.id ?? id
            guard accounts.insert(account).inserted else { throw PocketError("模型服务标识重复") }
            if let match, match.hasKey && match.base != base { throw PocketError("服务地址已变化，请先核对本机访问密钥") }
            rows.append(ModelProvider(id: id, name: item.string("name").isEmpty ? "模型服务" : item.string("name"),
                base: base, model: item.string("model"), memory: item.string("memoryModel"), enabled: item.flag("enabled"),
                hasKey: match?.hasKey ?? false, credentialID: account == id ? nil : account,
                keyVersion: match?.base == base ? match?.keyVersion : nil, wireProtocol: kind == "chat" ? nil : kind))
        }
        guard ids.contains(value.string("activeProviderId")) else { throw PocketError("当前模型服务不存在") }
        guard !local.providers.contains(where: { $0.hasKey && !ids.contains($0.portableID) && !ids.contains($0.id) }) else {
            throw PocketError("本机仍保存该服务的访问密钥，请先核对")
        }
        next.providers = rows
        next.activeProviderID = value.string("activeProviderId")
        if let row = rows.first(where: { $0.id == next.activeProviderID }) {
            next.wireProtocol = row.wireProtocol ?? "chat"
            guard row.base == value.string("baseUrl").trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                  row.model == value.string("model"), row.memory == value.string("memoryModel"),
                  row.enabled == value.flag("enabled") else { throw PocketError("当前模型服务配置不一致") }
            next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        }
        defaults.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    // A one-shot draft never writes preferences or changes the active service.
    func requestDraft(providerID: String, key: String, clear: Bool) throws -> (Self, String?) {
        var draft = self
        draft.base = Self.normalizedBase(base)
        _ = try Self.origin(of: draft.base)
        let saved = providers.first { $0.id == providerID }
        draft.providers = []
        draft.activeProviderID = providerID
        draft.hasKey = false
        let token = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count <= 4000, !token.contains(where: { $0.isNewline || $0.asciiValue == 0 }) else {
            throw PocketError("密钥格式无效")
        }
        if clear { return (draft, nil) }
        if !token.isEmpty { return (draft, token) }
        guard let saved, saved.hasKey else { return (draft, nil) }
        guard saved.base == draft.base else { throw PocketError("地址已变化，请重新输入访问密钥") }
        var current = self
        current.activeProviderID = saved.id
        return (draft, try current.readStoredKey())
    }

    private func authenticate(_ request: inout URLRequest, key: String?, generation: Bool) throws {
        let token = try key ?? readStoredKey()
        switch wireProtocol {
        case "messages":
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.setValue(token, forHTTPHeaderField: "x-api-key")
        case "interactions":
            if generation { request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision") }
            request.setValue(token, forHTTPHeaderField: "x-goog-api-key")
        default:
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        }
    }

    func modelListRequest(key: String?) throws -> URLRequest {
        let (url, _) = try endpoint("models")
        var request = URLRequest(url: url, timeoutInterval: 20)
        try authenticate(&request, key: key, generation: false)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    func listModels(key: String? = nil) async throws -> [String] {
        let request = try modelListRequest(key: key)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw PocketError(status == 401 ? "访问密钥无效或与当前模型服务不匹配，请重新保存密钥" : "模型服务返回 HTTP \(status)") }
        guard data.count <= 2 * 1024 * 1024 else { throw PocketError("模型列表响应过大") }
        let obj = try data.object()
        let gemini = wireProtocol == "interactions"
        let rows = obj.rows(gemini ? "models" : "data")
        let ids = rows.prefix(500).map { row in
            let id = row.string(gemini ? "name" : "id")
            return gemini && id.hasPrefix("models/") ? String(id.dropFirst(7)) : id
        }.filter { !$0.isEmpty }
        return Array(Set(ids)).sorted()
    }

    func test(memory useMemory: Bool, key: String? = nil) async throws -> Int {
        let targetModel = useMemory ? memory : model
        guard !targetModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PocketError("请先填写要测试的模型")
        }
        let body: JSON = [
            "model": targetModel,
            "messages": [["role": "user", "content": "Reply with OK."]],
            "max_tokens": 2048,
        ]
        let start = ContinuousClock.now
        let result = try await request(body, character: "", feature: "model.test", key: key) { _ in }
        guard let text = result.rows("choices").first?.object("message").string("content"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PocketError("服务响应缺少消息") }
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    func requestAssist(
        _ body: JSON, expectedBase: String, character: String, kind: String
    ) async throws -> JSON {
        let current = Self.load()
        guard current.enabled, current.base == expectedBase, current.wireProtocol == wireProtocol else { throw PocketError("模型设置已更新") }
        let timeout: TimeInterval = kind == "complete" ? 8 : 20
        return try await request(body, character: character, feature: kind, timeout: timeout) { _ in }
    }

    func request(
        _ rawBody: JSON,
        character: String = "",
        feature: String = "chat.send",
        timeout: TimeInterval = 30,
        key: String? = nil,
        delta: @escaping @MainActor (String) throws -> Void
    ) async throws -> JSON {
        try await requestWithDraft(rawBody, character: character, feature: feature, timeout: timeout, key: key) { text in
            try delta(text)
            return false
        }
    }

    func requestWithDraft(
        _ rawBody: JSON, character: String, feature: String, timeout: TimeInterval,
        contextChars: JSON? = nil, turnStart: TimeInterval? = nil, preparedMs: Int? = nil, key: String? = nil,
        delta: @escaping @MainActor (String) throws -> Bool
    ) async throws -> JSON {
        var firstTextMs: Int?
        var body = rawBody
        let isStream = body.flag("stream")
        let codec = wireProtocol == "chat" ? nil : try ModelCodec(wireProtocol)
        if let sampling, ["chat.send", "group", "care"].contains(feature) {
            if codec == nil {
                let host = URL(string: base)?.host?.lowercased()
                for (name, value) in sampling where name != "top_k" || host != "api.openai.com" {
                    body[name] = value
                }
            } else {
                body["sampling"] = sampling
            }
        }
        if let codec {
            body = try codec.call("encode", ["baseUrl": base, "body": body])
        } else if isStream && body["stream_options"] == nil {
            body["stream_options"] = ["include_usage": true]
        }
        let (url, provider) = try endpoint()
        var request = URLRequest(url: url, timeoutInterval: timeout)
        try authenticate(&request, key: key, generation: true)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(
            isStream ? "text/event-stream, application/json" : "application/json",
            forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let startedWall = Int64(Date().timeIntervalSince1970 * 1000)
        let startedClock = ContinuousClock.now
        var finalResponse: JSON?
        defer {
            let elapsed = ContinuousClock.now - startedClock
            let durationMs =
                Int64(elapsed.components.seconds) * 1000
                + Int64(elapsed.components.attoseconds / 1_000_000_000_000_000)
            let status: String
            if finalResponse != nil {
                status = "success"
            } else if Task.isCancelled {
                status = "cancelled"
            } else {
                status = "failed"
            }
            var record = UsageRecord.make(
                time: startedWall, durationMs: durationMs, provider: provider,
                character: character, feature: feature, status: status,
                body: rawBody, response: finalResponse, contextChars: contextChars)
            if let firstTextMs { record["firstTextMs"] = firstTextMs }
            if let preparedMs { record["contextReadyMs"] = preparedMs }
            UsageJournal.shared.append(record)
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw ChatHTTPError(status: status) }
        let limit = PocketError("模型响应大小超限")
        guard isStream && response.mimeType?.lowercased() == "text/event-stream" else {
            var data = Data()
            for try await byte in stream {
                try Task.checkCancellation()
                guard data.count < 256_000 else { throw limit }
                data.append(byte)
            }
            let packet = try data.object()
            let obj = try codec?.call("decode", packet) ?? packet
            finalResponse = obj
            return obj
        }
        var decoder = ChatStream(codec: codec)
        var buffer = Data()
        var total = 0
        var batch = ""
        var last = Date.distantPast
        for try await byte in stream {
            try Task.checkCancellation()
            total += 1
            guard total <= 2_000_000, buffer.count <= 256_000 else { throw limit }
            if byte != 10 {
                buffer.append(byte)
                continue
            }
            let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .newlines)
            buffer.removeAll(keepingCapacity: true)
            batch += try decoder.push(line)
            if !batch.isEmpty && (Date().timeIntervalSince(last) >= 0.05 || batch.count >= 8192) {
                if try await delta(batch), firstTextMs == nil, let turnStart {
                    firstTextMs = Int((ProcessInfo.processInfo.systemUptime - turnStart) * 1000)
                }
                batch = ""
                last = Date()
            }
            if decoder.done { break }
        }
        if !buffer.isEmpty { batch += try decoder.push(String(decoding: buffer, as: UTF8.self)) }
        batch += try decoder.push("")
        if !batch.isEmpty, try await delta(batch), firstTextMs == nil, let turnStart {
            firstTextMs = Int((ProcessInfo.processInfo.systemUptime - turnStart) * 1000)
        }
        let obj = try decoder.result()
        finalResponse = obj
        return obj
    }
}
