import Foundation

nonisolated struct PresentationKeyframe: Equatable {
    let timeMs: Double
    let value: Double
}

nonisolated struct PresentationTrack: Equatable {
    enum Property: String {
        case x, y, scale, breath, squashX, squashY
    }
    enum Mode: String {
        case loop, once, hold
    }
    enum Priority: String, Comparable {
        case base, expression, action, presentation
        private var rank: Int {
            switch self {
            case .base: 0
            case .expression: 1
            case .action: 2
            case .presentation: 3
            }
        }
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
    }

    let id: String
    let property: Property
    let priority: Priority
    let mode: Mode
    let linear: Bool
    let durationMs: Double
    let keyframes: [PresentationKeyframe]

    func sample(elapsedMs: Double) -> Double? {
        guard durationMs > 0, !keyframes.isEmpty else { return nil }
        let t: Double
        switch mode {
        case .loop:
            t = elapsedMs.truncatingRemainder(dividingBy: durationMs)
        case .once:
            if elapsedMs >= durationMs { return nil }
            t = max(0, elapsedMs)
        case .hold:
            t = min(durationMs, max(0, elapsedMs))
        }
        if t <= keyframes[0].timeMs { return keyframes[0].value }
        for i in 1..<keyframes.count {
            let prev = keyframes[i - 1]
            let curr = keyframes[i]
            if t <= curr.timeMs {
                if !linear || curr.timeMs <= prev.timeMs { return prev.value }
                let ratio = (t - prev.timeMs) / (curr.timeMs - prev.timeMs)
                return prev.value + (curr.value - prev.value) * ratio
            }
        }
        return keyframes.last?.value
    }
}

nonisolated struct TrackTransformSample: Equatable {
    var x: Double = 0
    var y: Double = 0
    var scale: Double = 1
    var breath: Double? = nil
    var squashX: Double = 1
    var squashY: Double = 1
}

nonisolated struct TrackRuntimeEntry: Equatable {
    let track: PresentationTrack
    let startedAt: Date
}

nonisolated struct Player {
    private var generation = ""
    private var sequence = 0
    private var base = 0
    private(set) var frame: JSON = [:]
    private(set) var started = Date()
    private(set) var tracks: [TrackRuntimeEntry] = []

    static func decodeTracks(_ raw: Any?) -> [PresentationTrack] {
        guard let rows = raw as? [JSON] else { return [] }
        var decoded: [PresentationTrack] = []
        for (idx, row) in rows.enumerated() {
            guard let prop = PresentationTrack.Property(rawValue: row.string("property")),
                let mode = PresentationTrack.Mode(rawValue: row.string("mode").isEmpty ? "hold" : row.string("mode"))
            else { continue }
            let priority = PresentationTrack.Priority(rawValue: row.string("priority")) ?? .base
            let duration = row.number("durationMs", row.number("duration"))
            guard duration > 0 else { continue }
            let rawKeys = row.rows("keyframes")
            var keys: [PresentationKeyframe] = []
            var lastTime = -1.0
            var valid = !rawKeys.isEmpty
            for k in rawKeys {
                let t = k.number("timeMs", k.number("time", -1))
                let v = k.number("value")
                guard t >= 0, t <= duration, t > lastTime, v.isFinite else {
                    valid = false
                    break
                }
                lastTime = t
                keys.append(PresentationKeyframe(timeMs: t, value: v))
            }
            guard valid else { continue }
            let id = row.string("id").isEmpty ? "\(prop.rawValue)-\(idx)" : row.string("id")
            let linear = row.string("interpolation") != "step"
            decoded.append(
                PresentationTrack(
                    id: id, property: prop, priority: priority, mode: mode,
                    linear: linear, durationMs: duration, keyframes: keys))
        }
        return decoded.sorted { $0.priority < $1.priority }
    }

    private mutating func updateTracks(_ raw: Any?, now: Date) {
        let next = Self.decodeTracks(raw)
        let old = Dictionary(uniqueKeysWithValues: tracks.map { ($0.track.id, $0) })
        tracks = next.map { item in
            if let existing = old[item.id], existing.track == item {
                return existing
            }
            return TrackRuntimeEntry(track: item, startedAt: now)
        }
    }

    func sampleTracks(at date: Date) -> TrackTransformSample {
        var result = TrackTransformSample()
        for entry in tracks {
            let elapsed = max(0, date.timeIntervalSince(entry.startedAt) * 1000)
            guard let val = entry.track.sample(elapsedMs: elapsed) else { continue }
            switch entry.track.property {
            case .x: result.x = val
            case .y: result.y = val
            case .scale: result.scale = max(0.1, val)
            case .breath: result.breath = val
            case .squashX: result.squashX = 1.0 - min(0.9, max(0.0, val))
            case .squashY: result.squashY = 1.0 - min(0.9, max(0.0, val))
            }
        }
        return result
    }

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
            let now = Date()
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
                updateTracks(payload["tracks"], now: now)
                started = now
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
                updateTracks(ir["tracks"], now: now)
                started = now
            }
            generation = source
            sequence = next
        }
    }
}
