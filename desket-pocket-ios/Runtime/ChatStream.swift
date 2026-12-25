import Foundation
import JavaScriptCore

// Each request owns its decoder. Only the verified script is shared across requests.
nonisolated final class ModelCodec {
    private let invoke: JSValue
    private static let bundled = Result { try PocketCore.verifiedScript(Bundle.main.bundleURL) }

    init(_ kind: String, resources: URL? = nil) throws {
        let source = try resources.map { try PocketCore.verifiedScript($0) } ?? Self.bundled.get()
        guard let js = JSContext() else { throw PocketError("无法初始化模型接口") }
        js.evaluateScript(source)
        guard js.exception == nil, let factory = js.evaluateScript("""
            (kind => {
                const codec = DesketCore.modelCodec(kind);
                return (method, json) => JSON.stringify(codec(method, JSON.parse(json)));
            })
            """), let function = factory.call(withArguments: [kind]), js.exception == nil
        else { throw PocketError("无法加载模型接口") }
        invoke = function
    }

    func call(_ method: String, _ input: JSON = [:]) throws -> JSON {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
        guard let raw = invoke.call(withArguments: [method, json])?.toString(),
              let result = try? Data(raw.utf8).object(), !result.flag("invalid")
        else { throw PocketError("模型回复中断或格式无效，请重新发送") }
        return result
    }
}

nonisolated struct ChatStream {
    private let codec: ModelCodec?
    init(codec: ModelCodec? = nil) { self.codec = codec }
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
        if let codec { return try codec.call("event", packet).string("delta") }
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
        if let codec { return try codec.call("finish") }
        guard finish == "stop" || (finish == nil && done) else { throw PocketError("模型回复中断或达到输出上限") }
        var choice: JSON = ["message": ["content": text]]
        choice["finish_reason"] = finish
        var value: JSON = ["choices": [choice]]
        value["usage"] = usage
        return value
    }
}
