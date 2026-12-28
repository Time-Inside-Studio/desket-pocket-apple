import SwiftUI

private struct ChangelogItem: Identifiable {
    let id: String
    let kind: String
    let text: String
}

private let changelogItems = [
    ChangelogItem(id: "modelService", kind: "新增", text: "changelog_entry_model_service"),
    ChangelogItem(id: "adult", kind: "新增", text: "changelog_entry_adult"),
    ChangelogItem(id: "replySpeed", kind: "新增", text: "changelog_entry_reply_speed"),
    ChangelogItem(id: "sessions", kind: "新增", text: "changelog_entry_sessions"),
    ChangelogItem(id: "inbox", kind: "新增", text: "changelog_entry_inbox"),
    ChangelogItem(id: "reality", kind: "新增", text: "changelog_entry_reality"),
    ChangelogItem(id: "tokens", kind: "新增", text: "changelog_entry_tokens"),
    ChangelogItem(id: "intro", kind: "优化", text: "changelog_entry_intro"),
    ChangelogItem(id: "localization", kind: "优化", text: "changelog_entry_localization"),
    ChangelogItem(id: "widgetSettings", kind: "优化", text: "changelog_entry_widget_settings"),
    ChangelogItem(id: "timedCompanion", kind: "移除", text: "changelog_entry_timed_companion"),
]

private extension ChangelogItem {
    var kindColor: Color {
        switch kind {
        case "新增": .green
        case "优化": .blue
        case "移除": .red
        default: .orange
        }
    }
}

struct ChangelogPage: View {
    var body: some View {
        Form {
            Section {
                Text("changelog_intro")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LabeledContent("changelog_current", value: "v0.1.3-dev → v0.1.4-dev")
                LabeledContent("changelog_date_label", value: "2026-12-28")
            }

            Section("changelog_current") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(changelogItems) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(LocalizedStringKey(item.kind))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(item.kindColor)
                                .frame(minWidth: 36, alignment: .leading)
                            Text(LocalizedStringKey(item.text))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 3)
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
    }
}
