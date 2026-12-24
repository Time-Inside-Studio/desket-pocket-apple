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
}

nonisolated struct ModelService: Codable, Sendable {
    var base = ""
    var model = ""
    var memory = ""
    var streaming = true
    var enabled = false
    var hasKey = false
    var providers: [ModelProvider] = []
    var activeProviderID = ""

    private enum CodingKeys: String, CodingKey {
        case base, model, memory, streaming, enabled, hasKey, providers, activeProviderID
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        base = try values.decodeIfPresent(String.self, forKey: .base) ?? ""
        model = try values.decodeIfPresent(String.self, forKey: .model) ?? ""
        memory = try values.decodeIfPresent(String.self, forKey: .memory) ?? ""
        streaming = try values.decodeIfPresent(Bool.self, forKey: .streaming) ?? true
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        hasKey = try values.decodeIfPresent(Bool.self, forKey: .hasKey) ?? false
        providers = try values.decodeIfPresent([ModelProvider].self, forKey: .providers) ?? []
        activeProviderID = try values.decodeIfPresent(String.self, forKey: .activeProviderID) ?? ""
    }

    private func normalized() -> Self {
        var next = self
        if next.providers.isEmpty && (!next.base.isEmpty || !next.model.isEmpty || next.hasKey) {
            let id = next.activeProviderID.isEmpty ? "legacy" : next.activeProviderID
            next.providers = [ModelProvider(id: id, name: "当前服务", base: next.base, model: next.model, memory: next.memory, enabled: next.enabled, hasKey: next.hasKey)]
            next.activeProviderID = id
        }
        if next.activeProviderID.isEmpty { next.activeProviderID = next.providers.first?.id ?? "" }
        if let row = next.providers.first(where: { $0.id == next.activeProviderID }) {
            next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        }
        return next
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "modelService") else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data))?.normalized() ?? Self()
    }

    var settings: JSON {
        var output: JSON = [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled, "streaming": streaming,
            "hasKey": hasKey,
        ]
        let current = normalized()
        if current.providers.count > 1 {
            output["activeProviderId"] = current.activeProviderID
            output["providers"] = current.providers.map { ["id": $0.id, "name": $0.name, "baseUrl": $0.base, "model": $0.model, "memoryModel": $0.memory, "enabled": $0.enabled, "hasKey": $0.hasKey] }
        }
        return output
    }

    var syncPayload: JSON {
        var output: JSON = [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled,
        ]
        let current = normalized()
        if current.providers.count > 1 {
            output["activeProviderId"] = current.activeProviderID
            output["providers"] = current.providers.map { ["id": $0.id, "name": $0.name, "baseUrl": $0.base, "model": $0.model, "memoryModel": $0.memory, "enabled": $0.enabled] }
        }
        return output
    }

    private func query(for id: String) -> JSON {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "desket.pocket.model",
            kSecAttrAccount as String: id == "legacy" ? "chat" : "chat.\(id)",
        ]
    }

    static func origin(of raw: String) throws -> (host: String, port: Int, url: URL) {
        guard raw.count <= 500, let url = URL(string: raw), url.scheme == "https",
            let host = url.host, !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw PocketError("请填写 HTTPS 服务地址") }
        return (host.lowercased(), url.port ?? 443, url)
    }

    private func endpoint(_ route: String = "chat/completions") throws -> (url: URL, provider: String) {
        let current = normalized()
        let info = try Self.origin(of: current.base)
        let provider = info.port == 443 ? info.host : "\(info.host):\(info.port)"
        let cleanBase = current.base.hasSuffix("/chat/completions")
            ? String(current.base.dropLast("/chat/completions".count)) : current.base
        guard let target = URL(string: cleanBase)?.appendingPathComponent(route) else {
            throw PocketError("请填写 HTTPS 服务地址")
        }
        return (target, provider)
    }

    func readStoredKey() throws -> String? {
        let current = normalized()
        guard current.hasKey else { return nil }
        var lookup = query(for: current.activeProviderID)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
            let item = try? data.object()
        else { throw PocketError("请重新保存服务密钥") }
        let savedBase = item.string("base")
        if savedBase != current.base {
            let oldOrigin = try? Self.origin(of: savedBase)
            let newOrigin = try? Self.origin(of: current.base)
            guard let oldOrigin, let newOrigin, oldOrigin.host == newOrigin.host, oldOrigin.port == newOrigin.port else {
                throw PocketError("请重新保存服务密钥")
            }
        }
        return item.string("key")
    }

    func saving(key: String, clear: Bool, providerID: String? = nil, providerName: String? = nil) throws -> Self {
        var next = normalized()
        let old = Self.load().normalized()
        next.base = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        next.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        next.memory = memory.trimmingCharacters(in: .whitespacesAndNewlines)
        next.enabled = enabled
        next.streaming = streaming
        guard next.base.count <= 500, next.model.count <= 500, next.memory.count <= 500 else {
            throw PocketError("模型配置格式无效")
        }
        if enabled || !next.base.isEmpty || !next.memory.isEmpty || !key.isEmpty { _ = try Self.origin(of: next.base) }
        guard !enabled || !next.model.isEmpty else { throw PocketError("请输入文字聊天模型") }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.contains(where: { $0.isNewline }), trimmedKey.count <= 4000 else {
            throw PocketError("密钥格式无效")
        }
        let selectedID = providerID ?? next.activeProviderID
        let id = selectedID.isEmpty ? UUID().uuidString : selectedID
        let oldProvider = next.providers.first(where: { $0.id == id })
        next.hasKey = oldProvider?.hasKey ?? false
        if let index = next.providers.firstIndex(where: { $0.id == id }) {
            next.providers[index] = ModelProvider(id: id, name: providerName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? providerName!.trimmingCharacters(in: .whitespacesAndNewlines) : next.providers[index].name, base: next.base, model: next.model, memory: next.memory, enabled: next.enabled, hasKey: next.hasKey)
        } else {
            next.providers.append(ModelProvider(id: id, name: providerName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? providerName!.trimmingCharacters(in: .whitespacesAndNewlines) : "模型服务", base: next.base, model: next.model, memory: next.memory, enabled: next.enabled, hasKey: next.hasKey))
        }
        next.activeProviderID = id
        if clear {
            let code = SecItemDelete(query(for: id) as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw PocketError("清除密钥失败") }
            next.hasKey = false
            if let index = next.providers.firstIndex(where: { $0.id == id }) { next.providers[index].hasKey = false }
        } else if !trimmedKey.isEmpty {
            let credential = try JSONEncoder().encode(["base": next.base, "key": trimmedKey])
            let fields: JSON = [
                kSecValueData as String: credential,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            var code = SecItemUpdate(query(for: id) as CFDictionary, fields as CFDictionary)
            if code == errSecItemNotFound {
                code = SecItemAdd(query(for: id).merging(fields) { _, b in b } as CFDictionary, nil)
            }
            guard code == errSecSuccess else { throw PocketError("保存密钥失败") }
            next.hasKey = true
            if let index = next.providers.firstIndex(where: { $0.id == id }) { next.providers[index].hasKey = true }
        } else if oldProvider?.hasKey == true && next.base != old.base {
            let oldOrigin = try? Self.origin(of: old.base)
            let newOrigin = try? Self.origin(of: next.base)
            guard let oldOrigin, let newOrigin, oldOrigin.host == newOrigin.host, oldOrigin.port == newOrigin.port else {
                throw PocketError("服务域名已变更，请重新输入或清除密钥")
            }
            next.hasKey = true
        }
        if let index = next.providers.firstIndex(where: { $0.id == id }) { next.providers[index].hasKey = next.hasKey }
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    func selectingProvider(_ id: String) throws -> Self {
        var next = normalized()
        guard let row = next.providers.first(where: { $0.id == id }) else { throw PocketError("模型服务不存在") }
        next.activeProviderID = row.id
        next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    func importingPortable(_ value: JSON) throws -> Self {
        guard let incoming = value["providers"] as? [JSON] else {
            var next = self
            next.base = value.string("baseUrl"); next.model = value.string("model"); next.memory = value.string("memoryModel"); next.enabled = value.flag("enabled")
            return try next.saving(key: "", clear: false)
        }
        guard !incoming.isEmpty else { throw PocketError("模型服务列表为空") }
        let local = normalized()
        var next = local
        var rows: [ModelProvider] = []
        for item in incoming {
            let base = item.string("baseUrl").trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !base.isEmpty { _ = try Self.origin(of: base) }
            let id = item.string("id").isEmpty ? UUID().uuidString : item.string("id")
            let match = local.providers.first(where: { $0.id == id }) ?? local.providers.first(where: { $0.base == base })
            rows.append(ModelProvider(id: match?.id ?? id, name: item.string("name").isEmpty ? "模型服务" : item.string("name"),
                base: base, model: item.string("model"), memory: item.string("memoryModel"), enabled: item.flag("enabled"), hasKey: match?.hasKey ?? false))
        }
        next.providers = rows
        let requestedActive = value.string("activeProviderId")
        let activeBase = incoming.first(where: { $0.string("id") == requestedActive })?.string("baseUrl") ?? ""
        next.activeProviderID = rows.first(where: { $0.id == requestedActive })?.id
            ?? rows.first(where: { !activeBase.isEmpty && $0.base == activeBase })?.id
            ?? rows.first(where: { $0.enabled })?.id ?? rows.first?.id ?? ""
        if let row = rows.first(where: { $0.id == next.activeProviderID }) {
            next.base = row.base; next.model = row.model; next.memory = row.memory; next.enabled = row.enabled; next.hasKey = row.hasKey
        }
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }

    func listModels() async throws -> [String] {
        let (url, _) = try endpoint("models")
        var request = URLRequest(url: url, timeoutInterval: 20)
        if let token = try readStoredKey() {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw PocketError(status == 401 ? "访问密钥无效或与当前模型服务不匹配，请重新保存密钥" : "模型服务返回 HTTP \(status)") }
        guard data.count <= 2 * 1024 * 1024 else { throw PocketError("模型列表响应过大") }
        let obj = try data.object()
        let rows = obj.rows("data")
        let ids = rows.prefix(500).map { $0.string("id") }.filter { !$0.isEmpty }
        return Array(Set(ids)).sorted()
    }

    func test(memory useMemory: Bool) async throws -> Int {
        let targetModel = useMemory ? memory : model
        guard !targetModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PocketError("请先保存用途配置")
        }
        let body: JSON = [
            "model": targetModel,
            "messages": [["role": "user", "content": "Reply with OK."]],
            "max_tokens": 16,
        ]
        let start = ContinuousClock.now
        let result = try await request(body, character: "", feature: "model.test") { _ in }
        guard result.rows("choices").first?["message"] != nil else { throw PocketError("服务响应缺少消息") }
        let elapsed = ContinuousClock.now - start
        return Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
    }

    func requestAssist(
        _ body: JSON, expectedBase: String, character: String, kind: String
    ) async throws -> JSON {
        let current = Self.load()
        guard current.enabled, current.base == expectedBase else { throw PocketError("模型设置已更新") }
        let timeout: TimeInterval = kind == "complete" ? 8 : 20
        return try await request(body, character: character, feature: kind, timeout: timeout) { _ in }
    }

    func request(
        _ rawBody: JSON,
        character: String = "",
        feature: String = "chat.send",
        timeout: TimeInterval = 30,
        delta: @escaping @MainActor (String) throws -> Void
    ) async throws -> JSON {
        var body = rawBody
        let isStream = body.flag("stream")
        if isStream && body["stream_options"] == nil {
            body["stream_options"] = ["include_usage": true]
        }
        let (url, provider) = try endpoint("chat/completions")
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let token = try readStoredKey() {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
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
            let record = UsageRecord.make(
                time: startedWall, durationMs: durationMs, provider: provider,
                character: character, feature: feature, status: status,
                body: body, response: finalResponse)
            UsageJournal.shared.append(record)
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw PocketError(status == 401 ? "访问密钥无效或与当前模型服务不匹配，请重新保存密钥" : "模型服务返回 HTTP \(status)") }
        let limit = PocketError("模型响应大小超限")
        guard isStream && response.mimeType?.lowercased() == "text/event-stream" else {
            var data = Data()
            for try await byte in stream {
                try Task.checkCancellation()
                guard data.count < 256_000 else { throw limit }
                data.append(byte)
            }
            let obj = try data.object()
            finalResponse = obj
            return obj
        }
        var decoder = ChatStream()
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
                try await delta(batch)
                batch = ""
                last = Date()
            }
            if decoder.done { break }
        }
        if !buffer.isEmpty { batch += try decoder.push(String(decoding: buffer, as: UTF8.self)) }
        batch += try decoder.push("")
        if !batch.isEmpty { try await delta(batch) }
        let obj = try decoder.result()
        finalResponse = obj
        return obj
    }
}
