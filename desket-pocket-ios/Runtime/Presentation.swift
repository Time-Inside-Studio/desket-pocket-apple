import Foundation

nonisolated struct Player {
    private var generation = ""
    private var sequence = 0
    private var base = 0
    private(set) var frame: JSON = [:]
    private(set) var started = Date()
    mutating func apply(_ events: [JSON], available: (String) -> Bool) throws {
        for event in events {
            let source = event.string("generation")
            let kind = event.string("kind")
            let next = Int(event.number("seq"))
            if source == generation && next <= sequence { continue }
            guard event.number("protocolVersion") == 1,
                kind == "describe" || kind == "resync" || (source == generation && next == sequence + 1)
            else {
                throw PocketError("立绘事件顺序异常")
            }
            let payload = event.object("payload")
            if kind == "plan" {
                guard payload.number("version") == 1, payload["baseSeq"] as? Int == base, !frame.isEmpty else {
                    throw PocketError("动画与立绘基准不一致")
                }
                var animation = payload.object("animation")
                if payload.flag("baseSegments") {
                    let previous = frame.object("nativeAnimation").object("expression")
                    var expression = animation.object("expression")
                    guard !previous.isEmpty, previous.string("id") == expression.string("id"),
                        previous.number("version") == expression.number("version")
                    else { throw PocketError("表情片段已失效") }
                    expression["segments"] = previous["segments"]
                    animation["expression"] = expression
                }
                frame["nativeAnimation"] = animation
                frame["mirror"] = payload["mirror"]
                frame["tracks"] = payload["tracks"]
                started = Date()
            } else if kind != "activity" {
                let ir = kind == "resync" ? payload.object("frame") : payload
                let pool = ir.rows("pool")
                guard ["describe", "resync", "state"].contains(kind), ir.number("version") == 1,
                    (1...4096).contains(ir.number("width")), (1...4096).contains(ir.number("height")),
                    let indices = ir["layers"] as? [Int], !indices.isEmpty,
                    indices.allSatisfy({ pool.indices.contains($0) && available(pool[$0].string("assetId")) })
                else { throw PocketError("无法读取立绘图层") }
                base = next
                frame = ir
                started = Date()
            }
            generation = source
            sequence = next
        }
    }
}
