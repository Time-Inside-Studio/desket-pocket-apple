import Foundation

public nonisolated let defaultThemeAccentLightHex = "#3B322C"
public nonisolated let defaultThemeAccentDarkHex = "#DDD2C4"

public nonisolated enum ThemeAccentMode: String, Codable, CaseIterable, Sendable {
    case preset
    case custom
}

public nonisolated enum ThemeAccentAnchor: String, Codable, CaseIterable, Sendable {
    case light
    case dark
}

public nonisolated struct ThemeAccentPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let source: String
    public let lightHex: String
    public let darkHex: String

    public init(id: String, label: String, source: String, lightHex: String, darkHex: String) {
        self.id = id
        self.label = label
        self.source = source
        self.lightHex = lightHex
        self.darkHex = darkHex
    }
}

public nonisolated struct ThemeAccentHexPair: Equatable, Hashable, Sendable {
    public let lightHex: String
    public let darkHex: String

    public init(lightHex: String, darkHex: String) {
        self.lightHex = lightHex
        self.darkHex = darkHex
    }
}

public nonisolated struct ThemeAccentSettings: Equatable, Codable, Sendable {
    public var mode: ThemeAccentMode
    public var presetId: String
    public var customLightHex: String
    public var customDarkHex: String
    public var customAutoPair: Bool
    public var customAnchor: ThemeAccentAnchor

    public init(
        mode: ThemeAccentMode = .preset,
        presetId: String = "default",
        customLightHex: String = defaultThemeAccentLightHex,
        customDarkHex: String = defaultThemeAccentDarkHex,
        customAutoPair: Bool = true,
        customAnchor: ThemeAccentAnchor = .light
    ) {
        self.mode = mode
        self.presetId = presetId
        self.customLightHex = customLightHex
        self.customDarkHex = customDarkHex
        self.customAutoPair = customAutoPair
        self.customAnchor = customAnchor
    }
}

public nonisolated let themeAccentPresets: [ThemeAccentPreset] = [
    ThemeAccentPreset(id: "default", label: "暖碳石墨", source: "Desket", lightHex: "#3B322C", darkHex: "#DDD2C4"),
    ThemeAccentPreset(id: "desket-caramel", label: "暖棕", source: "Desket", lightHex: "#9B5722", darkHex: "#E4A972"),
    ThemeAccentPreset(id: "desket-indigo", label: "靛蓝", source: "Desket", lightHex: "#4849CD", darkHex: "#A6ACFF"),
    ThemeAccentPreset(id: "tailwind-blue", label: "晴空蓝", source: "Tailwind Blue", lightHex: "#2563EB", darkHex: "#60A5FA"),
    ThemeAccentPreset(id: "tailwind-sky", label: "天青", source: "Tailwind Sky", lightHex: "#0369A1", darkHex: "#38BDF8"),
    ThemeAccentPreset(id: "tailwind-teal", label: "青碧", source: "Tailwind Teal", lightHex: "#0F766E", darkHex: "#2DD4BF"),
    ThemeAccentPreset(id: "tailwind-emerald", label: "翡翠绿", source: "Tailwind Emerald", lightHex: "#047857", darkHex: "#34D399"),
    ThemeAccentPreset(id: "tailwind-amber", label: "琥珀金", source: "Tailwind Amber", lightHex: "#B45309", darkHex: "#FBBF24"),
    ThemeAccentPreset(id: "tailwind-orange", label: "暖橙", source: "Tailwind Orange", lightHex: "#C2410C", darkHex: "#FB923C"),
    ThemeAccentPreset(id: "tailwind-rose", label: "玫瑰红", source: "Tailwind Rose", lightHex: "#BE123C", darkHex: "#FB7185"),
    ThemeAccentPreset(id: "tailwind-violet", label: "紫罗兰", source: "Tailwind Violet", lightHex: "#7C3AED", darkHex: "#A78BFA"),
    ThemeAccentPreset(id: "shadcn-zinc", label: "极简石墨", source: "shadcn/ui Zinc", lightHex: "#18181B", darkHex: "#FAFAFA"),
]

