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
    private var query: JSON {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "desket.pocket.model",
            kSecAttrAccount as String: "chat",
        ]
    }
    private func endpoint() throws -> URL {
        guard base.count <= 500, let url = URL(string: base), url.scheme == "https", !(url.host ?? "").isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { throw PocketError("请填写 HTTPS 服务地址") }
        return url.path.hasSuffix("/chat/completions") ? url : url.appendingPathComponent("chat/completions")
    }
    func saving(key: String, clear: Bool) throws -> Self {
        var next = self
        let old = Self.load()
        next.base = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        next.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        next.memory = memory.trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled || !next.base.isEmpty || !next.memory.isEmpty || !key.isEmpty { _ = try next.endpoint() }
        guard !enabled || !next.model.isEmpty else { throw PocketError("请输入文字聊天模型") }
        guard !key.contains(where: { $0.isNewline }), key.count <= 4000 else { throw PocketError("密钥格式无效") }
        if clear {
            let code = SecItemDelete(query as CFDictionary)
            guard code == errSecSuccess || code == errSecItemNotFound else { throw PocketError("清除密钥失败") }
            next.hasKey = false
        } else if !key.isEmpty {
            let credential = try JSONEncoder().encode(["base": next.base, "key": key])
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
            throw PocketError("服务地址已改变，请重新输入或清除原密钥")
        }
        UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: "modelService")
        return next
    }
    func request(_ body: JSON, delta: @escaping @MainActor (String) throws -> Void) async throws -> JSON {
        var request = URLRequest(url: try endpoint(), timeoutInterval: 30)
        if hasKey {
            var lookup = query
            lookup[kSecReturnData as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
                let item = try? data.object(), item.string("base") == base
            else { throw PocketError("请重新保存服务密钥") }
            request.setValue("Bearer " + item.string("key"), forHTTPHeaderField: "Authorization")
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(
            body.flag("stream") ? "text/event-stream, application/json" : "application/json",
            forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request, delegate: NoRedirect())
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else { throw PocketError("模型服务返回 HTTP \(status)") }
        let limit = PocketError("模型响应大小超限")
        guard response.mimeType == "text/event-stream" else {
            var data = Data()
            for try await byte in stream {
                guard data.count < 256_000 else { throw limit }
                data.append(byte)
            }
            return try data.object()
        }
        var decoder = ChatStream()
        var buffer = Data()
        var total = 0
        var batch = ""
        var last = Date.distantPast
        for try await byte in stream {
            total += 1
            guard total <= 8 * 1024 * 1024, buffer.count <= 256_000 else { throw limit }
            if byte != 10 {
                buffer.append(byte)
                continue
            }
            let line = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .newlines)
            buffer.removeAll(keepingCapacity: true)
            batch += try decoder.push(line)
            if !batch.isEmpty && Date().timeIntervalSince(last) >= 0.05 {
                try await delta(batch)
                batch = ""
                last = Date()
            }
            if decoder.done { break }
        }
        if !buffer.isEmpty { batch += try decoder.push(String(decoding: buffer, as: UTF8.self)) }
        batch += try decoder.push("")
        if !batch.isEmpty { try await delta(batch) }
        return try decoder.result()
    }
}
