import CoreGraphics
import Foundation

/// Resolves a crop on the unmirrored pose canvas, before widget padding and scaling.
nonisolated struct WidgetPortrait {
    private let poses: JSON
    private let profiles: JSON

    init(composition: JSON) {
        poses = composition.object("poses")
        profiles = composition.object("anchorProfiles")
    }

    private func unit(_ source: JSON, _ key: String) -> CGFloat? {
        guard let n = source[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            (0...1).contains(n.doubleValue) else { return nil }
        return CGFloat(n.doubleValue)
    }

    func crop(frame: JSON) -> CGRect {
        let w = max(1, frame.number("width")), h = max(1, frame.number("height"))
        let poseID = frame.string("pose")
        let pose = poses.object(poseID)
        let box = pose.object("avatarCrop")
        if box.count == 4, let x = unit(box, "x"), let y = unit(box, "y"),
            let width = unit(box, "width"), let height = unit(box, "height"),
            width > 0, height > 0, x + width <= 1, y + height <= 1 {
            return CGRect(x: x * w, y: y * h, width: width * w, height: height * h)
        }

        // Match the wardrobe's faceThumbnail geometry. Animated accessory sequences are
        // also marked dynamic during playback, but are absent from wardrobe previews.
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        var face = CGRect.null
        if !pose.flag("back") {
            for layer in frame.rows("pool") where layer.flag("dynamic") && layer.number("opacity", 1) > 0
                && (layer["frames"] as? [Any] ?? []).isEmpty {
                let bounds = CGRect(x: 0, y: 0, width: 1, height: 1).applying(presentationLayerTransform(layer, frame: frame))
                guard bounds.height < h * 0.55, bounds.width < w * 0.9, !bounds.isEmpty,
                    bounds.intersects(canvas) else { continue }
                face = face.union(bounds)
            }
        }
        if !face.isNull {
            let size = ceil(max(face.width, face.height, h * 0.12) * 1.65)
            let width = min(w, size), height = min(h, size)
            return CGRect(x: max(0, min(w - width, floor(face.midX - width / 2))),
                          y: max(0, min(h - height, floor(face.midY - height / 2))), width: width, height: height)
        }

        let profile = profiles.object("poses").object(poseID)
        let outfit = profile.object("outfits").object(frame.string("outfit"))
        let sources = [outfit.object("states").object(frame.string("substate")), outfit.object("defaults"),
                       profile.object("defaults"), profiles.object("defaults"), pose.object("anchors")]
        var center = 0.5, top = frame.number("contentTop")
        for source in sources {
            let head = source.object("head")
            if let x = unit(head, "x"), let y = unit(head, "y") {
                center = x
                top = y - 0.06
                break
            }
        }
        top = max(0, min(0.95, top))
        let height = max(1, ceil(h * min(0.42, (1 - top) * 0.5)))
        let width = min(w, height)
        return CGRect(x: max(0, min(w - width, (w * center - width / 2).rounded())),
                      y: floor(top * h), width: width, height: height)
    }
}
