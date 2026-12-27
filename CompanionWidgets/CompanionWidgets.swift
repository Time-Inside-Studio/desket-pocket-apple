import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private func widgetAppearanceLabel(_ value: String) -> String {
    ["work": "工作服", "casual": "便服", "shirt": "衬衫", "suit": "西装",
     "swim": "泳装", "matsuri": "祭典服", "underwear": "内衣",
     "standing": "站立", "sitting": "坐下"] [value] ?? value
}

@main
struct CompanionWidgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        TimerWidget()
        ProgressWidget()
    }
}

private struct Entry: TimelineEntry {
    let snapshot: CompanionSnapshot?
    let avatarMode: WidgetAvatarMode
    let showMeters: Bool
    let tapAction: WidgetTapAction
    let date = Date.now
}

enum WidgetAvatarModeOption: String, AppEnum {
    case followApp, large, bust, full

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "角色取景")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .followApp: "跟随 App",
        .large: DisplayRepresentation(title: "大头像"),
        .bust: DisplayRepresentation(title: "上半身"),
        .full: DisplayRepresentation(title: "全身"),
    ]
}

enum WidgetTapActionOption: String, AppEnum {
    case followApp, quickChat, companion, wardrobe, settings

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "点击小组件后")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .followApp: "跟随 App",
        .quickChat: DisplayRepresentation(title: "快速聊天"),
        .companion: DisplayRepresentation(title: "打开陪伴"),
        .wardrobe: DisplayRepresentation(title: "打开衣柜"),
        .settings: DisplayRepresentation(title: "打开设置"),
    ]
}

enum WidgetMetersOption: String, AppEnum {
    case followApp, show, hide

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "养成状态")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .followApp: "跟随 App", .show: "显示", .hide: "隐藏",
    ]
}

// WidgetKit also creates the intent when no App Group snapshot is available.
// Only the provider should read the snapshot, once per request.
struct StatusWidgetConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "陪伴状态"
    static var description = IntentDescription("选择角色取景、养成状态和点击小组件后的操作")

    @Parameter(title: "角色取景", default: .followApp)
    var avatarMode: WidgetAvatarModeOption
    @Parameter(title: "养成状态", default: .followApp)
    var meters: WidgetMetersOption
    @Parameter(title: "点击小组件后", default: .followApp)
    var tapAction: WidgetTapActionOption
}

private struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(snapshot: nil, avatarMode: .bust, showMeters: true, tapAction: .quickChat)
    }

    func snapshot(for configuration: StatusWidgetConfigurationIntent, in context: Context) async -> Entry {
        read(configuration)
    }

    func timeline(for configuration: StatusWidgetConfigurationIntent, in context: Context) async -> Timeline<Entry> {
        let entry = read(configuration)
        // A refresh can race the first publish or a protected file becoming available.
        let retryInterval: TimeInterval = 15 * 60
        let policy: TimelineReloadPolicy = entry.snapshot == nil ? .after(entry.date.addingTimeInterval(retryInterval)) : .never
        return Timeline(entries: [entry], policy: policy)
    }

    private func read(_ configuration: StatusWidgetConfigurationIntent) -> Entry {
        let snapshot = CompanionSnapshot.file.flatMap { url in
            try? JSONDecoder().decode(CompanionSnapshot.self, from: Data(contentsOf: url))
        }
        let mode = WidgetAvatarMode(rawValue: configuration.avatarMode.rawValue)
            ?? snapshot.flatMap { WidgetAvatarMode(rawValue: $0.avatarMode) } ?? .bust
        let action = WidgetTapAction(rawValue: configuration.tapAction.rawValue)
            ?? snapshot.flatMap { WidgetTapAction(rawValue: $0.tapAction) } ?? .quickChat
        let showMeters = switch configuration.meters {
        case .followApp: snapshot?.showMeters ?? true
        case .show: true
        case .hide: false
        }
        return Entry(snapshot: snapshot, avatarMode: mode, showMeters: showMeters, tapAction: action)
    }
}

private enum AvatarPlacement {
    case coverLeading
    case bottomLeading
    case bottomTrailing
    case bottomCenterLeading
}

private struct AvatarFraming {
    let image: UIImage
    let placement: AvatarPlacement
    let topCropped: Bool

    static func widget(_ state: CompanionSnapshot, mode: WidgetAvatarMode) -> AvatarFraming? {
        // The close-up already includes the author's intended margins, even when transparent.
        if mode == .large, let face = state.faceAvatar.flatMap(UIImage.init(data:)) {
            return AvatarFraming(image: face, placement: .bottomCenterLeading, topCropped: true)
        }
        return state.avatar.flatMap(UIImage.init(data:)).map { analyze($0, mode: mode) }
    }

