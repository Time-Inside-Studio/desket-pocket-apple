import Foundation

nonisolated struct ChatStream {
    private var payload = ""
    private var text = ""
    private var finish: String?
    private var usage: JSON?
    private(set) var done = false

    mutating func push(_ rawLine: String) throws -> String {
        let line = rawLine.hasPrefix("\u{FEFF}") ? String(rawLine.dropFirst()) : rawLine
        if line.hasPrefix("data:") {
            let body = line.dropFirst(5)
            let stripped = body.hasPrefix(" ") ? body.dropFirst() : body
            payload += String(stripped) + "\n"
        }
        guard line.isEmpty, !payload.isEmpty else { return "" }
        defer { payload = "" }
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" {
            done = true
            return ""
        }
        if trimmed.isEmpty { return "" }
        let packet = try Data(trimmed.utf8).object()
        guard packet["error"] == nil || packet["error"] is NSNull else { throw PocketError("模型服务中断了回复") }
        if let report = packet["usage"] as? JSON { usage = report }
        guard let choice = packet.rows("choices").first, choice.number("index") == 0 else { return "" }
        if let reason = choice["finish_reason"] as? String { finish = reason }
        let delta = choice.object("delta")
        guard delta["refusal"] == nil || delta["refusal"] is NSNull else { throw PocketError("模型未提供回复") }
        let part = delta.string("content")
        text += part
        guard text.utf8.count <= 256_000 else { throw PocketError("回复过长") }
        return part
    }
    func result() throws -> JSON {
        guard finish == "stop" || (finish == nil && done) else { throw PocketError("模型回复中断或达到输出上限") }
        var value: JSON = ["choices": [["message": ["content": text], "finish_reason": "stop"]]]
        value["usage"] = usage
        return value
    }
}
