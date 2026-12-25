import SwiftUI

enum GuideTask: String, CaseIterable {
    case home
    case companion
    case story
    case settings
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

    init() {
        let defaults = UserDefaults.standard
        skipped = defaults.bool(forKey: Self.skippedKey)
        dismissed = Set(defaults.stringArray(forKey: Self.dismissedKey) ?? [])
    }

    func isEligible(_ task: GuideTask) -> Bool {
        !skipped && !dismissed.contains(task.rawValue)
    }

    func startIfEligible(_ task: GuideTask, steps: [GuideStep]) {
        guard !steps.isEmpty, isEligible(task) else { return }
        if let activeTask, activeTask != task { return }
        if activeTask == task { return }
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
        activeTask = nil
        activeSteps = []
        stepIndex = 0
    }

    func skipAll() {
        skipped = true
        UserDefaults.standard.set(true, forKey: Self.skippedKey)
        activeTask = nil
        activeSteps = []
        stepIndex = 0
    }

    func replayAll() {
        skipped = false
        dismissed = []
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: Self.skippedKey)
        defaults.set([String](), forKey: Self.dismissedKey)
        activeTask = nil
        activeSteps = []
        stepIndex = 0
    }
}

nonisolated struct GuideTargetPreferenceKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension View {
    func guideTarget(_ id: String) -> some View {
        anchorPreference(key: GuideTargetPreferenceKey.self, value: .bounds) { [id: $0] }
    }

    func guideSpotlightOverlay(controller: GuideController, suppressed: Bool = false) -> some View {
        overlayPreferenceValue(GuideTargetPreferenceKey.self) { anchors in
            GuideSpotlightOverlay(controller: controller, anchors: anchors, suppressed: suppressed)
        }
    }
}

private struct GuideSpotlightOverlay: View {
    let controller: GuideController
    let anchors: [String: Anchor<CGRect>]
    let suppressed: Bool

    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        GeometryReader { geo in
            if !suppressed,
                controller.activeTask != nil,
                controller.stepIndex < controller.activeSteps.count,
                let step = Optional(controller.activeSteps[controller.stepIndex]),
                let anchor = anchors[step.targetID]
            {
                let rawRect = geo[anchor]
                let padded = rawRect.insetBy(dx: -6, dy: -6)
                let cutout = CGRect(
                    x: max(4, padded.minX),
                    y: max(4, padded.minY),
                    width: max(1, min(geo.size.width - 8, padded.width)),
                    height: max(1, min(geo.size.height - 8, padded.height))
                )
                let spaceBelow = geo.size.height - cutout.maxY
                let spaceAbove = cutout.minY
                let placeBelow = spaceBelow >= spaceAbove || spaceBelow >= 220
                let cardWidth = min(350, max(240, geo.size.width - 32))
                let cardCenterX = min(
                    max(16 + cardWidth / 2, cutout.midX),
                    geo.size.width - 16 - cardWidth / 2
                )
                let arrowOffsetX = min(max(24, cutout.midX - (cardCenterX - cardWidth / 2)), cardWidth - 24)

                ZStack(alignment: .topLeading) {
                    // Dimmed scrim with rounded cutout hole
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addRoundedRect(in: cutout, cornerSize: CGSize(width: 16, height: 16))
                    }
                    .fill(Color.black.opacity(0.60), style: FillStyle(eoFill: true))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        controller.dismissCurrent()
                    }

                    // Highlight ring
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white, lineWidth: 2)
                        .overlay {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(themeAccent.opacity(0.8), lineWidth: 3)
                                .padding(-3)
                        }
                        .frame(width: cutout.width, height: cutout.height)
                        .position(x: cutout.midX, y: cutout.midY)
                        .allowsHitTesting(false)

                    // Floating callout card
                    VStack(spacing: 0) {
                        if placeBelow {
                            GuideCaret(pointingUp: true)
                                .fill(Color.pocketBackground)
                                .frame(width: 16, height: 8)
                                .offset(x: arrowOffsetX - cardWidth / 2)
                        }

                        calloutCard(step: step)
                            .frame(width: cardWidth)

                        if !placeBelow {
                            GuideCaret(pointingUp: false)
                                .fill(Color.pocketBackground)
                                .frame(width: 16, height: 8)
                                .offset(x: arrowOffsetX - cardWidth / 2)
                        }
                    }
                    .frame(width: cardWidth)
                    .position(
                        x: cardCenterX,
                        y: placeBelow
                            ? min(geo.size.height - 120, cutout.maxY + 110)
                            : max(120, cutout.minY - 110)
                    )
                }
                .transition(reducedMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: controller.stepIndex)
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.2), value: controller.activeTask)
    }

    private func calloutCard(step: GuideStep) -> some View {
        let total = controller.activeSteps.count
        let index = controller.stepIndex
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("\(index + 1) / \(total)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(themeAccent.opacity(0.16), in: Capsule())
                    .foregroundStyle(themeAccent)

                Text(step.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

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

            HStack {
                if index > 0 {
                    Button("上一步") {
                        controller.previous()
                    }
                    .buttonStyle(.borderless)
                } else {
                    Button("跳过引导") {
                        controller.skipAll()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                Button(index + 1 < total ? "下一步" : "完成引导") {
                    controller.next()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(Color.pocketBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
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
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}
