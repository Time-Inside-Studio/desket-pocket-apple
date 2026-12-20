import Foundation

nonisolated struct ChatStream {
    private var payload = ""
    private var text = ""
    private var finish: String?
    private var usage: JSON?
    private(set) var done = false

    mutating func push(_ line: String) throws -> String {
        if line.hasPrefix("data:") {
            payload += String(line.dropFirst(5)) + "\n"
        }
        guard line.isEmpty, !payload.isEmpty else { return "" }
        defer { payload = "" }
        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
            done = true
            return ""
        }
        let packet = try Data(payload.utf8).object()
        guard packet["error"] == nil || packet["error"] is NSNull else { throw PocketError("模型服务中断了回复") }
        if let report = packet["usage"] as? JSON { usage = report }
        guard let choice = packet.rows("choices").first, choice.number("index") == 0 else { return "" }
        if let reason = choice["finish_reason"] as? String { finish = reason }
        let part = choice.object("delta").string("content")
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