    static func analyze(_ picture: UIImage, mode: WidgetAvatarMode) -> AvatarFraming {
        guard let cg = picture.cgImage else {
            return AvatarFraming(image: picture, placement: .bottomCenterLeading, topCropped: false)
        }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else {
            return AvatarFraming(image: picture, placement: .bottomCenterLeading, topCropped: false)
        }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return AvatarFraming(image: picture, placement: .bottomCenterLeading, topCropped: false)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        let alphaThreshold: UInt8 = 16
        let edgeCoverageThreshold: Float = 0.12
        let opaqueBorderThreshold: Float = 0.90

        func alpha(_ x: Int, _ y: Int) -> UInt8 {
            pixels[y * bytesPerRow + x * 4 + 3]
        }

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                if alpha(x, y) > alphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else {
            return AvatarFraming(image: picture, placement: .bottomCenterLeading, topCropped: false)
        }

        var borderPixels = 0
        var opaqueBorderPixels = 0
        for x in 0..<width {
            borderPixels += 2
            if alpha(x, 0) > alphaThreshold { opaqueBorderPixels += 1 }
            if alpha(x, height - 1) > alphaThreshold { opaqueBorderPixels += 1 }
        }
        if height > 2 {
            for y in 1..<(height - 1) {
                borderPixels += 2
                if alpha(0, y) > alphaThreshold { opaqueBorderPixels += 1 }
                if alpha(width - 1, y) > alphaThreshold { opaqueBorderPixels += 1 }
            }
        }
        let opaque = borderPixels > 0 && Float(opaqueBorderPixels) / Float(borderPixels) >= opaqueBorderThreshold

        let rawW = maxX - minX + 1
        let rawH = maxY - minY + 1
        let cropH = mode.cropHeight(width: rawW, height: rawH)
        let cropBottom = minY + cropH - 1
        func rowCoverage(_ row: Int) -> Float {
            var count = 0
            for x in minX...maxX where alpha(x, row) > alphaThreshold { count += 1 }
            return Float(count) / Float(rawW)
        }
        func colCoverage(_ col: Int) -> Float {
            var count = 0
            for y in minY...cropBottom where alpha(col, y) > alphaThreshold { count += 1 }
            return Float(count) / Float(cropH)
        }
        let topCov = max(rowCoverage(minY), rowCoverage(min(cropBottom, minY + 1)))
        let leftCov = max(colCoverage(minX), colCoverage(min(maxX, minX + 1)))
        let rightCov = max(colCoverage(maxX), colCoverage(max(minX, maxX - 1)))

        let topCropped = opaque || topCov >= edgeCoverageThreshold
        let leftCropped = opaque || leftCov >= edgeCoverageThreshold
        let rightCropped = opaque || rightCov >= edgeCoverageThreshold

        let placement: AvatarPlacement
        if opaque {
            placement = .coverLeading
        } else if rightCropped && !leftCropped {
            placement = .bottomTrailing
        } else if leftCropped {
            placement = .bottomLeading
        } else {
            placement = .bottomCenterLeading
        }

        let rect = CGRect(x: minX, y: minY, width: rawW, height: cropH)
        let cropped = cg.cropping(to: rect).map { UIImage(cgImage: $0, scale: picture.scale, orientation: .up) } ?? picture
        return AvatarFraming(image: cropped, placement: placement, topCropped: topCropped)
    }
}

