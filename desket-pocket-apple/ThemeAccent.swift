import SwiftUI

#if os(iOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

private struct ThemeAccentKey: EnvironmentKey {
    static let defaultValue = Color("AccentColor")
}

private struct ThemeAccentForegroundKey: EnvironmentKey {
    static let defaultValue = Color.white
}

extension EnvironmentValues {
    var themeAccent: Color {
        get { self[ThemeAccentKey.self] }
        set { self[ThemeAccentKey.self] = newValue }
    }

    var themeAccentForeground: Color {
        get { self[ThemeAccentForegroundKey.self] }
        set { self[ThemeAccentForegroundKey.self] = newValue }
    }
}

private struct ThemeProminentLabelStyle: LabelStyle {
    let foreground: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .foregroundStyle(foreground)
            configuration.title
                .foregroundStyle(foreground)
        }
    }
}

struct ThemeProminentButtonStyle: PrimitiveButtonStyle {
    @Environment(\.themeAccentForeground) private var foreground

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .foregroundStyle(foreground)
                .labelStyle(ThemeProminentLabelStyle(foreground: foreground))
        }
        .buttonStyle(.borderedProminent)
    }
}

extension PrimitiveButtonStyle where Self == ThemeProminentButtonStyle {
    static var themeProminent: ThemeProminentButtonStyle { ThemeProminentButtonStyle() }
}

extension Color {
    init(accentHex: String) {
        let rgb = ThemeAccentColorMath.parseRGB(accentHex)
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    func toAccentHex() -> String? {
        #if os(iOS)
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            return ThemeAccentColorMath.formatHex(
                ThemeAccentColorMath.RGB(r: Double(r), g: Double(g), b: Double(b)))
        #elseif os(macOS)
            guard let srgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
            return ThemeAccentColorMath.formatHex(
                ThemeAccentColorMath.RGB(
                    r: Double(srgb.redComponent),
                    g: Double(srgb.greenComponent),
                    b: Double(srgb.blueComponent)))
        #else
            return nil
        #endif
    }
}

enum ThemeAccentStore {
    private static let key = "desket.pocket.themeAccent"

    static func load() -> ThemeAccentSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
            let decoded = try? JSONDecoder().decode(ThemeAccentSettings.self, from: data)
        else {
            return ThemeAccentSettings()
        }
        var clean = decoded
        if !themeAccentPresets.contains(where: { $0.id == clean.presetId }) {
            clean.presetId = "default"
        }
        clean.customLightHex = ThemeAccentColorMath.normalizeHex(clean.customLightHex) ?? defaultThemeAccentLightHex
        clean.customDarkHex = ThemeAccentColorMath.normalizeHex(clean.customDarkHex) ?? defaultThemeAccentDarkHex
        return clean
    }

