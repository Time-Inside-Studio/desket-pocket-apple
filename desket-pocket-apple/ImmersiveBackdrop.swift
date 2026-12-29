import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI

#if os(iOS)
    import PhotosUI
    import UIKit
#else
    import AppKit
#endif

extension Color {
    static var pocketBackground: Color {
        #if os(iOS)
            Color(uiColor: .systemBackground)
        #else
            Color(nsColor: .windowBackgroundColor)
        #endif
    }

    static var pocketGroupedBackground: Color {
        #if os(iOS)
            Color(uiColor: .systemGroupedBackground)
        #else
            Color(nsColor: .underPageBackgroundColor)
        #endif
    }
}

// MARK: - Backdrop Settings

enum BackdropMode: String, CaseIterable, Identifiable {
    case off = "关闭"
    case recent = "跟随角色"
    case collection = "指定合集"
    case image = "自定义图片"
    var id: String { rawValue }
}

enum BackdropScope: String, CaseIterable, Identifiable {
    case home = "仅我的空间"
    case all = "全局页面"
    var id: String { rawValue }
}

enum BackdropIntensity: String, CaseIterable, Identifiable {
    case soft = "柔和"
    case standard = "标准"
    var id: String { rawValue }
    var factor: Double { self == .soft ? 0.72 : 1.0 }
}

enum CustomBackdropStore {
    nonisolated static var fileURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Pocket/immersive-background", isDirectory: true)
            .appendingPathComponent("custom.jpg")
    }

    static func save(data: Data) throws {
        guard data.count <= 16 * 1024 * 1024 else { throw PocketError("图片大小不能超过 16 MB") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PocketError("无法读取所选图片")
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1080,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw PocketError("图片解码失败")
        }
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else {
            throw PocketError("图片编码失败")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PocketError("图片写入失败") }
        try (out as Data).write(to: fileURL, options: .atomic)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "immersiveBgStamp")
    }
}

// MARK: - Dual-Pass Blurred Glow Processor (Halo-Free Character Cutout Prefill)

private enum BackdropArtBuilder {
    nonisolated private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    nonisolated static func build(from url: URL) -> (depth: CGImage, tint: CGImage)? {
        guard let raw = Textures.decode(url, maxSize: 180) else { return nil }
        let prepared = prefillTransparentWithAverage(raw) ?? raw
        guard let depth = blur(prepared, radius: 14), let tint = blur(prepared, radius: 26) else { return nil }
        return (depth, tint)
    }

    /// Prevents dark/gray fringes when blurring transparent character cutouts by filling alpha==0 pixels
    /// with the alpha-weighted average RGB of opaque pixels.
    private nonisolated static func prefillTransparentWithAverage(_ img: CGImage) -> CGImage? {
        let w = img.width
        let h = img.height
        guard w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var sumA = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3])
            if a > 16 {
                sumR += Double(pixels[i])
                sumG += Double(pixels[i + 1])
                sumB += Double(pixels[i + 2])
                sumA += a
            }
        }
        guard sumA > 0 else { return nil }
        let avgR = UInt8(min(255, max(0, Int((sumR / sumA) * 255.0))))
        let avgG = UInt8(min(255, max(0, Int((sumG / sumA) * 255.0))))
        let avgB = UInt8(min(255, max(0, Int((sumB / sumA) * 255.0))))

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            if a < 0.99 {
                let inv = 1.0 - a
                pixels[i] = UInt8(min(255, Double(pixels[i]) + Double(avgR) * inv))
                pixels[i + 1] = UInt8(min(255, Double(pixels[i + 1]) + Double(avgG) * inv))
                pixels[i + 2] = UInt8(min(255, Double(pixels[i + 2]) + Double(avgB) * inv))
                pixels[i + 3] = 255
            }
        }
        return ctx.makeImage()
    }

    private nonisolated static func blur(_ img: CGImage, radius: Float) -> CGImage? {
        let ci = CIImage(cgImage: img)
        let extent = ci.extent
        let clamped = ci.clampedToExtent()
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = clamped
        filter.radius = radius
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }
}

struct ImmersiveBackdropLayer: View {
    @Environment(Pocket.self) private var app
    @Environment(\.colorScheme) private var scheme
    @AppStorage("immersiveBgMode") private var modeRaw = BackdropMode.recent.rawValue
    @AppStorage("immersiveBgScope") private var scopeRaw = BackdropScope.all.rawValue
    @AppStorage("immersiveBgIntensity") private var intensityRaw = BackdropIntensity.standard.rawValue
    @AppStorage("immersiveBgCollection") private var selectedCollectionID = ""
    @AppStorage("immersiveBgStamp") private var customStamp = 0.0

    let page: Page
    @State private var art: (depth: CGImage, tint: CGImage)?
    @State private var sourceKey = ""

    private var mode: BackdropMode { BackdropMode(rawValue: modeRaw) ?? .recent }
    private var scope: BackdropScope { BackdropScope(rawValue: scopeRaw) ?? .home }
    private var intensity: BackdropIntensity { BackdropIntensity(rawValue: intensityRaw) ?? .standard }