private struct StatusView: View {
    let state: CompanionSnapshot
    let avatarMode: WidgetAvatarMode
    let showMeters: Bool
    @Environment(\.widgetFamily) private var family
    var body: some View {
        let framing = AvatarFraming.widget(state, mode: avatarMode)
        Group {
            if family == .systemMedium {
                let trailing = framing?.placement == .bottomTrailing
                HStack(spacing: 0) {
                    if trailing, let framing {
                        details(leadingPad: 16, trailingPad: 10)
                        avatarPanel(framing)
                    } else {
                        if let framing {
                            avatarPanel(framing)
                        } else {
                            Image(systemName: "heart.fill")
                                .font(.largeTitle)
                                .foregroundStyle(.pink)
                                .frame(width: 64)
                                .padding(.leading, 14)
                        }
                        details(leadingPad: framing == nil ? 8 : 10, trailingPad: 16)
                    }
                }
            } else {
                smallHero(framing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .privacySensitive()
    }
    @ViewBuilder private func smallHero(_ framing: AvatarFraming?) -> some View {
        ZStack(alignment: .topLeading) {
            if let framing {
                switch framing.placement {
                case .coverLeading:
                    GeometryReader { proxy in
                        Image(uiImage: framing.image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                            .clipped()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
                    Text(state.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                case .bottomLeading, .bottomTrailing, .bottomCenterLeading:
                    let alignment: Alignment = switch framing.placement {
                    case .bottomLeading: .bottomLeading
                    case .bottomTrailing: .bottomTrailing
                    default: .bottom
                    }
                    Image(uiImage: framing.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                        .padding(.top, 30)
                        .accessibilityHidden(true)
                    Text(state.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "heart.fill").font(.largeTitle).foregroundStyle(.pink)
                    Text(state.name).font(.headline).lineLimit(1)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
    @ViewBuilder private func avatarPanel(_ framing: AvatarFraming) -> some View {
        switch framing.placement {
        case .coverLeading:
            GeometryReader { proxy in
                Image(uiImage: framing.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    .clipped()
            }
            .frame(width: 136)
            .frame(maxHeight: .infinity)
            .accessibilityHidden(true)
        case .bottomLeading, .bottomTrailing, .bottomCenterLeading:
            let alignment: Alignment = switch framing.placement {
            case .bottomLeading: .bottomLeading
            case .bottomTrailing: .bottomTrailing
            default: .bottom
            }
            Image(uiImage: framing.image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 136, maxHeight: .infinity, alignment: alignment)
                .padding(.top, framing.topCropped ? 0 : 6)
                .accessibilityHidden(true)
        }
    }
    private func details(leadingPad: CGFloat, trailingPad: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.name).font(.headline).lineLimit(1)
            if showMeters {
                meter("饱腹", state.hunger, .orange)
                meter("精力", state.energy, .green)
                meter("洁净", state.cleanliness, .blue)
            }
            if !state.outfit.isEmpty {
                Text([widgetAppearanceLabel(state.outfit), state.pose, state.expression].filter { !$0.isEmpty }.map(widgetAppearanceLabel).joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(state.updated, style: .relative).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel("更新于" + state.updated.formatted())
        }
        .padding(.leading, leadingPad)
        .padding(.trailing, trailingPad)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    func meter(_ title: String, _ value: Int, _ color: Color) -> some View {
        HStack {
            Text(title)
            ProgressView(value: Double(value), total: 100).tint(color)
            Text(String(value)).monospacedDigit()
        }.font(.caption2).accessibilityElement(children: .ignore).accessibilityLabel(title + String(value))
    }
}

private struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: CompanionSnapshot.kind, intent: StatusWidgetConfigurationIntent.self, provider: Provider()) { entry in
            Group {
                if let snapshot = entry.snapshot {
                    StatusView(state: snapshot, avatarMode: entry.avatarMode, showMeters: entry.showMeters)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Desket", systemImage: "heart").font(.headline)
                        Text("在设置中开启共享并启动角色").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }.containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(entry.snapshot == nil ? CompanionSnapshot.settingsLink : CompanionSnapshot.link(for: entry.tapAction))
        }.contentMarginsDisabled()
            .configurationDisplayName("陪伴状态").description("查看角色最近一次更新的状态，轻点回到陪伴")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private func liveAccentColor(_ hex: String?) -> Color {
    // Default follows the App's AccentColor dark appearance (#DDD2C4).
    let defaultAccent = Color(red: 0.867, green: 0.824, blue: 0.769)
    guard let hex else { return defaultAccent }
    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("#"), trimmed.count == 7,
        let value = UInt32(trimmed.dropFirst(), radix: 16)
    else { return defaultAccent }
    return Color(
        red: Double((value >> 16) & 0xFF) / 255.0,
        green: Double((value >> 8) & 0xFF) / 255.0,
        blue: Double(value & 0xFF) / 255.0)
}

private func loadLiveAvatar(_ fileName: String?) -> UIImage? {
    guard let url = CompanionSnapshot.liveAvatarURL(fileName),
        let data = try? Data(contentsOf: url)
    else { return nil }
    return UIImage(data: data)
}

private struct LiveAvatarCircle: View {
    let image: UIImage?
    let fallbackSymbol: String
    let accent: Color
    let size: CGFloat
    var progress: Double? = nil

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size, alignment: .top)
                    .background(Color.white.opacity(0.10))
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(accent.opacity(0.20))
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: fallbackSymbol)
                            .font(.system(size: size * 0.48, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                if let progress {
                    Circle()
                        .stroke(accent.opacity(0.24), lineWidth: max(1.5, size * 0.08))
                        .frame(width: size, height: size)
                    Circle()
                        .trim(from: 0, to: min(1, max(0.05, progress)))
                        .stroke(accent, style: StrokeStyle(lineWidth: max(1.5, size * 0.08), lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: size, height: size)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct LiveLockScreenPortrait: View {
    let image: UIImage?
    let fallbackSymbol: String
    let accent: Color

    var body: some View {
        if let image {
            let framing = AvatarFraming.analyze(image, mode: .large)
            Image(uiImage: framing.image)
                .resizable()
                .scaledToFit()
                .frame(width: 58, height: 64, alignment: .bottom)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
        } else {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(accent.opacity(0.18))
                .frame(width: 48, height: 48)
                .overlay {
                    Image(systemName: fallbackSymbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .accessibilityHidden(true)
        }
    }
}

private struct LiveProgressBar: View {
    let progress: Double?
    let step: Int?
    let totalSteps: Int?
    let accent: Color
    let completed: Bool

    var body: some View {
        if let step, let totalSteps, totalSteps > 1, totalSteps <= 12 {
            HStack(spacing: 3) {
                ForEach(1...totalSteps, id: \.self) { idx in
                    Capsule()
                        .fill(idx <= step || completed ? accent : accent.opacity(0.22))
                        .frame(height: 5)
                }
            }
        } else if let progress {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(0.22))
                    Capsule()
                        .fill(accent)
                        .frame(width: max(6, geo.size.width * min(1, max(0, completed ? 1 : progress))))
                }
            }
            .frame(height: 5)
        }
    }
}

private struct TimerWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionTimer.self) { context in
            let accent = liveAccentColor(context.attributes.accentHex)
            let avatar = loadLiveAvatar(context.attributes.avatarFile)
            HStack(spacing: 12) {
                LiveLockScreenPortrait(image: avatar, fallbackSymbol: "heart.fill", accent: accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.attributes.name).font(.headline).lineLimit(1).privacySensitive()
                    Text(context.isStale ? "本次陪伴已结束" : "正在安静陪着你")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                countdown(context)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(minWidth: 74, alignment: .trailing)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .widgetURL(CompanionSnapshot.link)
        } dynamicIsland: { context in
            let accent = liveAccentColor(context.attributes.accentHex)
            let avatar = loadLiveAvatar(context.attributes.avatarFile)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        LiveAvatarCircle(image: avatar, fallbackSymbol: "heart.fill", accent: accent, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(context.attributes.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .privacySensitive()
                            Text(context.isStale ? "陪伴已结束" : "限时陪伴中")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context)
                        .font(.headline)
                        .foregroundStyle(accent)
                        .frame(width: 78, alignment: .trailing)
                        .padding(.trailing, 4)
                        .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.isStale ? "本次陪伴计时已结束" : "正在安静陪着你")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Label("回到对话", systemImage: "bubble.left.and.bubble.right.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(accent.opacity(0.16), in: Capsule())
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                LiveAvatarCircle(image: avatar, fallbackSymbol: "heart.fill", accent: accent, size: 22)
            } compactTrailing: {
                countdown(context)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 46, alignment: .trailing)
            } minimal: {
                LiveAvatarCircle(image: avatar, fallbackSymbol: "heart.fill", accent: accent, size: 22)
            }
            .keylineTint(accent.opacity(0.45))
            .widgetURL(CompanionSnapshot.link)
        }
    }
    @ViewBuilder private func countdown(_ context: ActivityViewContext<CompanionTimer>) -> some View {
        if context.isStale {
            Image(systemName: "checkmark.circle.fill")
        } else {
            Text(timerInterval: context.attributes.started...context.state.deadline, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct ProgressWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionProgress.self) { context in
            let accent = liveAccentColor(context.attributes.accentHex)
            let avatar = context.attributes.kind == .sync ? nil : loadLiveAvatar(context.state.avatarFile)
            let symbol = fallbackSymbol(context.attributes.kind, completed: context.state.completed)
            let ratio = progressRatio(context.attributes.kind, context.state)
            let badge = compactLabel(context.attributes.kind, context.state)
            let showSubtitle = !context.state.subtitle.isEmpty && context.state.subtitle != badge
            HStack(spacing: 12) {
                LiveLockScreenPortrait(image: avatar, fallbackSymbol: symbol, accent: accent)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(context.state.title)
                            .font(.headline)
                            .lineLimit(1)
                            .privacySensitive(context.attributes.kind != .sync)
                        Spacer(minLength: 4)
                        Text(badge)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                    }
                    if showSubtitle {
                        Text(context.state.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !context.state.detail.isEmpty {
                        Text(context.state.detail)
                            .font(.caption)
                            .lineLimit(2)
                            .privacySensitive(context.attributes.kind != .sync)
                    }
                    if context.attributes.kind != .chat && (ratio != nil || context.state.totalSteps != nil) {
                        LiveProgressBar(
                            progress: ratio,
                            step: context.state.step,
                            totalSteps: context.state.totalSteps,
                            accent: accent,
                            completed: context.state.completed)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .widgetURL(context.attributes.kind.link)
        } dynamicIsland: { context in
            let accent = liveAccentColor(context.attributes.accentHex)
            let avatar = context.attributes.kind == .sync ? nil : loadLiveAvatar(context.state.avatarFile)
            let symbol = fallbackSymbol(context.attributes.kind, completed: context.state.completed)
            let ratio = progressRatio(context.attributes.kind, context.state)
            let badge = compactLabel(context.attributes.kind, context.state)
            let showSubtitle = !context.state.subtitle.isEmpty && context.state.subtitle != badge
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        LiveAvatarCircle(
                            image: avatar,
                            fallbackSymbol: symbol,
                            accent: accent,
                            size: 30,
                            progress: context.attributes.kind == .sync ? ratio : nil)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(context.state.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .privacySensitive(context.attributes.kind != .sync)
                            if showSubtitle {
                                Text(context.state.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.leading, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(badge)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.16), in: Capsule())
                        .padding(.trailing, 4)
                        .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !context.state.detail.isEmpty {
                            Text(context.state.detail)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .privacySensitive(context.attributes.kind != .sync)
                        }
                        if context.attributes.kind != .chat && (ratio != nil || context.state.totalSteps != nil) {
                            LiveProgressBar(
                                progress: ratio,
                                step: context.state.step,
                                totalSteps: context.state.totalSteps,
                                accent: accent,
                                completed: context.state.completed)
                        } else if context.state.detail.isEmpty {
                            HStack {
                                Text(actionHint(context.attributes.kind, completed: context.state.completed))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Label(actionLabel(context.attributes.kind), systemImage: symbol)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(accent)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                LiveAvatarCircle(
                    image: avatar,
                    fallbackSymbol: symbol,
                    accent: accent,
                    size: 22,
                    progress: context.attributes.kind == .sync ? ratio : nil)
            } compactTrailing: {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
            } minimal: {
                LiveAvatarCircle(
                    image: avatar,
                    fallbackSymbol: symbol,
                    accent: accent,
                    size: 22,
                    progress: context.attributes.kind == .sync ? ratio : nil)
            }
            .keylineTint(accent.opacity(0.45))
            .widgetURL(context.attributes.kind.link)
        }
    }

    private func fallbackSymbol(_ kind: CompanionProgressKind, completed: Bool) -> String {
        if completed { return "checkmark" }
        return switch kind {
        case .chat: "bubble.left.fill"
        case .group: "person.3.fill"
        case .sync: "arrow.triangle.2.circlepath"
        }
    }

    private func progressRatio(_ kind: CompanionProgressKind, _ state: CompanionProgress.ContentState) -> Double? {
        if kind == .chat { return nil }
        if state.completed { return 1 }
        if let p = state.progress { return min(1, max(0, p)) }
        if let step = state.step, let total = state.totalSteps, total > 0 {
            return min(1, max(0, Double(step) / Double(total)))
        }
        return nil
    }

    private func compactLabel(_ kind: CompanionProgressKind, _ state: CompanionProgress.ContentState) -> String {
        if state.completed {
            return switch kind {
            case .chat: "已回复"
            case .group: "已完成"
            case .sync: "已同步"
            }
        }
        if let step = state.step, let total = state.totalSteps, total > 0 {
            return "\(min(step, total))/\(total)"
        }
        if let p = state.progress {
            return "\(Int((min(1, max(0, p)) * 100).rounded()))%"
        }
        return switch kind {
        case .chat: state.detail.isEmpty ? "思考中" : "回复中"
        case .group: "群聊中"
        case .sync: "同步中"
        }
    }

    private func actionLabel(_ kind: CompanionProgressKind) -> String {
        switch kind {
        case .chat: "回到对话"
        case .group: "查看群聊"
        case .sync: "查看同步"
        }
    }

    private func actionHint(_ kind: CompanionProgressKind, completed: Bool) -> String {
        if completed { return "轻点立即查看" }
        return switch kind {
        case .chat: "正在后台生成回复"
        case .group: "正在依次生成角色发言"
        case .sync: "正在与电脑同步"
        }
    }
}
