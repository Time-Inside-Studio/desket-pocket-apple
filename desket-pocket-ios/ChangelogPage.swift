import SwiftUI

private struct ChangelogItem: Identifiable {
    let id: String
    let kind: String
    let text: String
}

private let changelogItems = [
    ChangelogItem(id: "history", kind: "新增", text: "changelog_entry_history"),
    ChangelogItem(id: "model", kind: "新增", text: "changelog_entry_model"),
    ChangelogItem(id: "care", kind: "新增", text: "changelog_entry_care"),
    ChangelogItem(id: "widget", kind: "新增", text: "changelog_entry_widget"),
    ChangelogItem(id: "group", kind: "优化", text: "changelog_entry_group"),
    ChangelogItem(id: "brand", kind: "优化", text: "changelog_entry_brand"),
    ChangelogItem(id: "floating", kind: "修复", text: "changelog_entry_floating"),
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
                LabeledContent("changelog_current", value: "v0.1.2-dev → v0.1.3-dev")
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