    private var isActive: Bool {
        guard mode != .off, page != .stage else { return false }
        return scope == .all || page == .home
    }

    private var isDimmed: Bool {
        [.direct, .groups, .settings, .model, .preferences, .sync, .usage, .feedback, .changelog, .assist, .care].contains(page)
    }

    private struct SourceRequest: @unchecked Sendable {
        let mode: BackdropMode
        let customStamp: Double
        let collectionPack: ResourcePack?
        let targetPack: ResourcePack?
        let targetGroup: ResourcePack?
    }

    nonisolated private static func resolveSourceURL(_ req: SourceRequest) -> (url: URL, key: String)? {
        switch req.mode {
        case .off:
            return nil
        case .image:
            let url = CustomBackdropStore.fileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (url, "custom-\(req.customStamp)")
        case .collection:
            guard let target = req.collectionPack, let bg = (try? target.backgrounds())?.first else { return nil }
            return (bg.url, "col-\(target.id)-\(bg.id)")
        case .recent:
            guard let target = req.targetPack else { return nil }
            if let group = req.targetGroup, let bg = (try? group.backgrounds())?.first {
                return (bg.url, "rec-col-\(group.id)-\(bg.id)")
            }
            if let portrait = target.portraitImageURL() {
                return (portrait, "rec-char-\(target.id)")
            }
            return nil
        }
    }

    private func makeSourceRequest() -> SourceRequest {
        let collectionPack: ResourcePack? = {
            guard mode == .collection else { return nil }
            let groups = app.packages.filter(\.isCollection)
            return groups.first { $0.identity == selectedCollectionID } ?? groups.first
        }()
        let targetPack = mode == .recent ? (app.current ?? app.characters.first) : nil
        let targetGroup = targetPack.flatMap { app.collectionPack(for: $0) }
        return SourceRequest(
            mode: mode, customStamp: customStamp, collectionPack: collectionPack,
            targetPack: targetPack, targetGroup: targetGroup)
    }

    var body: some View {
        let strength = intensity.factor * (isDimmed ? 0.52 : 1.0)
        Group {
            if isActive, let art {
                GeometryReader { geo in
                    ZStack {
                        Color.pocketGroupedBackground
                        Image(decorative: art.tint, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width * 1.12, height: geo.size.height * 1.12)
                            .saturation(scheme == .dark ? 1.45 : 1.75)
                            .brightness(scheme == .dark ? 0.0 : 0.05)
                            .opacity((scheme == .dark ? 0.62 : 0.42) * strength)
                            .blendMode(scheme == .dark ? .normal : .normal)

                        Image(decorative: art.depth, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width * 1.12, height: geo.size.height * 1.12)
                            .saturation(1.2)
                            .opacity((scheme == .dark ? 0.36 : 0.45) * strength)
                            .blendMode(.softLight)

                        LinearGradient(
                            stops: scheme == .dark
                                ? [
                                    .init(color: Color.black.opacity(0.08), location: 0),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.32), location: 0.45),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.72), location: 0.85),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.88), location: 1),
                                ]
                                : [
                                    .init(color: Color.white.opacity(0.28), location: 0),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.22), location: 0.38),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.74), location: 0.78),
                                    .init(color: Color.pocketGroupedBackground.opacity(0.92), location: 1),
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.42)))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: "\(modeRaw)-\(scopeRaw)-\(selectedCollectionID)-\(customStamp)-\(app.current?.id ?? "")-\(app.collectionRevision)-\(app.packages.count)") {
            guard isActive else {
                art = nil
                sourceKey = ""
                return
            }
            let req = makeSourceRequest()
            let currentKey = sourceKey
            let hasArt = art != nil
            let outcome = await Task.detached(priority: .utility) { () -> (key: String, art: (depth: CGImage, tint: CGImage)?)? in
                guard let resolved = Self.resolveSourceURL(req) else { return ("", nil) }
                if resolved.key == currentKey && hasArt { return nil }
                return (resolved.key, BackdropArtBuilder.build(from: resolved.url))
            }.value
            if !Task.isCancelled, let outcome {
                art = outcome.art
                sourceKey = outcome.key
            }
        }
    }
}

// MARK: - Conversation Palette (Collection Theme Tokens + WCAG AA Contrast)

