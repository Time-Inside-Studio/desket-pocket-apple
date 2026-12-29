import CryptoKit
import Foundation
import JavaScriptCore

typealias JSON = [String: Any]

nonisolated struct PocketError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

nonisolated extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func flag(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func number(_ key: String, _ fallback: Double = 0) -> Double { (self[key] as? NSNumber)?.doubleValue ?? fallback }
    func object(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
    func rows(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
}

nonisolated extension Data {
    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    var digest: String {
        let hash = SHA256.hash(data: self)
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in hash {
            bytes.append(Self.hexDigits[Int(byte >> 4)])
            bytes.append(Self.hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    func object() throws -> JSON {
        guard let obj = try JSONSerialization.jsonObject(with: self) as? JSON else { throw PocketError("资料格式无效") }
        return obj
    }
}

/// One context per running character. Only the two bundled scripts are evaluated.
/// JSON crosses the boundary as data, including all imported pack content.
nonisolated final class PocketCore: @unchecked Sendable {
    private static let embeddedCoreSHA256 = "04d766e31966f51891923e59a35d04b9bcaab2f283bd39aa4c581faa1a1357da"
    private static let embeddedAuthoritySHA256 = "1258483790765e74e8deee3621c54ae89e285a92d37736244c6d588f5e79aec0"
    private let context: JSContext
    private let invoke: JSValue
    private var serial = 0
    private var pending = false
    private var transcript: TranscriptStore?

    static func verifiedScript(_ resources: URL) throws -> String {
        let vendor = try Data(contentsOf: resources.appendingPathComponent("vendor.json")).object()
        let core = try Data(contentsOf: resources.appendingPathComponent("desket-core.js"))
        let authority = try Data(contentsOf: resources.appendingPathComponent("authority.json"))
        guard vendor.string("coreSha256") == Self.embeddedCoreSHA256,
              vendor.string("authoritySha256") == Self.embeddedAuthoritySHA256,
              authority.digest == Self.embeddedAuthoritySHA256,
              core.digest == Self.embeddedCoreSHA256 else {
            throw PocketError("Core 初始化或摘要校验失败")
        }
        return String(decoding: core, as: UTF8.self)
    }

    init(resources: URL) throws {
        guard let js = JSContext() else { throw PocketError("Core 初始化失败") }
        context = js
        let host = try String(contentsOf: resources.appendingPathComponent("pocket-host.js"), encoding: .utf8)
        for source in [try Self.verifiedScript(resources), host] {
            js.evaluateScript(source)
            if let exception = js.exception { throw PocketError(exception.toString()) }
        }
        // PocketHost drains its private timers on receive. Network requests return
        // a transport packet before waiting, so each step completes in microtasks.
        guard
            let function = js.evaluateScript(
                """
                ((method, json) => {
                    const result = {};
                    Promise.resolve(PocketHost[method](...JSON.parse(json))).then(
                        value => result.value = value, error => result.error = String(error));
                    return result;
                })
                """), js.exception == nil
        else { throw PocketError("无法加载 Pocket Host") }
        invoke = function
    }

    private func step(_ method: String, _ arguments: [Any]) throws -> String {
        let input = try JSONSerialization.data(withJSONObject: arguments)
        let result = invoke.call(withArguments: [method, String(decoding: input, as: UTF8.self)])
        if let exception = context.exception { throw PocketError(exception.toString()) }
        if let error = result?.forProperty("error"), !error.isUndefined { throw PocketError(error.toString()) }
        guard let value = result?.forProperty("value"), value.isString,
            let text = value.toString(), text.utf16.count <= 40_000_000
        else { throw PocketError("Core 回执缺失或过大") }
        return text
    }

    struct Reply {
        var view: JSON = [:]
        var events: [JSON] = []
        var save: JSON?
        var deliveryMs: Int?
        var transport: JSON?
        var contextChars: JSON?
    }

    private var wall: Int { Int(Date().timeIntervalSince1970 * 1000) }
    func start(_ params: JSON, file: URL, owner: String) throws -> Reply {
        let store = TranscriptStore(file: file, owner: owner)
        var input = params
        input["saved"] = try store.load()
        input["storage"] = "sqlite-v1"
        input["revision"] = store.revision
        transcript = store
        return try call("runtime.start", input)
    }

    func call(_ method: String, _ params: JSON = [:]) throws -> Reply {
        guard !pending else { throw PocketError("上一条消息仍在生成") }
        serial += 1
        try transcript?.retry()
        try transcript?.validateSync(method, params)
        var input = params
        if method == "backup.export", let transcript { input = ["records": try transcript.backupRecords()] }
        if method == "session.history", let transcript, let offset = params["offset"] as? Int, offset > 0 {
            input = try transcript.history(offset)
        }
        let clock = ["wall": wall, "mono": Int(ProcessInfo.processInfo.systemUptime * 1000), "revision": transcript?.revision ?? 0]
        let packet: JSON = ["id": serial, "method": method, "params": input]
        let reply = try decode(step("receive", [packet, clock]))
        if method == "backup.restore" { return try call("backup.committed") }
        return reply
    }

    func delta(_ text: String) throws -> String { try step("transportDelta", [text, wall]) }
    func finish(_ result: JSON) throws -> Reply { try decode(step("transportResult", [result, wall])) }

    private func decode(_ text: String) throws -> Reply {
        let result = try Data(text.utf8).object()
        if let delay = result["deliveryMs"] as? Int {
            pending = true
            return Reply(deliveryMs: delay)
        }
        if let request = result["transport"] as? JSON {
            pending = true
            return Reply(transport: request, contextChars: result.object("diagnostics")["contextChars"] as? JSON)
        }
        pending = false
        let packets = result.rows("packets")
        let responses = packets.filter { $0["id"] as? Int == serial }
        guard responses.count == 1, let response = responses.first else { throw PocketError("Core 回执不匹配") }
        if let error = response["error"] as? String { throw PocketError(error) }
        let events = packets.filter { $0.string("method") == "presentation.event" }.map { $0.object("params") }
        var view = response.object("result")
        let save = result["save"] as? JSON
        if let save { try transcript?.save(save) }
        transcript?.decorate(&view)
        return Reply(view: view, events: events, save: save)
    }
}
