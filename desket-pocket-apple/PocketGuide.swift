import SwiftUI
#if os(iOS)
import UIKit
#endif

enum GuideTask: String, CaseIterable, Identifiable {
    case home
    case companion
    case story
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .home: "首页引导"
        case .companion: "陪伴页引导"
        case .story: "互动与剧情引导"
        case .settings: "设置页引导"
        }
    }
}

struct GuideStep: Equatable {
    let targetID: String
    let title: String
    let body: String
}

@Observable
final class GuideController {
    private static let skippedKey = "pocket.guide.skipped"
    private static let dismissedKey = "pocket.guide.dismissed"

    var skipped: Bool
    var dismissed: Set<String>
    var activeTask: GuideTask?
    var activeSteps: [GuideStep] = []
    var stepIndex: Int = 0
    var targets: [String: CGRect] = [:]
    var activeSheet: Bool = false

    func cancel(_ task: GuideTask) {
        guard activeTask == task else { return }
        reset()
    }

    private func reset() {
        activeSheet = false
        activeTask = nil
        activeSteps = []
        stepIndex = 0
    }

    init() {
        let defaults = UserDefaults.standard
        skipped = defaults.bool(forKey: Self.skippedKey)
        dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
    }

    func isEligible(_ task: GuideTask) -> Bool {
        !skipped && !dismissed.contains(task.rawValue)
    }

    func startIfEligible(_ task: GuideTask, steps: [GuideStep], inSheet: Bool = false) {
        guard !steps.isEmpty, isEligible(task) else { return }
        guard activeTask == nil else { return }
        activeSheet = inSheet
        activeTask = task
        activeSteps = steps
        stepIndex = 0
    }

    func next() {
        guard let task = activeTask else { return }
        if stepIndex + 1 < activeSteps.count {
            stepIndex += 1
        } else {
            dismiss(task)
        }
    }

    func previous() {
        if stepIndex > 0 {
            stepIndex -= 1
        }
    }

    func dismissCurrent() {
        guard let task = activeTask else { return }
        dismiss(task)
    }

    private func dismiss(_ task: GuideTask) {
        dismissed.insert(task.rawValue)
        UserDefaults.standard.set(Array(dismissed), forKey: Self.dismissedKey)
        reset()
    }

    func skipAll() {
        skipped = true
        UserDefaults.standard.set(true, forKey: Self.skippedKey)
        reset()
    }

    func replayAll() {
        skipped = false
        dismissed = []
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: Self.skippedKey)
        defaults.set([String](), forKey: Self.dismissedKey)
        reset()
    }

    func setTaskVisible(_ task: GuideTask, visible: Bool) {
        let defaults = UserDefaults.standard
        if visible {
            var next = skipped ? Set(GuideTask.allCases.map(\.rawValue)) : dismissed
            next.remove(task.rawValue)
            skipped = false
            dismissed = next
            defaults.set(false, forKey: Self.skippedKey)
            defaults.set(Array(next), forKey: Self.dismissedKey)
        } else {
            dismissed.insert(task.rawValue)
            defaults.set(Array(dismissed), forKey: Self.dismissedKey)
            cancel(task)
        }
    }
}

private struct GuideTarget: ViewModifier {
    let id: String
    @Environment(GuideController.self) private var guide
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { rect in
                frame = rect
                guide.targets[id] = rect
            }
            .onAppear { if !frame.isEmpty { guide.targets[id] = frame } }
            .onDisappear {
                if guide.targets[id] == frame { guide.targets[id] = nil }
            }
    }
}

extension View {
    func guideTarget(_ id: String) -> some View {
        modifier(GuideTarget(id: id))
    }

    #if os(iOS)
    func guideToolbarTarget(_ id: String, enabled: Bool = true) -> some View {
        background { if enabled { GuideToolbarProbe(id: id) } }
    }
    #else
    func guideToolbarTarget(_ id: String, enabled: Bool = true) -> some View {
        background { if enabled { Color.clear.guideTarget(id) } }
    }
    #endif

    func guideSpotlightOverlay(controller: GuideController, suppressed: Bool = false, inSheet: Bool = false) -> some View {
        overlay { GuideSpotlightOverlay(controller: controller, suppressed: suppressed || controller.activeSheet != inSheet) }
    }
}

#if os(iOS)
// A toolbar item is hosted outside the NavigationStack's SwiftUI coordinate space.
private struct GuideToolbarProbe: UIViewRepresentable {
    let id: String
    @Environment(GuideController.self) private var guide

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.id = id
        view.guide = guide
        return view
    }

    func updateUIView(_ view: Probe, context: Context) {
        // A navigation transition can move the bar without laying out its label again.
        if guide.activeSteps.indices.contains(guide.stepIndex), guide.activeSteps[guide.stepIndex].targetID == id {
            view.publishFrame()
        }
    }

    final class Probe: UIView {
        weak var guide: GuideController?
        var id = ""
        private var lastFrame: CGRect = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            publishFrame()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            publishFrame()
        }

        func publishFrame() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let guide else { return }
                guard let window, !bounds.isEmpty else {
                    if guide.targets[id] == lastFrame { guide.targets[id] = nil }
                    return
                }
                let rect = convert(bounds, to: window)
                lastFrame = rect
                if guide.targets[id] != rect { guide.targets[id] = rect }
            }
        }
    }
}
#endif

