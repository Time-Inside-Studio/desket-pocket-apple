import ImageIO
import SwiftUI

nonisolated final class Textures: @unchecked Sendable {
    private let pack: ResourcePack
    private let assets: JSON
    private let cache = NSCache<NSString, CGImage>()
    init(_ pack: ResourcePack, _ documents: JSON) {
        self.pack = pack
        assets = documents.object("appearance").object("composition").object("assets")
        cache.totalCostLimit = 48 << 20
    }
    nonisolated static func decode(_ url: URL, maxSize: Int = 2048) -> CGImage? {
        let options: JSON = [
            kCGImageSourceCreateThumbnailFromImageAlways as String: true,
            kCGImageSourceThumbnailMaxPixelSize as String: maxSize,
            kCGImageSourceShouldCacheImmediately as String: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    func image(_ id: String) -> CGImage? {
        if let cached = cache.object(forKey: id as NSString) { return cached }
        guard let url = try? pack.resource(assets.object(id).string("file")), let image = Self.decode(url) else {
            return nil
        }
        cache.setObject(image, forKey: id as NSString, cost: image.bytesPerRow * image.height)
        return image
    }
}

private struct PaintedLayer {
    let image: CGImage
    let transform: CGAffineTransform
    let opacity: Double
    func alpha(at point: CGPoint) -> Double {
        let unit = point.applying(transform.inverted())
        guard (0..<1).contains(unit.x), (0..<1).contains(unit.y) else { return 0 }
        let pixel = CGRect(
            x: floor(unit.x * Double(image.width)), y: floor(unit.y * Double(image.height)), width: 1, height: 1)
        guard let sample = image.cropping(to: pixel),
            let buffer = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return 0 }
        buffer.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return opacity * Double(buffer.data?.load(fromByteOffset: 3, as: UInt8.self) ?? 0) / 255
    }
}

struct Portrait: View {
    let frame: JSON
    let textures: Textures
    var started: Date? = nil
    var tracks: [TrackRuntimeEntry] = []
    var rotationAngle: Double = 0
    var active: Bool = true
    var idleFPSCap: Int = 10
    var touch: ((CGPoint) -> Void)? = nil
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.displayScale) private var pixelScale
    @AppStorage("limitScale") private var limitScale = false
    @AppStorage("motionFPS") private var fps = 24

    private var needsHighFPS: Bool {
        if !tracks.isEmpty { return true }
        let motion = frame.object("nativeAnimation")
        if motion.string("speechAnimation") == "bounce" { return true }
        if !motion.object("expression").isEmpty { return true }
        let pool = frame.rows("pool")
        if pool.contains(where: { ($0["frames"] as? [Any])?.isEmpty == false }) { return true }
        return false
    }

    private var effectiveFPS: Double {
        let configured = max(1, fps)
        let target = needsHighFPS ? configured : min(configured, max(1, idleFPSCap))
        return Double(target)
    }

    private var isPaused: Bool {
        !active || phase != .active || started == nil || reduced
    }

    var body: some View {
        TimelineView(
            .animation(minimumInterval: isPaused ? 1.0 : (1.0 / effectiveFPS), paused: isPaused)
        ) { tick in
            GeometryReader { geo in
                let elapsed = started.map { max(0, tick.date.timeIntervalSince($0) * 1000) } ?? 0
                let size = CGSize(width: max(1, frame.number("width")), height: max(1, frame.number("height")))
                let layers = sample(elapsed)
                let trackSample = sampleTrackValues(at: tick.date)
                let transform = layout(geo.size, size, elapsed, layers, track: trackSample)
                Canvas { context, _ in
                    context.concatenate(transform)
                    for layer in layers {
                        var brush = context
                        brush.concatenate(layer.transform)
                        brush.opacity = layer.opacity
                        brush.draw(
                            Image(decorative: layer.image, scale: 1), in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard let touch else { return }
                    let p = location.applying(transform.inverted())
                    guard CGRect(origin: .zero, size: size).contains(p) else { return }
                    var alpha = 0.0
                    for layer in layers.reversed() {
                        alpha += (1 - alpha) * layer.alpha(at: p)
                        if alpha * 255 > 20 {
                            touch(CGPoint(x: p.x / size.width, y: p.y / size.height))
                            break
                        }
                    }
                }
            }
        }
        .clipped()
    }

    private func sampleTrackValues(at date: Date) -> TrackTransformSample {
        guard !tracks.isEmpty else { return TrackTransformSample() }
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

    private func layout(
        _ canvas: CGSize, _ size: CGSize, _ ms: Double, _ layers: [PaintedLayer], track: TrackTransformSample
    ) -> CGAffineTransform {
        let radians = rotationAngle * .pi / 180
        let cosA = abs(cos(radians))
        let sinA = abs(sin(radians))
        let effW = size.width * cosA + size.height * sinA
        let effH = size.height * cosA + size.width * sinA
        var scale = min(canvas.width / max(1, effW), canvas.height / max(1, effH)) * 0.96
        if limitScale && started != nil, let main = layers.max(by: { $0.image.height < $1.image.height }) {
            scale = min(scale, Double(main.image.height) / pixelScale / size.height)
        }
        let motion = frame.object("nativeAnimation")
        let bounce = motion.string("speechAnimation") == "bounce" && ms < 6000 ? -5 * abs(sin(ms / 150)) : 0
        let baseBreath = 1 + 0.0025 * sin(ms / (motion.flag("sleeping") ? 900 : 1300))
        let breath = track.breath ?? baseBreath
        let sx = (frame.flag("mirror") ? -scale : scale) * track.scale * track.squashX
        let sy = scale * track.scale * breath * track.squashY

        var tx = CGAffineTransform(translationX: canvas.width / 2, y: canvas.height / 2)
        if radians != 0 { tx = tx.rotated(by: radians) }
        tx = tx.translatedBy(x: track.x * scale, y: (size.height * scale) / 2 + (bounce + track.y) * scale)
        tx = tx.scaledBy(x: sx, y: sy)
        tx = tx.translatedBy(x: -size.width / 2, y: -size.height)
        return tx
    }

    private func indices(_ ms: Double) -> [Int] {
        let base = frame["layers"] as? [Int] ?? []
        let animation = frame.object("nativeAnimation")
        guard !animation.flag("sleeping") else { return base }
        let blink = ms.truncatingRemainder(dividingBy: 5100) >= 4950
        let speech = animation.object("expression")
        let parts = speech.rows("segments")
        let length = parts.last?.number("end") ?? 0
        let duration = min(5000, max(650, length * 105))
        if !speech.isEmpty && ms < min(6500, max(2600, length * 120)) {
            let cue = parts.first { $0.number("end") > ms * length / duration }
            let emotion = ms < 500 ? speech.string("enter") : cue?.string("emotion") ?? speech.string("settle")
            let options = frame.object("expressions")
            let face = options.object(options[emotion] == nil ? "neutral" : emotion)
            if ms >= 130 && ms < duration && speech.flag("speaking") {
                let mouth = [0, 1, 0, 2, 0, 0, 1, 0][Int((ms - 130) / 115) % 8]
                if mouth > 0, let groups = face[blink ? "blinkMouthLayers" : "mouthLayers"] as? [[Int]],
                    groups.count >= mouth
                {
                    return groups[mouth - 1]
                }
                return face[blink ? "speakingBlinkLayers" : "speakingLayers"] as? [Int] ?? base
            }
            return face[blink ? "blinkLayers" : "layers"] as? [Int] ?? base
        }
        if blink, let closed = frame["blinkLayers"] as? [Int], !closed.isEmpty { return closed }
        if ms >= 12000, ms.truncatingRemainder(dividingBy: 12000) < 600, let gaze = frame["gazeLayers"] as? [[Int]],
            gaze.count == 2
        {
            return gaze[(Int(ms / 12000) - 1) % 2]
        }
        return base
    }

    private func sample(_ ms: Double) -> [PaintedLayer] {
        let pool = frame.rows("pool")
        return indices(ms).compactMap { index in
            guard pool.indices.contains(index) else { return nil }
            let layer = pool[index]
            var id = layer.string("assetId")
            if let sequence = layer["frames"] as? [Any], !sequence.isEmpty {
                let rate = min(24, max(1, layer.number("fps", 8)))
                guard let name = sequence[Int(ms * rate / 1000) % sequence.count] as? String else { return nil }
                id = name
            }
            guard let image = textures.image(id) else { return nil }
            let w = layer.number("width", frame.number("width"))
            let h = layer.number("height", frame.number("height"))
            let factor = layer.number("scale", 1)
            guard w > 0, h > 0, factor != 0 else { return nil }
            let transform = CGAffineTransform(translationX: layer.number("x") + w / 2, y: layer.number("y") + h / 2)
                .rotated(by: layer.number("rotation") * .pi / 180).scaledBy(x: w * factor, y: h * factor).translatedBy(
                    x: -0.5, y: -0.5)
            return PaintedLayer(image: image, transform: transform, opacity: layer.number("opacity", 1))
        }
    }
}