public nonisolated enum ThemeAccentColorMath {
    public struct RGB: Equatable, Sendable {
        public let r: Double
        public let g: Double
        public let b: Double

        public init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }
    }

    public struct Lab: Equatable, Sendable {
        public let l: Double
        public let a: Double
        public let b: Double
    }

    private static let minTextContrast = 4.5

    public static func normalizeHex(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let body = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let expanded: String
        if body.count == 3 {
            expanded = body.map { "\($0)\($0)" }.joined()
        } else if body.count == 6 {
            expanded = body
        } else {
            return nil
        }
        guard expanded.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "#" + expanded.uppercased()
    }

    public static func parseRGB(_ hex: String) -> RGB {
        let clean = normalizeHex(hex) ?? defaultThemeAccentLightHex
        let value = UInt32(clean.dropFirst(), radix: 16) ?? 0x3B322C
        return RGB(
            r: Double((value >> 16) & 0xFF) / 255.0,
            g: Double((value >> 8) & 0xFF) / 255.0,
            b: Double(value & 0xFF) / 255.0
        )
    }

    public static func formatHex(_ rgb: RGB) -> String {
        let r = Int((min(1.0, max(0.0, rgb.r)) * 255.0).rounded())
        let g = Int((min(1.0, max(0.0, rgb.g)) * 255.0).rounded())
        let b = Int((min(1.0, max(0.0, rgb.b)) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func linearize(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ channel: Double) -> Double {
        let clamped = min(1.0, max(0.0, channel))
        let srgb = clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
        return (min(1.0, max(0.0, srgb)) * 255.0).rounded() / 255.0
    }

    public static func relativeLuminance(_ rgb: RGB) -> Double {
        0.2126 * linearize(rgb.r) + 0.7152 * linearize(rgb.g) + 0.0722 * linearize(rgb.b)
    }

    public static func contrastRatio(_ first: RGB, _ second: RGB) -> Double {
        let a = relativeLuminance(first)
        let b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public static func toLab(_ rgb: RGB) -> Lab {
        let r = linearize(rgb.r)
        let g = linearize(rgb.g)
        let b = linearize(rgb.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return Lab(
            l: 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
            a: 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
            b: 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s
        )
    }

    private static func fromLab(_ lab: Lab) -> RGB {
        let l = pow(lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b, 3.0)
        let m = pow(lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b, 3.0)
        let s = pow(lab.l - 0.0894841775 * lab.a - 1.291485548 * lab.b, 3.0)
        return RGB(
            r: 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            g: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            b: -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s
        )
    }

    private static func inGamut(_ rgb: RGB) -> Bool {
        rgb.r >= 0.0 && rgb.r <= 1.0 && rgb.g >= 0.0 && rgb.g <= 1.0 && rgb.b >= 0.0 && rgb.b <= 1.0
    }

    public static func tone(_ seed: Lab, lightness: Double, maxChroma: Double = 0.16) -> RGB {
        let chroma = hypot(seed.a, seed.b)
        var high = chroma <= 1e-6 ? 0.0 : min(1.0, maxChroma / chroma)
        var low = 0.0
        var candidate = fromLab(Lab(l: lightness, a: seed.a * high, b: seed.b * high))
        if !inGamut(candidate) {
            for _ in 0..<14 {
                let scale = (low + high) / 2.0
                let test = fromLab(Lab(l: lightness, a: seed.a * scale, b: seed.b * scale))
                if inGamut(test) { low = scale } else { high = scale }
            }
            candidate = fromLab(Lab(l: lightness, a: seed.a * low, b: seed.b * low))
        }
        return RGB(r: encode(candidate.r), g: encode(candidate.g), b: encode(candidate.b))
    }

    public static func deriveCounterpartHex(from sourceHex: String, targetDark: Bool) -> String? {
        guard let clean = normalizeHex(sourceHex) else { return nil }
        let seed = toLab(parseRGB(clean))
        let chroma = hypot(seed.a, seed.b)
        if chroma < 0.015 {
            return formatHex(tone(seed, lightness: targetDark ? 0.96 : 0.21, maxChroma: 0.008))
        }
        let surfaces = targetDark
            ? [parseRGB("#121318"), parseRGB("#29292F")]
            : [parseRGB("#F4F4F6"), parseRGB("#FFFFFF")]
        let preferredLightness = targetDark ? 0.78 : 0.50
        let stepDir = targetDark ? 1.0 : -1.0
        let maxChroma = targetDark ? 0.15 : 0.18
        for step in 0..<80 {
            let lightness = preferredLightness + stepDir * Double(step) * 0.01
            if lightness <= 0.05 || lightness >= 0.98 { break }
            let candidate = tone(seed, lightness: lightness, maxChroma: maxChroma)
            if surfaces.allSatisfy({ contrastRatio(candidate, $0) >= minTextContrast }) {
                return formatHex(candidate)
            }
        }
        return targetDark ? defaultThemeAccentDarkHex : defaultThemeAccentLightHex
    }

    public static func readableForeground(on backgroundHex: String) -> RGB {
        let bg = parseRGB(backgroundHex)
        let white = RGB(r: 1.0, g: 1.0, b: 1.0)
        let black = RGB(r: 0.09, g: 0.09, b: 0.11)
        return contrastRatio(white, bg) >= contrastRatio(black, bg) ? white : black
    }

    public static func resolvePair(for settings: ThemeAccentSettings) -> ThemeAccentHexPair {
        switch settings.mode {
        case .preset:
            let preset = themeAccentPresets.first { $0.id == settings.presetId } ?? themeAccentPresets[0]
            return ThemeAccentHexPair(lightHex: preset.lightHex, darkHex: preset.darkHex)
        case .custom:
            if settings.customAutoPair {
                if settings.customAnchor == .dark {
                    let dark = normalizeHex(settings.customDarkHex) ?? defaultThemeAccentDarkHex
                    let light = deriveCounterpartHex(from: dark, targetDark: false) ?? defaultThemeAccentLightHex
                    return ThemeAccentHexPair(lightHex: light, darkHex: dark)
                } else {
                    let light = normalizeHex(settings.customLightHex) ?? defaultThemeAccentLightHex
                    let dark = deriveCounterpartHex(from: light, targetDark: true) ?? defaultThemeAccentDarkHex
                    return ThemeAccentHexPair(lightHex: light, darkHex: dark)
                }
            } else {
                return ThemeAccentHexPair(
                    lightHex: normalizeHex(settings.customLightHex) ?? defaultThemeAccentLightHex,
                    darkHex: normalizeHex(settings.customDarkHex) ?? defaultThemeAccentDarkHex
                )
            }
        }
    }
}