    static func save(_ settings: ThemeAccentSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func label(for settings: ThemeAccentSettings) -> String {
        switch settings.mode {
        case .custom: return "自定义"
        case .preset:
            return themeAccentPresets.first { $0.id == settings.presetId }?.label ?? "暖碳石墨"
        }
    }
}

// MARK: - Settings UI

struct ThemeAccentSettingsSection: View {
    @Environment(Pocket.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var lightDraft = ""
    @State private var darkDraft = ""

    private var settings: ThemeAccentSettings { app.themeAccent }
    private var resolvedPair: ThemeAccentHexPair { ThemeAccentColorMath.resolvePair(for: settings) }
    private var isDefault: Bool { settings.mode == .preset && settings.presetId == "default" }

    private let columns = [GridItem(.adaptive(minimum: 132), spacing: 8)]

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("主题色")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !isDefault {
                        Button("恢复默认") {
                            app.updateThemeAccent(ThemeAccentSettings())
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.borderless)
                    }
                    Text(ThemeAccentStore.label(for: settings))
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.tint.opacity(0.14), in: Capsule())
                        .foregroundStyle(.tint)
                }

                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(themeAccentPresets) { preset in
                        let selected = settings.mode == .preset && settings.presetId == preset.id
                        Button {
                            var next = settings
                            next.mode = .preset
                            next.presetId = preset.id
                            app.updateThemeAccent(next)
                        } label: {
                            PresetSwatchTile(
                                label: preset.label,
                                subtitle: preset.source,
                                lightHex: preset.lightHex,
                                darkHex: preset.darkHex,
                                selected: selected
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        var next = settings
                        let pair = resolvedPair
                        next.mode = .custom
                        if settings.mode != .custom {
                            next.customLightHex = pair.lightHex
                            next.customDarkHex = pair.darkHex
                            next.customAnchor = colorScheme == .dark ? .dark : .light
                        }
                        app.updateThemeAccent(next)
                    } label: {
                        PresetSwatchTile(
                            label: "自定义取色",
                            subtitle: "自由配色",
                            lightHex: resolvedPair.lightHex,
                            darkHex: resolvedPair.darkHex,
                            selected: settings.mode == .custom,
                            isCustom: true
                        )
                    }
                    .buttonStyle(.plain)
                }

                if settings.mode == .custom {
                    customColorEditor
                }

                HStack(spacing: 8) {
                    ThemeModePreviewCard(
                        title: "浅色预览",
                        hex: resolvedPair.lightHex,
                        surfaceHex: "#F4F4F6",
                        inkHex: "#1C1C21",
                        borderHex: "#E3E3E8"
                    )
                    ThemeModePreviewCard(
                        title: "深色预览",
                        hex: resolvedPair.darkHex,
                        surfaceHex: "#18181C",
                        inkHex: "#EDEDF2",
                        borderHex: "#383841"
                    )
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("主题色")
        }
        .onAppear { syncDrafts() }
        .onChange(of: resolvedPair) { _, _ in syncDrafts() }
    }

