import SwiftUI

/// Native zero-dependency SwiftUI Canvas renderer for `brand_intro.json` (Lottie v5.12.2 shape layers),
/// reproducing the Time Inside Studio brand intro with Desket Pocket lockup reveal,
/// shortened hold, upward curtain exit, and B1 icon flight to the top-left app bar.
struct BrandIntroOverlay: View {
    @Binding var targetIconRect: CGRect
    var onFlyingChanged: (Bool) -> Void = { _ in }
    let onComplete: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var startedAt = Date()
    @State private var phase: Phase = .playing
    @State private var exitStartedAt: Date?
    @State private var model: LottieDoc?
    @State private var sourceIconRect: CGRect = .zero
    @State private var flightStartRect: CGRect?
    @State private var flightEndRect: CGRect?

    private enum Phase {
        case playing, holding, exiting
    }

    private static let playEndFrame = 118.0
    private static let fps = 60.0
    private static let finalStaticFrame = 114.0
    private static let lockupRevealStartFrame = 84.0
    private static let lockupRevealEndFrame = 112.0
    private static let holdDurationMs = 320
    private static let layerScale = 0.222814
    private static let sourceIconSize: CGFloat = 40
    private static let sourceCornerRadius: CGFloat = 12
    #if os(iOS)
        private static let targetCornerRadius: CGFloat = 9
    #else
        private static let targetCornerRadius: CGFloat = 7
    #endif

