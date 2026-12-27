#if os(iOS)
    import UIKit
    import WidgetKit

    nonisolated struct WidgetArtwork {
        let full: Data
        let face: Data?

        init?(frame: JSON, elapsedMs: Double, textures: Textures) {
            let layers = PaintedLayer.sample(frame: frame, indices: frame["layers"] as? [Int] ?? [],
                                            elapsedMs: elapsedMs, textures: textures)
            guard !layers.isEmpty else { return nil }
            let canvas = CGRect(x: 0, y: 0, width: frame.number("width"), height: frame.number("height"))
            let mirror = frame.flag("mirror")
            // Keep the existing square canvas and 2% margin for full and upper-body framing.
            let maxPixels: CGFloat = 512
            let size = CGSize(width: maxPixels, height: maxPixels)
            guard let full = Self.render(layers, crop: canvas, size: size, mirror: mirror, inset: 0.96) else { return nil }
            self.full = full
            let crop = textures.widgetPortrait.crop(frame: frame)
            // Render from source textures so a small face retains detail on Retina displays.
            let longest = max(crop.width, crop.height)
            let faceSize = CGSize(width: max(1, (crop.width / longest * maxPixels).rounded()),
                                  height: max(1, (crop.height / longest * maxPixels).rounded()))
            face = Self.render(layers, crop: crop, size: faceSize, mirror: mirror)
        }

        static func render(_ layers: [PaintedLayer], crop: CGRect, size: CGSize, mirror: Bool, inset: CGFloat = 1) -> Data? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let fit = min(size.width / crop.width, size.height / crop.height) * inset
            guard fit.isFinite, fit > 0 else { return nil }
            return UIGraphicsImageRenderer(size: size, format: format).pngData { renderer in
                let context = renderer.cgContext
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.scaleBy(x: mirror ? -fit : fit, y: fit)
                context.translateBy(x: -crop.midX, y: -crop.midY)
                if inset == 1 { context.clip(to: crop) }
                for layer in layers {
                    context.saveGState()
                    context.concatenate(layer.transform)
                    // CGImage has the opposite vertical origin to UIKit's drawing context.
                    context.translateBy(x: 0, y: 1)
                    context.scaleBy(x: 1, y: -1)
                    context.setAlpha(layer.opacity)
                    context.draw(layer.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    context.restoreGState()
                }
            }
        }
    }

    /// Serialize App Group writes and sharing shutdown even when earlier renders finish late.
    actor WidgetSnapshotWriter {
        private let refreshInterval: TimeInterval = 15 * 60
        private var cached: CompanionSnapshot?
        private var cachedID: String?

        func write(_ snapshot: CompanionSnapshot?, packID: String?, to file: URL) throws {
            guard !Task.isCancelled else { return }
            if let snapshot {
                if cachedID == packID, let cached, snapshot.name == cached.name,
                    snapshot.hunger == cached.hunger, snapshot.energy == cached.energy,
                    snapshot.cleanliness == cached.cleanliness, snapshot.showMeters == cached.showMeters,
                    snapshot.outfit == cached.outfit, snapshot.pose == cached.pose, snapshot.expression == cached.expression,
                    snapshot.tapAction == cached.tapAction, snapshot.avatarMode == cached.avatarMode,
                    snapshot.avatar == cached.avatar, snapshot.faceAvatar == cached.faceAvatar,
                    snapshot.updated.timeIntervalSince(cached.updated) < refreshInterval { return }
                let data = try JSONEncoder().encode(snapshot)
                guard !Task.isCancelled else { return }
                try data.write(to: file, options: .atomic)
            } else {
                let exists = FileManager.default.fileExists(atPath: file.path)
                guard cached != nil || exists else { return }
                if exists { try FileManager.default.removeItem(at: file) }
            }
            cachedID = packID
            cached = snapshot
            WidgetCenter.shared.reloadTimelines(ofKind: CompanionSnapshot.kind)
        }
    }
#endif
