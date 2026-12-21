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

nonisolated struct ModelService: Codable, Sendable {
    var base = ""
    var model = ""
    var memory = ""
    var streaming = true
    var enabled = false
    var hasKey = false

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "modelService") else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    var settings: JSON {
        [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled, "streaming": streaming,
            "hasKey": hasKey,
        ]
    }

    var syncPayload: JSON {
        [
            "baseUrl": base, "model": model, "memoryModel": memory, "enabled": enabled,
        ]
    }

    private var query: JSON {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "desket.pocket.model",
            kSecAttrAccount as String: "chat",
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
        let info = try Self.origin(of: base)
        let provider = info.port == 443 ? info.host : "\(info.host):\(info.port)"
        let cleanBase = base.hasSuffix("/chat/completions")
            ? String(base.dropLast("/chat/completions".count)) : base
        guard let target = URL(string: cleanBase)?.appendingPathComponent(route) else {
            throw PocketError("请填写 HTTPS 服务地址")
        }
        return (target, provider)
    }

    func readStoredKey() throws -> String? {
        guard hasKey else { return nil }
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
            let item = try? data.object()
        else { throw PocketError("请重新保存服务密钥") }
        let savedBase = item.string("base")
        if savedBase != base {
            let oldOrigin = try? Self.origin(of: savedBase)
            let newOrigin = try? Self.origin(of: base)
            guard let oldOrigin, let newOrigin, oldOrigin.host == newOrigin.host, oldOrigin.port == newOrigin.port else {
                throw PocketError("请重新保存服务密钥")
            }
        }
        return item.string("key")
    }

    func saving(key: String, clear: Bool) throws -> Self {
        var next = self
        let old = Self.load()
        next.base = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        next.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        next.memory = memory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next.base.count <= 500, next.model.count <= 500, next.memory.count <= 500 else {
            throw PocketError("模型配置格式无效")
        }
        if enabled || !next.base.isEmpty || !next.memory.isEmpty || !key.isEmpty { _ = try next.endpoint() }
        guard !enabled || !next.model.isEmpty else { throw PocketError("请输入文字聊天模型") }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.contains(where: { $0.isNewline }), trimmedKey.count <= 4000 else {
            throw PocketError("密钥格式无效")
        }
        if clear {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw PocketError("清除密钥失败") }
            next.hasKey = false
        } else if !trimmedKey.isEmpty {
            let credential = try JSONEncoder().encode(["base": next.base, "key": trimmedKey])
            let fields: JSON = [
                kSecValueData as String: credential,
                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            ]
            var code = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
            if code == errSecItemNotFound {
                code = SecItemAdd(query.merging(fields) { _, b in b } as CFDictionary, nil)
            }
            guard code == errSecSuccess else { throw PocketError("保存密钥失败") }
            next.hasKey = true
        } else if old.hasKey && next.base != old.base {
            let oldOrigin = try? Self.origin(of: old.base)
            let newOrigin = try? Self.origin(of: next.base)
            guard let oldOrigin, let newOrigin, oldOrigin.host == newOrigin.host, oldOrigin.port == newOrigin.port else {
                throw PocketError("服务域名已变更，请重新输入或清除密钥")
            }
            next.hasKey = true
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
        guard (200...299).contains(status) else { throw PocketError("模型服务返回 HTTP \(status)") }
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
        guard (200...299).contains(status) else { throw PocketError("模型服务返回 HTTP \(status)") }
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
