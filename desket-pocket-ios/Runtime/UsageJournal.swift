import Foundation

nonisolated struct UsageRecord: Identifiable, Sendable {
    let id: String
    let time: Int64
    let durationMs: Int64
    let provider: String
    let model: String
    let character: String
    let feature: String
    let status: String
    let inputLength: Int
    let outputLength: Int
    let input: Int64?
    let output: Int64?
    let total: Int64?
    let cachedInput: Int64?
    let contextChars: [String: Int]?
    let firstTextMs: Int64?
    let contextReadyMs: Int64?

    var featureLabel: String {
        switch feature {
        case "chat.send": "对话"
        case "memory.extract", "memory.remember": "记忆整理"
        case "title": "标题总结"
        case "suggest": "回复推荐"
        case "complete": "输入补全"
        case "care": "主动关心"
        case "model.test": "连接测试"
        case "group": "多人聊天"
        default: feature.isEmpty ? "请求" : feature
        }
    }

    var statusLabel: String {
        switch status {
        case "success": "成功"
        case "cancelled": "已取消"
        default: "失败"
        }
    }

    static func make(
        time: Int64,
        durationMs: Int64,
        provider: String,
        character: String,
        feature: String,
        status: String,
        body: JSON,
        response: JSON?,
        contextChars: JSON? = nil
    ) -> JSON {
        func codePoints(_ value: Any?) -> Int {
            switch value {
            case let s as String:
                return s.unicodeScalars.count
            case let arr as [Any]:
                return arr.reduce(0) { $0 + codePoints($1) }
            case let dict as JSON:
                return codePoints(dict["content"] ?? dict["text"] ?? dict["message"])
            default:
                return 0
            }
        }
        let usage = response?["usage"] as? JSON
        func tokenCount(_ key: String) -> Int64? {
            guard let num = usage?[key] as? NSNumber else { return nil }
            let val = num.int64Value
            return val >= 0 ? val : nil
        }
        let inputTokens = tokenCount("prompt_tokens") ?? tokenCount("input_tokens")
        let outputTokens = tokenCount("completion_tokens") ?? tokenCount("output_tokens")
        let totalTokens: Int64? = tokenCount("total_tokens")
            ?? ((inputTokens != nil && outputTokens != nil) ? (inputTokens! + outputTokens!) : nil)

        var row: JSON = [
            "time": time,
            "durationMs": max(0, durationMs),
            "provider": provider,
            "model": body.string("model"),
            "character": character,
            "feature": feature,
            "status": status,
            "inputLength": codePoints(body["messages"]),
            "outputLength": codePoints(response?["choices"]),
        ]
        let details = usage?["prompt_tokens_details"] as? JSON
        if let cached = tokenCount("prompt_cache_hit_tokens") ?? (details?["cached_tokens"] as? NSNumber)?.int64Value, cached >= 0 {
            row["cachedInput"] = cached
        }
        if let contextChars {
            var counts = [String: Int]()
            for key in ["prefix", "history", "summary", "earlier", "memories", "worldbook", "evidence", "input", "state", "constraints"] {
                if let count = contextChars[key] as? Int, count >= 0 { counts[key] = count }
            }
            row["contextChars"] = counts
        }
        if let inputTokens { row["input"] = inputTokens }
        if let outputTokens { row["output"] = outputTokens }
        if let totalTokens { row["total"] = totalTokens }
        return row
    }

    init?(json: JSON, index: Int) {
        guard json["time"] != nil, !json.string("model").isEmpty else { return nil }
        time = Int64(json.number("time"))
        durationMs = Int64(json.number("durationMs"))
        provider = json.string("provider")
        model = json.string("model")
        character = json.string("character")
        feature = json.string("feature")
        status = json.string("status")
        inputLength = Int(json.number("inputLength"))
        outputLength = Int(json.number("outputLength"))
        input = (json["input"] as? NSNumber)?.int64Value
        output = (json["output"] as? NSNumber)?.int64Value
        total = (json["total"] as? NSNumber)?.int64Value
        cachedInput = (json["cachedInput"] as? NSNumber)?.int64Value
        contextChars = json["contextChars"] as? [String: Int]
        firstTextMs = (json["firstTextMs"] as? NSNumber)?.int64Value
        contextReadyMs = (json["contextReadyMs"] as? NSNumber)?.int64Value
        id = "\(time)-\(index)-\(model)"
    }
}

/// Persists strictly redacted model request metadata to `model-usage.jsonl`
/// with 2 MiB rotation (`.previous`) and a 500-entry in-memory fallback buffer.
nonisolated final class UsageJournal: @unchecked Sendable {
    private let lock = NSLock()
    private let directory: URL
    private let file: URL
    private let previous: URL
    private var pending: [Data] = []
    private static let maxFileBytes = 2 * 1024 * 1024

    static let shared = UsageJournal(
        directory: URL.applicationSupportDirectory.appendingPathComponent("Pocket", isDirectory: true))

    init(directory: URL) {
        self.directory = directory
        self.file = directory.appendingPathComponent("model-usage.jsonl")
        self.previous = directory.appendingPathComponent("model-usage.jsonl.previous")
    }

    func append(_ row: JSON) {
        guard var line = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        pending.append(line)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= Self.maxFileBytes {
                try? FileManager.default.removeItem(at: previous)
                try FileManager.default.moveItem(at: file, to: previous)
            }
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            for entry in pending { try handle.write(contentsOf: entry) }
            pending.removeAll(keepingCapacity: true)
        } catch {
            if pending.count > 500 { pending.removeFirst(pending.count - 500) }
        }
    }

    func read() -> (records: [UsageRecord], hasUnsaved: Bool) {
        lock.lock()
        let buffered = pending
        let sources = [previous, file]
        lock.unlock()

        var rawLines: [Data] = []
        for src in sources where FileManager.default.fileExists(atPath: src.path) {
            if let content = try? Data(contentsOf: src) {
                for slice in content.split(separator: 0x0A) where !slice.isEmpty {
                    rawLines.append(Data(slice))
                }
            }
        }
        for line in buffered {
            let trimmed = line.last == 0x0A ? line.dropLast() : line[...]
            if !trimmed.isEmpty { rawLines.append(Data(trimmed)) }
        }

        var result: [UsageRecord] = []
        result.reserveCapacity(rawLines.count)
        for (idx, data) in rawLines.enumerated() {
            if let obj = try? data.object(), let rec = UsageRecord(json: obj, index: idx) {
                result.append(rec)
            }
        }
        return (result.reversed(), !buffered.isEmpty)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        pending.removeAll()
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: previous)
    }
}