nonisolated struct ConversationPalette: Equatable, Sendable {
    struct RGB: Equatable, Sendable {
        let r: Double
        let g: Double
        let b: Double

        init?(hex: String) {
            let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#"), trimmed.count == 7,
                let val = UInt32(trimmed.dropFirst(), radix: 16)
            else { return nil }
            r = Double((val >> 16) & 0xFF) / 255.0
            g = Double((val >> 8) & 0xFF) / 255.0
            b = Double(val & 0xFF) / 255.0
        }

        init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        var luminance: Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        func contrastRatio(with other: RGB) -> Double {
            let l1 = max(luminance, other.luminance)
            let l2 = min(luminance, other.luminance)
            return (l1 + 0.05) / (l2 + 0.05)
        }

        func readable(on surface: RGB, minimumRatio: Double) -> RGB {
            if contrastRatio(with: surface) >= minimumRatio { return self }
            return surface.luminance > 0.179 ? RGB(r: 0.08, g: 0.08, b: 0.10) : RGB(r: 0.98, g: 0.98, b: 1.0)
        }

        var color: Color { Color(red: r, green: g, blue: b) }
        var hexString: String {
            String(
                format: "#%02X%02X%02X",
                Int((min(1, max(0, r)) * 255).rounded()),
                Int((min(1, max(0, g)) * 255).rounded()),
                Int((min(1, max(0, b)) * 255).rounded()))
        }
    }

    let accent: RGB?
    let background: RGB?
    let foreground: RGB?
    let muted: RGB?

    static func from(collection pack: ResourcePack?) -> ConversationPalette? {
        guard let pack, pack.isCollection,
            let theme = try? pack.collectionDocument("theme")
        else { return nil }
        let tokens = theme.object("tokens")
        let acc = RGB(hex: tokens.string("accent"))
        let bg = RGB(hex: tokens.string("background"))
        let fg = RGB(hex: tokens.string("foreground"))
        let mut = RGB(hex: tokens.string("muted"))
        guard acc != nil || bg != nil || fg != nil || mut != nil else { return nil }
        return ConversationPalette(accent: acc, background: bg, foreground: fg, muted: mut)
    }

    func userBubbleFill(dark: Bool) -> Color {
        let fallback = RGB(r: 0.31, g: 0.36, b: 0.57)
        return (accent ?? fallback).color
    }

    func userBubbleText(dark: Bool) -> Color {
        let fill = accent ?? RGB(r: 0.31, g: 0.36, b: 0.57)
        let preferred = RGB(r: 1, g: 1, b: 1)
        return preferred.readable(on: fill, minimumRatio: 4.5).color
    }

    func assistantBubbleFill(dark: Bool) -> Color {
        if let background { return background.color.opacity(dark ? 0.82 : 0.90) }
        return Color.secondary.opacity(0.14)
    }

    func assistantBubbleText(dark: Bool) -> Color {
        guard let background else { return .primary }
        let preferred = foreground ?? (dark ? RGB(r: 0.95, g: 0.95, b: 0.98) : RGB(r: 0.10, g: 0.10, b: 0.12))
        return preferred.readable(on: background, minimumRatio: 4.5).color
    }
}

// MARK: - Backdrop Settings Section (for SettingsPage)

struct BackdropSettingsSection: View {
    @Environment(Pocket.self) private var app
    @AppStorage("immersiveBgMode") private var modeRaw = BackdropMode.recent.rawValue
    @AppStorage("immersiveBgScope") private var scopeRaw = BackdropScope.all.rawValue
    @AppStorage("immersiveBgIntensity") private var intensityRaw = BackdropIntensity.standard.rawValue
    @AppStorage("immersiveBgCollection") private var selectedCollectionID = ""
    @AppStorage("useCollectionPalette") private var usePalette = true
    #if os(iOS)
        @State private var photoItem: PhotosPickerItem?
    #endif

    private var mode: BackdropMode { BackdropMode(rawValue: modeRaw) ?? .recent }
    private var collections: [ResourcePack] {
        Dictionary(grouping: app.packages.filter(\.isCollection), by: \.identity)
            .values.compactMap(\.first)
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        Section {
            Picker("应用背景", selection: $modeRaw) {
                ForEach(BackdropMode.allCases) { item in
                    Text(item.rawValue).tag(item.rawValue)
                }
            }
            if mode == .collection && !collections.isEmpty {
                Picker("指定合集", selection: $selectedCollectionID) {
                    Text("自动选择").tag("")
                    ForEach(collections) { col in
                        Text(col.name).tag(col.identity)
                    }
                }
            }
            #if os(iOS)
                if mode == .image {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label("从相册选择背景图", systemImage: "photo.on.rectangle")
                    }
                    .onChange(of: photoItem) { _, item in
                        guard let item else { return }
                        Task {
                            do {
                                guard let data = try await item.loadTransferable(type: Data.self) else { return }
                                try CustomBackdropStore.save(data: data)
                            } catch {
                                app.failure = error.localizedDescription
                            }
                            photoItem = nil
                        }
                    }
                }
            #endif
            if mode != .off {
                Picker("应用范围", selection: $scopeRaw) {
                    ForEach(BackdropScope.allCases) { item in
                        Text(item.rawValue).tag(item.rawValue)
                    }
                }
                Picker("背景强度", selection: $intensityRaw) {
                    ForEach(BackdropIntensity.allCases) { item in
                        Text(item.rawValue).tag(item.rawValue)
                    }
                }
            }
            HStack {
                Toggle("合集主题对话配色", isOn: $usePalette)
                InfoTip(
                    title: "合集主题对话配色",
                    detail: "开启后，归属于合集的角色会应用合集定义的专属气泡主题色"
                )
            }
        } header: {
            Text("应用背景")
        } footer: {
            Text("提取角色或合集配色作为背景光晕")
        }
    }
}