    @ViewBuilder
    private var customColorEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Picker(
                    "配对方式",
                    selection: Binding(
                        get: { settings.customAutoPair },
                        set: { auto in
                            var next = settings
                            next.customAutoPair = auto
                            if !auto {
                                let pair = resolvedPair
                                next.customLightHex = pair.lightHex
                                next.customDarkHex = pair.darkHex
                            }
                            app.updateThemeAccent(next)
                        }
                    )
                ) {
                    Text("自动适配深浅色").tag(true)
                    Text("分别设置深浅色").tag(false)
                }
                .pickerStyle(.segmented)
                InfoTip(
                    title: "配对方式",
                    detail: "自定义配色支持输入 #RRGGBB 十六进制色值，并可按感知亮度算法自动推算另一模式的高对比度配色"
                )
            }

            if settings.customAutoPair {
                Picker(
                    "基准模式",
                    selection: Binding(
                        get: { settings.customAnchor },
                        set: { anchor in
                            var next = settings
                            let pair = resolvedPair
                            next.customAnchor = anchor
                            next.customLightHex = pair.lightHex
                            next.customDarkHex = pair.darkHex
                            app.updateThemeAccent(next)
                        }
                    )
                ) {
                    Text("浅色基准").tag(ThemeAccentAnchor.light)
                    Text("深色基准").tag(ThemeAccentAnchor.dark)
                }
                .pickerStyle(.segmented)
            }

            colorRow(
                title: settings.customAutoPair && settings.customAnchor == .dark ? "浅色模式（自动推算）" : "浅色模式",
                hex: resolvedPair.lightHex,
                draft: $lightDraft,
                readOnly: settings.customAutoPair && settings.customAnchor == .dark,
                onChange: { newHex in
                    var next = settings
                    next.customLightHex = newHex
                    if next.customAutoPair,
                        let derived = ThemeAccentColorMath.deriveCounterpartHex(from: newHex, targetDark: true)
                    {
                        next.customDarkHex = derived
                    }
                    app.updateThemeAccent(next)
                },
                onAutoDerive: settings.customAutoPair
                    ? nil
                    : {
                        if let derived = ThemeAccentColorMath.deriveCounterpartHex(
                            from: resolvedPair.darkHex, targetDark: false)
                        {
                            var next = settings
                            next.customLightHex = derived
                            app.updateThemeAccent(next)
                        }
                    }
            )

            colorRow(
                title: settings.customAutoPair && settings.customAnchor == .light ? "深色模式（自动推算）" : "深色模式",
                hex: resolvedPair.darkHex,
                draft: $darkDraft,
                readOnly: settings.customAutoPair && settings.customAnchor == .light,
                onChange: { newHex in
                    var next = settings
                    next.customDarkHex = newHex
                    if next.customAutoPair,
                        let derived = ThemeAccentColorMath.deriveCounterpartHex(from: newHex, targetDark: false)
                    {
                        next.customLightHex = derived
                    }
                    app.updateThemeAccent(next)
                },
                onAutoDerive: settings.customAutoPair
                    ? nil
                    : {
                        if let derived = ThemeAccentColorMath.deriveCounterpartHex(
                            from: resolvedPair.lightHex, targetDark: true)
                        {
                            var next = settings
                            next.customDarkHex = derived
                            app.updateThemeAccent(next)
                        }
                    }
            )
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func colorRow(
        title: String,
        hex: String,
        draft: Binding<String>,
        readOnly: Bool,
        onChange: @escaping (String) -> Void,
        onAutoDerive: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            if readOnly {
                Circle()
                    .fill(Color(accentHex: hex))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(hex)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            } else {
                ColorPicker(
                    selection: Binding(
                        get: { Color(accentHex: hex) },
                        set: { picked in
                            if let nextHex = picked.toAccentHex() {
                                onChange(nextHex)
                            }
                        }
                    ),
                    supportsOpacity: false
                ) {
                    Text(title)
                        .font(.caption.weight(.medium))
                }
                .labelsHidden()

                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                TextField("#RRGGBB", text: draft)
                    .font(.caption.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 86)
                    #if os(iOS)
                        .textInputAutocapitalization(.characters)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: draft.wrappedValue) { _, value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if (trimmed.count == 7 && trimmed.hasPrefix("#")) || (trimmed.count == 6 && !trimmed.hasPrefix("#")),
                            let valid = ThemeAccentColorMath.normalizeHex(trimmed),
                            valid != hex
                        {
                            onChange(valid)
                        }
                    }
                    .onSubmit {
                        if let valid = ThemeAccentColorMath.normalizeHex(draft.wrappedValue) {
                            onChange(valid)
                        } else {
                            draft.wrappedValue = hex
                        }
                    }
                if let onAutoDerive {
                    Button("推算") { onAutoDerive() }
                        .font(.caption2.weight(.medium))
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func syncDrafts() {
        lightDraft = resolvedPair.lightHex
        darkDraft = resolvedPair.darkHex
    }
}

private struct PresetSwatchTile: View {
    let label: String
    let subtitle: String
    let lightHex: String
    let darkHex: String
    let selected: Bool
    var isCustom: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if isCustom && !selected {
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [.indigo, .blue, .teal, .green, .orange, .pink, .purple, .indigo],
                                center: .center
                            )
                        )
                } else {
                    Circle()
                        .fill(Color(accentHex: lightHex))
                        .overlay {
                            GeometryReader { geo in
                                Path { path in
                                    path.move(to: CGPoint(x: geo.size.width, y: 0))
                                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                                    path.addLine(to: CGPoint(x: 0, y: geo.size.height))
                                    path.closeSubpath()
                                }
                                .fill(Color(accentHex: darkHex))
                            }
                            .clipShape(Circle())
                        }
                }
                if selected {
                    Circle()
                        .fill(Color.pocketBackground.opacity(0.92))
                        .frame(width: 14, height: 14)
                    Image(systemName: "checkmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: 24, height: 24)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))

            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(selected ? Color.primary.opacity(0.06) : Color.secondary.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)), lineWidth: selected ? 1.5 : 1)
        )
    }
}

private struct ThemeModePreviewCard: View {
    let title: String
    let hex: String
    let surfaceHex: String
    let inkHex: String
    let borderHex: String

    var body: some View {
        let fg = ThemeAccentColorMath.readableForeground(on: hex)
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(accentHex: inkHex))
                Text(hex)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color(accentHex: inkHex).opacity(0.65))
            }
            Spacer(minLength: 4)
            Text("按钮")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color(red: fg.r, green: fg.g, blue: fg.b))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(accentHex: hex), in: RoundedRectangle(cornerRadius: 7))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color(accentHex: surfaceHex), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(accentHex: borderHex), lineWidth: 1))
    }
}