    var body: some View {
        GeometryReader { geo in
            let overlayOrigin = geo.frame(in: .global).origin
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { tick in
                let state = computeState(now: tick.date, height: geo.size.height)
                let lockupProgress = computeLockupProgress(frame: state.frame)
                let isFlyingIcon = phase == .exiting && flightStartRect != nil && flightEndRect != nil

                ZStack(alignment: .topLeading) {
                    ZStack {
                        Color.pocketBackground.ignoresSafeArea()
                        if let doc = model {
                            let renderedW = min(460.0, max(1.0, geo.size.width - 64.0))
                            let fitScale = renderedW / doc.width
                            let renderedH = doc.height * fitScale
                            VStack(spacing: 24) {
                                Canvas { ctx, size in
                                    ctx.translateBy(x: (size.width - renderedW) / 2, y: (size.height - renderedH) / 2)
                                    ctx.scaleBy(x: fitScale, y: fitScale)
                                    let visibleW = geo.size.width / fitScale
                                    let visibleH = geo.size.height / fitScale
                                    doc.draw(
                                        into: &ctx, frame: state.frame,
                                        ink: colorScheme == .dark ? .white : .black,
                                        visibleWidth: visibleW, visibleHeight: visibleH)
                                }
                                .frame(width: geo.size.width, height: renderedH)

                                HStack(spacing: 12) {
                                    Image("desket_icon")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: Self.sourceIconSize, height: Self.sourceIconSize)
                                        .clipShape(RoundedRectangle(cornerRadius: Self.sourceCornerRadius, style: .continuous))
                                        .opacity(isFlyingIcon ? 0 : 1)
                                        .onGeometryChange(for: CGRect.self) { proxy in
                                            proxy.frame(in: .global)
                                        } action: { rect in
                                            if phase != .exiting {
                                                sourceIconRect = rect
                                            }
                                        }
                                        .accessibilityHidden(true)

                                    Image("desket_pocket_wordmark")
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 20)
                                        .accessibilityLabel("Desket Pocket")
                                }
                                .opacity(lockupProgress)
                                .offset(y: (1 - lockupProgress) * 10)
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .offset(y: state.offsetY)
                    .opacity(state.alpha)

                    if isFlyingIcon, let fromGlobal = flightStartRect, let toGlobal = flightEndRect {
                        let p = state.exitProgress
                        let fromX = fromGlobal.midX - overlayOrigin.x
                        let fromY = fromGlobal.midY - overlayOrigin.y
                        let toX = toGlobal.midX - overlayOrigin.x
                        let toY = toGlobal.midY - overlayOrigin.y
                        let cx = fromX + (toX - fromX) * p
                        let cy = fromY + (toY - fromY) * p
                        let w = fromGlobal.width + (toGlobal.width - fromGlobal.width) * p
                        let h = fromGlobal.height + (toGlobal.height - fromGlobal.height) * p
                        let radius = Self.sourceCornerRadius + (Self.targetCornerRadius - Self.sourceCornerRadius) * p

                        Image("desket_icon")
                            .resizable()
                            .scaledToFit()
                            .frame(width: w, height: h)
                            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                            .position(x: cx, y: cy)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {} // Swallow taps cleanly during brand intro
        .onDisappear { onFlyingChanged(false) }
        .task {
            let parsed = await Task.detached(priority: .userInitiated) {
                Self.loadDocument()
            }.value
            model = parsed
            guard model != nil else {
                onComplete()
                return
            }
            if reducedMotion {
                phase = .holding
                try? await Task.sleep(for: .milliseconds(Self.holdDurationMs))
                phase = .exiting
                exitStartedAt = Date()
                try? await Task.sleep(for: .milliseconds(200))
                onComplete()
            } else {
                startedAt = Date()
                phase = .playing
                let playMs = Int((Self.playEndFrame / Self.fps) * 1000.0)
                try? await Task.sleep(for: .milliseconds(playMs))
                phase = .holding
                try? await Task.sleep(for: .milliseconds(Self.holdDurationMs))
                if !sourceIconRect.isEmpty && !targetIconRect.isEmpty {
                    flightStartRect = sourceIconRect
                    flightEndRect = targetIconRect
                    onFlyingChanged(true)
                }
                phase = .exiting
                exitStartedAt = Date()
                try? await Task.sleep(for: .milliseconds(920))
                onFlyingChanged(false)
                onComplete()
            }
        }
    }

    nonisolated private static func loadDocument() -> LottieDoc? {
        guard let url = Bundle.main.url(forResource: "brand_intro", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let obj = try? data.object()
        else { return nil }
        return LottieDoc(json: obj)
    }

    private func computeLockupProgress(frame: Double) -> Double {
        if reducedMotion || phase != .playing { return 1 }
        if frame <= Self.lockupRevealStartFrame { return 0 }
        if frame >= Self.lockupRevealEndFrame { return 1 }
        let t = (frame - Self.lockupRevealStartFrame) / (Self.lockupRevealEndFrame - Self.lockupRevealStartFrame)
        return LottieEasing.cubicBezier(t: t, x1: 0.22, y1: 1.0, x2: 0.36, y2: 1.0)
    }

    private func computeState(now: Date, height: CGFloat) -> (frame: Double, offsetY: CGFloat, alpha: Double, exitProgress: Double) {
        switch phase {
        case .playing:
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            let frame = min(Self.playEndFrame, elapsed * Self.fps)
            return (frame, 0, 1, 0)
        case .holding:
            return (reducedMotion ? Self.finalStaticFrame : Self.playEndFrame, 0, 1, 0)
        case .exiting:
            let duration = reducedMotion ? 0.18 : 0.90
            let raw = min(1.0, max(0.0, now.timeIntervalSince(exitStartedAt ?? now) / duration))
            let p = LottieEasing.cubicBezier(t: raw, x1: 0.76, y1: 0.0, x2: 0.24, y2: 1.0)
            let alpha: Double = p <= 0.28
                ? (1.0 - 0.04 * (p / 0.28))
                : max(0.0, 0.96 * (1.0 - (p - 0.28) / 0.72))
            return (reducedMotion ? Self.finalStaticFrame : Self.playEndFrame, -height * 1.05 * p, alpha, p)
        }
    }
}

// MARK: - Pre-Parsed Lottie Shape-Layer Engine

nonisolated private enum LottieEasing {
    static func cubicBezier(t: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double {
        let clamped = min(1, max(0, t))
        if clamped == 0 || clamped == 1 { return clamped }
        var lo = 0.0
        var hi = 1.0
        var u = clamped
        for _ in 0..<10 {
            let x = sample(u, p1: x1, p2: x2)
            if abs(x - clamped) < 1e-4 { break }
            if x < clamped { lo = u } else { hi = u }
            u = (lo + hi) * 0.5
        }
        return sample(u, p1: y1, p2: y2)
    }

    private static func sample(_ u: Double, p1: Double, p2: Double) -> Double {
        let inv = 1 - u
        return 3 * inv * inv * u * p1 + 3 * inv * u * u * p2 + u * u * u
    }
}

nonisolated private struct LottieKeyframe<Value> {
    let time: Double
    let start: Value
    let end: Value
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    func progress(frame: Double, nextTime: Double) -> Double {
        guard nextTime > time else { return 0 }
        let raw = min(1, max(0, (frame - time) / (nextTime - time)))
        return LottieEasing.cubicBezier(t: raw, x1: x1, y1: y1, x2: x2, y2: y2)
    }
}

nonisolated private enum LottieScalarProp {
    case constant(Double)
    case animated([LottieKeyframe<Double>])

    init(_ prop: JSON, fallback: Double) {
        if prop.number("a") == 0 {
            self = .constant(Self.scalarOrFirst(prop["k"], fallback: fallback))
            return
        }
        let rows = prop.rows("k")
        guard !rows.isEmpty else {
            self = .constant(fallback)
            return
        }
        var keys: [LottieKeyframe<Double>] = []
        keys.reserveCapacity(rows.count)
        for i in 0..<rows.count {
            let k0 = rows[i]
            let s = Self.scalarOrFirst(k0["s"], fallback: fallback)
            let nextS = (i + 1 < rows.count) ? rows[i + 1]["s"] : nil
            let e = Self.scalarOrFirst(k0["e"] ?? nextS, fallback: s)
            let (x1, y1, x2, y2) = Self.easing(k0)
            keys.append(LottieKeyframe(time: k0.number("t"), start: s, end: e, x1: x1, y1: y1, x2: x2, y2: y2))
        }
        self = .animated(keys)
    }

    func value(at frame: Double) -> Double {
        switch self {
        case .constant(let v): return v
        case .animated(let keys):
            if frame <= keys[0].time { return keys[0].start }
            for i in 0..<(keys.count - 1) {
                let k0 = keys[i]
                let k1 = keys[i + 1]
                if frame < k1.time {
                    let p = k0.progress(frame: frame, nextTime: k1.time)
                    return k0.start + (k0.end - k0.start) * p
                }
            }
            return keys.last?.start ?? 0
        }
    }

    static func scalarOrFirst(_ raw: Any?, fallback: Double) -> Double {
        if let num = raw as? NSNumber { return num.doubleValue }
        if let arr = raw as? [NSNumber], let first = arr.first { return first.doubleValue }
        return fallback
    }

    static func easing(_ keyframe: JSON) -> (Double, Double, Double, Double) {
        let oObj = keyframe.object("o")
        let iObj = keyframe.object("i")
        return (
            scalarOrFirst(oObj["x"], fallback: 0.33),
            scalarOrFirst(oObj["y"], fallback: 0.0),
            scalarOrFirst(iObj["x"], fallback: 0.67),
            scalarOrFirst(iObj["y"], fallback: 1.0)
        )
    }
}

nonisolated private enum LottiePointProp {
    case constant(CGPoint)
    case animated([LottieKeyframe<CGPoint>])

    init(_ prop: JSON, fallback: CGPoint = .zero) {
        if prop.number("a") == 0 {
            self = .constant(Self.vec2(prop["k"], fallback: fallback))
            return
        }
        let rows = prop.rows("k")
        guard !rows.isEmpty else {
            self = .constant(fallback)
            return
        }
        var keys: [LottieKeyframe<CGPoint>] = []
        keys.reserveCapacity(rows.count)
        for i in 0..<rows.count {
            let k0 = rows[i]
            let s = Self.vec2(k0["s"], fallback: fallback)
            let nextS = (i + 1 < rows.count) ? rows[i + 1]["s"] : nil
            let e = Self.vec2(k0["e"] ?? nextS, fallback: s)
            let (x1, y1, x2, y2) = LottieScalarProp.easing(k0)
            keys.append(LottieKeyframe(time: k0.number("t"), start: s, end: e, x1: x1, y1: y1, x2: x2, y2: y2))
        }
        self = .animated(keys)
    }

    func value(at frame: Double, overrideStartX: Double? = nil) -> CGPoint {
        switch self {
        case .constant(let v): return v
        case .animated(let keys):
            if frame <= keys[0].time {
                var v = keys[0].start
                if let ox = overrideStartX { v.x = ox }
                return v
            }
            for i in 0..<(keys.count - 1) {
                let k0 = keys[i]
                let k1 = keys[i + 1]
                if frame < k1.time {
                    var s = k0.start
                    if i == 0, let ox = overrideStartX { s.x = ox }
                    let p = k0.progress(frame: frame, nextTime: k1.time)
                    return CGPoint(x: s.x + (k0.end.x - s.x) * p, y: s.y + (k0.end.y - s.y) * p)
                }
            }
            return keys.last?.start ?? .zero
        }
    }

    static func vec2(_ raw: Any?, fallback: CGPoint = .zero) -> CGPoint {
        guard let arr = raw as? [NSNumber], arr.count >= 2 else { return fallback }
        return CGPoint(x: arr[0].doubleValue, y: arr[1].doubleValue)
    }
}

nonisolated private struct LottieShapeData {
    let vertices: [CGPoint]
    let ins: [CGPoint]
    let outs: [CGPoint]
    let closed: Bool

    init?(_ shape: JSON) {
        guard let rawVerts = shape["v"] as? [[NSNumber]], !rawVerts.isEmpty else { return nil }
        let rawIns = shape["i"] as? [[NSNumber]] ?? []
        let rawOuts = shape["o"] as? [[NSNumber]] ?? []
        vertices = rawVerts.map(Self.pt)
        ins = rawIns.map(Self.pt)
        outs = rawOuts.map(Self.pt)
        closed = shape.flag("c")
    }

    private static func pt(_ arr: [NSNumber]) -> CGPoint {
        guard arr.count >= 2 else { return .zero }
        return CGPoint(x: arr[0].doubleValue, y: arr[1].doubleValue)
    }

    func path(offset: CGPoint = .zero) -> Path {
        var p = Path()
        let v0 = vertices[0]
        p.move(to: CGPoint(x: v0.x + offset.x, y: v0.y + offset.y))
        let count = vertices.count
        let segs = closed ? count : count - 1
        for i in 0..<segs {
            let j = (i + 1) % count
            let a = vertices[i]
            let b = vertices[j]
            let o = i < outs.count ? outs[i] : .zero
            let inp = j < ins.count ? ins[j] : .zero
            let dst = CGPoint(x: b.x + offset.x, y: b.y + offset.y)
            if o == .zero && inp == .zero {
                p.addLine(to: dst)
            } else {
                p.addCurve(
                    to: dst,
                    control1: CGPoint(x: a.x + o.x + offset.x, y: a.y + o.y + offset.y),
                    control2: CGPoint(x: b.x + inp.x + offset.x, y: b.y + inp.y + offset.y))
            }
        }
        if closed { p.closeSubpath() }
        return p
    }

    func blendedPath(from start: LottieShapeData, progress: Double) -> Path {
        guard start.vertices.count == vertices.count else { return path() }
        var p = Path()
        let count = vertices.count
        let v0 = CGPoint(
            x: start.vertices[0].x + (vertices[0].x - start.vertices[0].x) * progress,
            y: start.vertices[0].y + (vertices[0].y - start.vertices[0].y) * progress)
        p.move(to: v0)
        let segs = closed ? count : count - 1
        for i in 0..<segs {
            let j = (i + 1) % count
            let ax = start.vertices[i].x + (vertices[i].x - start.vertices[i].x) * progress
            let ay = start.vertices[i].y + (vertices[i].y - start.vertices[i].y) * progress
            let bx = start.vertices[j].x + (vertices[j].x - start.vertices[j].x) * progress
            let by = start.vertices[j].y + (vertices[j].y - start.vertices[j].y) * progress
            let o = i < outs.count ? outs[i] : .zero
            let inp = j < ins.count ? ins[j] : .zero
            let dst = CGPoint(x: bx, y: by)
            if o == .zero && inp == .zero {
                p.addLine(to: dst)
            } else {
                p.addCurve(
                    to: dst,
                    control1: CGPoint(x: ax + o.x, y: ay + o.y),
                    control2: CGPoint(x: bx + inp.x, y: by + inp.y))
            }
        }
        if closed { p.closeSubpath() }
        return p
    }
}

nonisolated private enum LottieShapeItem {
    case staticPath(Path)
    case animatedShape([LottieKeyframe<LottieShapeData?>])
    case ellipse(pos: LottiePointProp, size: LottiePointProp)

    var isStatic: Bool {
        if case .staticPath = self { return true }
        return false
    }

    func path(frame: Double, startOffset: CGPoint?) -> Path? {
        switch self {
        case .staticPath(let p):
            return p
        case .animatedShape(let keys):
            guard !keys.isEmpty else { return nil }
            if frame <= keys[0].time {
                if let off = startOffset, let end = keys[0].end ?? keys.last?.start ?? nil {
                    return end.path(offset: off)
                }
                return keys[0].start?.path()
            }
            for i in 0..<(keys.count - 1) {
                let k0 = keys[i]
                let k1 = keys[i + 1]
                if frame < k1.time {
                    let p = k0.progress(frame: frame, nextTime: k1.time)
                    if i == 0, let off = startOffset, let end = k0.end {
                        return end.path(offset: CGPoint(x: off.x * (1 - p), y: off.y * (1 - p)))
                    }
                    if let s = k0.start, let e = k0.end {
                        return e.blendedPath(from: s, progress: p)
                    }
                    return k0.end?.path()
                }
            }
            return keys.last?.start?.path()
        case .ellipse(let posProp, let sizeProp):
            return Self.makeEllipse(pos: posProp.value(at: frame), size: sizeProp.value(at: frame))
        }
    }

    static func makeEllipse(pos: CGPoint, size: CGPoint) -> Path {
        let rx = size.x / 2
        let ry = size.y / 2
        let k = 0.5522847498
        var p = Path()
        p.move(to: CGPoint(x: pos.x, y: pos.y - ry))
        p.addCurve(
            to: CGPoint(x: pos.x + rx, y: pos.y),
            control1: CGPoint(x: pos.x + rx * k, y: pos.y - ry),
            control2: CGPoint(x: pos.x + rx, y: pos.y - ry * k))
        p.addCurve(
            to: CGPoint(x: pos.x, y: pos.y + ry),
            control1: CGPoint(x: pos.x + rx, y: pos.y + ry * k),
            control2: CGPoint(x: pos.x + rx * k, y: pos.y + ry))
        p.addCurve(
            to: CGPoint(x: pos.x - rx, y: pos.y),
            control1: CGPoint(x: pos.x - rx * k, y: pos.y + ry),
            control2: CGPoint(x: pos.x - rx, y: pos.y + ry * k))
        p.addCurve(
            to: CGPoint(x: pos.x, y: pos.y - ry),
            control1: CGPoint(x: pos.x - rx, y: pos.y - ry * k),
            control2: CGPoint(x: pos.x - rx * k, y: pos.y - ry))
        p.closeSubpath()
        return p
    }
}

nonisolated private struct LottieGroup {
    let items: [LottieShapeItem]
    let cachedFillPath: Path?
    let trimStart: LottieScalarProp?
    let trimEnd: LottieScalarProp?
    let hasFill: Bool
    let fillOpacity: LottieScalarProp
    let strokeWidth: LottieScalarProp?
    let strokeOpacity: LottieScalarProp
    let lineCap: CGLineCap
    let lineJoin: CGLineJoin

    init(_ group: JSON) {
        var parsedItems: [LottieShapeItem] = []
        var trimS: LottieScalarProp?
        var trimE: LottieScalarProp?
        var fill = false
        var fillO: LottieScalarProp = .constant(100)
        var strokeW: LottieScalarProp?
        var strokeO: LottieScalarProp = .constant(100)
        var cap: CGLineCap = .round
        var join: CGLineJoin = .miter

        for item in group.rows("it") {
            switch item.string("ty") {
            case "sh":
                let ks = item.object("ks")
                if ks.number("a") == 0 {
                    if let shape = LottieShapeData(ks.object("k")) {
                        parsedItems.append(.staticPath(shape.path()))
                    }
                } else {
                    let rows = ks.rows("k")
                    if !rows.isEmpty {
                        var keys: [LottieKeyframe<LottieShapeData?>] = []
                        keys.reserveCapacity(rows.count)
                        for i in 0..<rows.count {
                            let k0 = rows[i]
                            let nextS = (i + 1 < rows.count) ? rows[i + 1]["s"] : nil
                            let s = Self.shapeData(k0["s"])
                            let e = Self.shapeData(k0["e"] ?? nextS)
                            let (x1, y1, x2, y2) = LottieScalarProp.easing(k0)
                            keys.append(LottieKeyframe(time: k0.number("t"), start: s, end: e, x1: x1, y1: y1, x2: x2, y2: y2))
                        }
                        parsedItems.append(.animatedShape(keys))
                    }
                }
            case "el":
                let posProp = LottiePointProp(item.object("p"))
                let sizeProp = LottiePointProp(item.object("s"))
                if case .constant(let pos) = posProp, case .constant(let size) = sizeProp {
                    parsedItems.append(.staticPath(LottieShapeItem.makeEllipse(pos: pos, size: size)))
                } else {
                    parsedItems.append(.ellipse(pos: posProp, size: sizeProp))
                }
            case "tm":
                trimS = LottieScalarProp(item.object("s"), fallback: 0)
                trimE = LottieScalarProp(item.object("e"), fallback: 100)
            case "fl":
                fill = true
                fillO = LottieScalarProp(item.object("o"), fallback: 100)
            case "st":
                strokeW = LottieScalarProp(item.object("w"), fallback: 1)
                strokeO = LottieScalarProp(item.object("o"), fallback: 100)
                let lc = Int(item.number("lc", 2))
                cap = lc == 1 ? .butt : (lc == 3 ? .square : .round)
                let lj = Int(item.number("lj", 1))
                join = lj == 2 ? .round : (lj == 3 ? .bevel : .miter)
            default:
                break
            }
        }

        items = parsedItems
        trimStart = trimS
        trimEnd = trimE
        hasFill = fill
        fillOpacity = fillO
        strokeWidth = strokeW
        strokeOpacity = strokeO
        lineCap = cap
        lineJoin = join

        if fill && !parsedItems.isEmpty && parsedItems.allSatisfy(\.isStatic) {
            var merged = Path()
            for item in parsedItems {
                if case .staticPath(let p) = item { merged.addPath(p) }
            }
            cachedFillPath = merged
        } else {
            cachedFillPath = nil
        }
    }

    private static func shapeData(_ raw: Any?) -> LottieShapeData? {
        if let arr = raw as? [JSON], let first = arr.first { return LottieShapeData(first) }
        if let dict = raw as? JSON { return LottieShapeData(dict) }
        return nil
    }

    func draw(into ctx: inout GraphicsContext, frame: Double, ink: Color, startPathOffset: CGPoint?) {
        if let cachedFillPath {
            let fo = fillOpacity.value(at: frame) / 100.0
            ctx.fill(cachedFillPath, with: .color(ink.opacity(fo)), style: FillStyle(eoFill: true))
            if strokeWidth == nil { return }
        }

        var paths: [Path] = []
        paths.reserveCapacity(items.count)
        for item in items {
            if let p = item.path(frame: frame, startOffset: startPathOffset) {
                paths.append(p)
            }
        }

        if hasFill && cachedFillPath == nil {
            let fo = fillOpacity.value(at: frame) / 100.0
            var merged = Path()
            for p in paths { merged.addPath(p) }
            ctx.fill(merged, with: .color(ink.opacity(fo)), style: FillStyle(eoFill: true))
        }

        if let strokeWidthProp = strokeWidth {
            let sw = strokeWidthProp.value(at: frame)
            let so = strokeOpacity.value(at: frame) / 100.0
            let style = StrokeStyle(lineWidth: sw, lineCap: lineCap, lineJoin: lineJoin)
            let trimRange: (Double, Double)?
            if let trimStart, let trimEnd {
                let s = trimStart.value(at: frame) / 100.0
                let e = trimEnd.value(at: frame) / 100.0
                trimRange = (min(s, e), max(s, e))
            } else {
                trimRange = nil
            }
            for p in paths {
                let drawn: Path
                if let (from, to) = trimRange {
                    if to - from <= 0.0001 { continue }
                    drawn = p.trimmedPath(from: max(0, from), to: min(1, to))
                } else {
                    drawn = p
                }
                ctx.stroke(drawn, with: .color(ink.opacity(so)), style: style)
            }
        }
    }
}

nonisolated private enum PathOffsetKind {
    case none, shiH, shiV, linV
}

nonisolated private struct LottieLayer {
    let ind: Int
    let type: Int
    let parentID: Int?
    let isLinH: Bool
    let pathOffsetKind: PathOffsetKind
    let inPoint: Double
    let outPoint: Double
    let opacity: LottieScalarProp
    let rotation: LottieScalarProp
    let position: LottiePointProp
    let anchor: LottiePointProp
    let scale: LottiePointProp
    let groups: [LottieGroup]

    init(_ json: JSON) {
        ind = Int(json.number("ind"))
        type = Int(json.number("ty"))
        let name = json.string("nm")
        parentID = json["parent"] as? Int
        isLinH = name == "临-h"
        switch name {
        case "时-h": pathOffsetKind = .shiH
        case "时-v": pathOffsetKind = .shiV
        case "临-v": pathOffsetKind = .linV
        default: pathOffsetKind = .none
        }
        inPoint = json.number("ip")
        outPoint = json.number("op", 180)
        let ks = json.object("ks")
        opacity = LottieScalarProp(ks.object("o"), fallback: 100)
        rotation = LottieScalarProp(ks.object("r"), fallback: 0)
        position = LottiePointProp(ks.object("p"))
        anchor = LottiePointProp(ks.object("a"))
        scale = LottiePointProp(ks.object("s"), fallback: CGPoint(x: 100, y: 100))
        groups = json.rows("shapes").filter { $0.string("ty") == "gr" }.map(LottieGroup.init)
    }

    func transform(frame: Double, overrideStartX: Double? = nil) -> (matrix: CGAffineTransform, opacity: Double) {
        let o = opacity.value(at: frame) / 100.0
        let r = rotation.value(at: frame) * .pi / 180.0
        let p = position.value(at: frame, overrideStartX: overrideStartX)
        let a = anchor.value(at: frame)
        let sRaw = scale.value(at: frame)
        let sx = sRaw == .zero ? 1.0 : sRaw.x / 100.0
        let sy = sRaw == .zero ? 1.0 : sRaw.y / 100.0
        let m = CGAffineTransform(translationX: p.x, y: p.y)
            .rotated(by: r)
            .scaledBy(x: sx, y: sy)
            .translatedBy(x: -a.x, y: -a.y)
        return (m, max(0, min(1, o)))
    }
}

nonisolated private struct LottieDoc: @unchecked Sendable {
    let width: Double
    let height: Double
    let layers: [LottieLayer]
    let renderOrder: [(layerIndex: Int, chain: [Int])]

    init(json: JSON) {
        width = json.number("w", 1240)
        height = json.number("h", 400)
        let parsed = json.rows("layers").map(LottieLayer.init)
        layers = parsed
        let indexByID = Dictionary(uniqueKeysWithValues: parsed.enumerated().map { ($0.element.ind, $0.offset) })
        var order: [(Int, [Int])] = []
        for idx in parsed.indices.reversed() where parsed[idx].type == 4 {
            var chain: [Int] = [idx]
            var pid = parsed[idx].parentID
            while let parentID = pid, let parentIdx = indexByID[parentID] {
                chain.append(parentIdx)
                pid = parsed[parentIdx].parentID
            }
            chain.reverse()
            order.append((idx, chain))
        }
        renderOrder = order
    }

    func draw(into ctx: inout GraphicsContext, frame: Double, ink: Color, visibleWidth: Double, visibleHeight: Double) {
        let horizTravel = visibleWidth / 0.222814
        let vertTravel = visibleHeight / 0.222814
        for entry in renderOrder {
            let layer = layers[entry.layerIndex]
            guard frame >= layer.inPoint && frame <= layer.outPoint else { continue }
            var layerCtx = ctx
            var totalOpacity = 1.0
            for nodeIdx in entry.chain {
                let node = layers[nodeIdx]
                let tx = node.transform(frame: frame, overrideStartX: node.isLinH ? visibleWidth : nil)
                layerCtx.concatenate(tx.matrix)
                totalOpacity *= tx.opacity
            }
            if totalOpacity <= 0.001 { continue }
            layerCtx.opacity *= totalOpacity

            let pathOffset: CGPoint?
            switch layer.pathOffsetKind {
            case .shiH: pathOffset = CGPoint(x: -horizTravel, y: 0)
            case .shiV: pathOffset = CGPoint(x: vertTravel * 0.1025, y: -vertTravel)
            case .linV: pathOffset = CGPoint(x: -vertTravel * 0.1025, y: vertTravel)
            case .none: pathOffset = nil
            }
            for group in layer.groups {
                group.draw(into: &layerCtx, frame: frame, ink: ink, startPathOffset: pathOffset)
            }
        }
    }
}