private struct GuideSpotlightOverlay: View {
    let controller: GuideController
    let suppressed: Bool
    @State private var cardHeight: CGFloat = 0
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { geo in
            if !suppressed, controller.activeSteps.indices.contains(controller.stepIndex) {
                let step = controller.activeSteps[controller.stepIndex]
                let bounds = CGRect(origin: .zero, size: geo.size)
                let origin = geo.frame(in: .global).origin
                let target = controller.targets[step.targetID]?.offsetBy(dx: -origin.x, dy: -origin.y)
                let visible = target?.intersection(bounds) ?? .null
                let cutout = visible.isEmpty ? CGRect.null : visible.insetBy(dx: -6, dy: -6).intersection(bounds)
                let insets = geo.safeAreaInsets
                ZStack(alignment: .topLeading) {
                    // Draw both shapes in the same space. Only the scrim extends past the safe area.
                    Path { path in
                        path.addRect(CGRect(x: -insets.leading, y: -insets.top,
                            width: bounds.width + insets.leading + insets.trailing,
                            height: bounds.height + insets.top + insets.bottom))
                        if !cutout.isEmpty {
                            path.addRoundedRect(in: cutout, cornerSize: CGSize(width: 16, height: 16))
                        }
                    }
                    .fill(Color.black.opacity(opaque ? 0.78 : 0.55), style: FillStyle(eoFill: true))
                    .contentShape(Rectangle())
                    .onTapGesture { controller.dismissCurrent() }
                    .accessibilityHidden(true)

                    if !cutout.isEmpty {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(.white, lineWidth: 2)
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(themeAccent, lineWidth: 2)
                                    .padding(-2)
                            }
                            .frame(width: cutout.width, height: cutout.height)
                            .position(x: cutout.midX, y: cutout.midY)
                            .allowsHitTesting(false)
                    }
                    callout(step: step, target: cutout, bounds: bounds)
                }
                .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
                .transition(.opacity)
            }
        }
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: controller.stepIndex)
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: controller.activeTask)
    }

    private func callout(step: GuideStep, target: CGRect, bounds: CGRect) -> some View {
        let width = min(350, max(1, bounds.width - 32))
        let above = target.minY - 12
        let below = bounds.height - target.maxY - 12
        let placeBelow = below >= above
        let available = max(above, below) - 12
        let attached = !target.isEmpty && available >= 160
        let center = attached ? min(max(16 + width / 2, target.midX), bounds.width - 16 - width / 2) : bounds.midX
        let arrow = attached ? min(max(24, target.midX - center + width / 2), width - 24) : 0
        let height = attached ? available : max(1, bounds.height - 32)
        let top = attached && placeBelow ? target.maxY + 12 : 0
        let bottom = attached && !placeBelow ? target.minY - 12 : bounds.height
        return ScrollView {
            calloutCard(step: step)
                .frame(width: width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
        }
        .id(step.targetID)
        .scrollDisabled(cardHeight <= height)
        .scrollIndicators(.visible)
        .frame(width: width, height: min(height, cardHeight > 0 ? cardHeight : height))
        .background(Color.pocketBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12))
                .allowsHitTesting(false)
        }
        .overlay(alignment: placeBelow ? .top : .bottom) {
            if attached {
                GuideCaret(pointingUp: placeBelow)
                    .fill(Color.pocketBackground)
                    .frame(width: 16, height: 8)
                    .offset(x: arrow - width / 2, y: placeBelow ? -8 : 8)
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        .frame(height: bottom - top, alignment: attached ? (placeBelow ? .top : .bottom) : .center)
        .offset(x: center - width / 2, y: top)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { controller.dismissCurrent() }
    }

    private func calloutCard(step: GuideStep) -> some View {
        let total = controller.activeSteps.count
        let index = controller.stepIndex
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: textSize.isAccessibilitySize ? .top : .center, spacing: 8) {
                if total > 1 && !textSize.isAccessibilitySize {
                    progress(index: index, total: total)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if total > 1 && textSize.isAccessibilitySize {
                        progress(index: index, total: total)
                    }
                    Text(step.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                TooltipIconButton(title: "关闭这条提示", systemImage: "xmark") {
                    controller.dismissCurrent()
                }
                .foregroundStyle(.secondary)
            }

            Text(step.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack { actions(index: index, total: total) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 8) { actions(index: index, total: total) }
            }
            .padding(.top, 2)
        }
        .padding(16)
    }

    private func progress(index: Int, total: Int) -> some View {
        Text("\(index + 1) / \(total)")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(themeAccent.opacity(0.16), in: Capsule())
            .foregroundStyle(themeAccent)
    }

    @ViewBuilder private func actions(index: Int, total: Int) -> some View {
        if index > 0 {
            Button("上一步") { controller.previous() }
                .buttonStyle(.borderless)
        } else {
            Button("跳过引导") { controller.skipAll() }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button { controller.next() } label: {
            Text(index + 1 < total ? "下一步" : "完成引导")
                .font(.body.weight(.medium))
                .foregroundStyle(Color.pocketBackground)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(Color.primary, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private nonisolated struct GuideCaret: Shape {
    let pointingUp: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointingUp {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

struct GuideHelpSection: View {
    @Environment(GuideController.self) private var guide
    let onReplay: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("操作引导")
                    .font(.subheadline.weight(.semibold))
                Text("重新查看首页、陪伴画布、故事进度与设置引导，保留已安装资源与记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if !guide.skipped {
                    Button("跳过全部引导") {
                        guide.skipAll()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新查看操作引导") {
                    guide.replayAll()
                    onReplay()
                }
                .buttonStyle(.themeProminent)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}
