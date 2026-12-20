import ActivityKit
import SwiftUI
import WidgetKit

@main
struct CompanionWidgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        TimerWidget()
    }
}

private struct Entry: TimelineEntry {
    let snapshot: CompanionSnapshot?
    let date = Date.now
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry {
        Entry(
            snapshot: CompanionSnapshot(
                name: "Desket", hunger: 75, energy: 83, cleanliness: 84, avatar: nil, updated: .now))
    }
    private func read() -> Entry {
        guard let url = CompanionSnapshot.file, let data = try? Data(contentsOf: url) else {
            return Entry(snapshot: nil)
        }
        return Entry(snapshot: try? JSONDecoder().decode(CompanionSnapshot.self, from: data))
    }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : read())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [read()], policy: .never))
    }
}

private struct StatusView: View {
    let state: CompanionSnapshot
    @Environment(\.widgetFamily) private var family
    var body: some View {
        HStack(spacing: 12) {
            if family == .systemMedium {
                if let data = state.avatar, let picture = UIImage(data: data) {
                    Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: 106).accessibilityHidden(true)
                } else {
                    Image(systemName: "heart.fill").font(.largeTitle).foregroundStyle(.pink)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(state.name).font(.headline).lineLimit(1)
                meter("饱腹", state.hunger, .orange)
                meter("精力", state.energy, .green)
                meter("洁净", state.cleanliness, .blue)
                Text(state.updated, style: .relative).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityLabel("更新于" + state.updated.formatted())
            }
        }.privacySensitive()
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
        StaticConfiguration(kind: CompanionSnapshot.kind, provider: Provider()) { entry in
            Group {
                if let snapshot = entry.snapshot {
                    StatusView(state: snapshot)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Desket", systemImage: "heart").font(.headline)
                        Text("在设置中开启共享并启动角色").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.containerBackground(.fill.tertiary, for: .widget).widgetURL(CompanionSnapshot.link)
        }.configurationDisplayName("陪伴状态").description("查看角色最近一次更新的状态，轻点回到陪伴。")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct TimerWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CompanionTimer.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "heart.fill").foregroundStyle(.pink).font(.title)
                VStack(alignment: .leading) {
                    Text(context.attributes.name).font(.headline).lineLimit(1).privacySensitive()
                    Text(context.isStale ? "本次计时已结束" : "限时陪伴").foregroundStyle(.secondary)
                }
                Spacer()
                countdown(context).font(.title2).frame(width: 108)
            }.padding().widgetURL(CompanionSnapshot.link)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.name, systemImage: "heart.fill").lineLimit(1).privacySensitive()
                }
                DynamicIslandExpandedRegion(.trailing) { countdown(context).frame(width: 86) }
                DynamicIslandExpandedRegion(.bottom) {
                    Label(context.isStale ? "本次计时已结束" : "回到对话", systemImage: "bubble.left.and.bubble.right")
                }
            } compactLeading: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            } compactTrailing: {
                countdown(context).font(.caption2).frame(width: 46)
            } minimal: {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }.widgetURL(CompanionSnapshot.link)
        }
    }
    @ViewBuilder private func countdown(_ context: ActivityViewContext<CompanionTimer>) -> some View {
        if context.isStale {
            Image(systemName: "checkmark")
        } else {
            Text(timerInterval: context.attributes.started...context.state.deadline, countsDown: true).monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}
