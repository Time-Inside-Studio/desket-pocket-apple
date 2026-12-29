import SwiftUI

struct StoryChoiceItem: Identifiable, Hashable {
    let id: String
    let key: String
    let label: String
    let route: String
    let name: String
    let related: Bool
    let highlight: String
}

func formatStoryLabel(_ raw: String) -> String {
    raw.replacingOccurrences(of: " · ", with: " / ")
}

extension Pocket {
    var storyChoices: [StoryChoiceItem] {
        view.rows("storyChoices").map { row in
            StoryChoiceItem(
                id: row.string("id"),
                key: row.string("key"),
                label: formatStoryLabel(row.string("label")),
                route: row.string("route"),
                name: row.string("name"),
                related: row.flag("related"),
                highlight: row.string("highlight")
            )
        }
    }

    var storyError: String {
        view.string("storyError")
    }

    var activeStoryKey: String? {
        let key = view.object("session").string("storyKey")
        return key.isEmpty ? nil : key
    }

    var hasStoryTimeline: Bool {
        !storyChoices.isEmpty || !storyError.isEmpty || activeStoryKey != nil
    }

    func selectStory(_ key: String?) {
        let sessionID = view.object("session").string("id")
        guard !sessionID.isEmpty else { return }
        if let key, !key.isEmpty {
            command("session.story", ["id": sessionID, "key": key])
        } else {
            command("session.story", ["id": sessionID, "key": NSNull()])
        }
    }
}

struct StoryTimelineStrip: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Binding var expanded: Bool

    @State private var showAll = false

    private var choices: [StoryChoiceItem] { app.storyChoices }
    private var selectedKey: String? { app.activeStoryKey }
    private var current: StoryChoiceItem? { choices.first { $0.key == selectedKey } }
    private var unavailable: Bool { !app.storyError.isEmpty || (selectedKey != nil && current == nil) }
    private var hasRelated: Bool { choices.contains { $0.related } }
    private var effectiveAll: Bool { !hasRelated || showAll }
    private var visible: [StoryChoiceItem] { effectiveAll ? choices : choices.filter { $0.related } }

    var body: some View {
        if choices.isEmpty && !unavailable {
            EmptyView()
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(reducedMotion ? nil : .snappy(duration: 0.22)) {
                            expanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: current != nil ? "flag.fill" : "cup.and.saucer")
                                .font(.caption.weight(.semibold))
                            Text(current?.name ?? (unavailable ? "故事进度不可用" : "日常陪伴"))
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(pillBackground, in: Capsule())
                        .foregroundStyle(pillForeground)
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    current != nil ? themeAccent.opacity(0.35) : Color.primary.opacity(0.10),
                                    lineWidth: 1
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(app.busy)
                    .guideTarget("story-timeline-pill")
                    .accessibilityLabel("故事进度")

                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(unavailable ? .red : .secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    InfoTip(
                        title: "故事进度",
                        detail: "选择对话所处的原作剧情阶段，角色只会知道当前所选进度之前发生的事，避免剧透或人设错位。剧情对话与日常长期记忆互相隔离"
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)

                if expanded {
                    railBody
                        .transition(reducedMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }

                Divider().opacity(0.45)
            }
            .onAppear {
                if !hasRelated { showAll = true }
            }
        }
    }

    private var pillBackground: Color {
        if current != nil { return themeAccent.opacity(0.16) }
        if unavailable { return Color.red.opacity(0.14) }
        return Color.secondary.opacity(0.12)
    }

    private var pillForeground: Color {
        if current != nil { return themeAccent }
        if unavailable { return .red }
        return .primary
    }

    private var statusText: String {
        if unavailable { return app.storyError.isEmpty ? "请检查角色包与合集包" : app.storyError }
        if let current { return current.route }
        return "故事进度"
    }

    private var railBody: some View {
        let selectedIndex = visible.firstIndex { $0.key == selectedKey } ?? -1
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if hasRelated {
                    Picker("故事线筛选", selection: $showAll) {
                        Text("\(app.current?.name ?? app.view.string("name"))线").tag(false)
                        Text("全部").tag(true)
                    }
                    .pickerStyle(.segmented)
                } else {
                    Text("故事进度")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Button {
                    if selectedKey != nil { app.selectStory(nil) }
                } label: {
                    Label("日常陪伴", systemImage: "cup.and.saucer")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            selectedKey == nil ? themeAccent.opacity(0.16) : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .foregroundStyle(selectedKey == nil ? themeAccent : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(app.busy)
            }
            .padding(.horizontal, 12)

            if !visible.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(visible.enumerated()), id: \.element.key) { index, item in
                                let isSelected = item.key == selectedKey
                                let isPassed = selectedIndex >= 0 && index < selectedIndex
                                Button {
                                    if !app.busy && !isSelected {
                                        app.selectStory(item.key)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(
                                                    isSelected
                                                        ? themeAccent
                                                        : isPassed
                                                            ? themeAccent.opacity(0.45)
                                                            : Color.secondary.opacity(0.35)
                                                )
                                                .frame(width: isSelected ? 8 : 6, height: isSelected ? 8 : 6)
                                            Text(item.route)
                                                .font(.caption2)
                                                .foregroundStyle(isSelected ? themeAccent : .secondary)
                                                .lineLimit(1)
                                        }
                                        Text(item.name)
                                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(minWidth: 100, maxWidth: 176, alignment: .leading)
                                    .background(
                                        isSelected
                                            ? themeAccent.opacity(0.14)
                                            : isPassed
                                                ? themeAccent.opacity(0.06)
                                                : Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? themeAccent : Color.primary.opacity(0.10),
                                                lineWidth: isSelected ? 1.5 : 1
                                            )
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(item.key)
                                .disabled(app.busy)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .onAppear {
                        if let selectedKey, visible.contains(where: { $0.key == selectedKey }) {
                            proxy.scrollTo(selectedKey, anchor: .center)
                        }
                    }
                    .onChange(of: selectedKey) { _, next in
                        if let next, visible.contains(where: { $0.key == next }) {
                            withAnimation(reducedMotion ? nil : .snappy) {
                                proxy.scrollTo(next, anchor: .center)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                if unavailable {
                    Text(app.storyError.isEmpty ? "故事进度暂不可用，请检查角色包与合集包" : app.storyError)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer()
                    if selectedKey != nil {
                        Button("切回日常陪伴") { app.selectStory(nil) }
                            .font(.caption.weight(.medium))
                            .disabled(app.busy)
                    }
                } else if let current {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(themeAccent)
                            .lineLimit(1)
                        if !current.highlight.isEmpty {
                            Text(current.highlight)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if !effectiveAll && !current.related {
                        Button("查看全部进度") { showAll = true }
                            .font(.caption.weight(.medium))
                    }
                } else {
                    Text("日常陪伴：不受原作剧情阶段限制，按当前日常相处状态自由聊天")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.06))
    }
}
