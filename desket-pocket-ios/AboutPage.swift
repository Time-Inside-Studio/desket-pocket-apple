import SwiftUI

enum AppVersionInfo {
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.1-dev"
    }

    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "2"
    }

    static var desketCoreDisplay: String {
        guard let url = Bundle.main.url(forResource: "vendor", withExtension: "json")
            ?? Bundle.main.url(forResource: "vendor", withExtension: "json", subdirectory: "Runtime"),
            let data = try? Data(contentsOf: url),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return "0.1.0-dev"
        }
        let version = (object["coreVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (version?.isEmpty == false ? version! : "0.1.0-dev")
        let snapshot = (object["worktreeSnapshot"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let coreSha = (object["coreSha256"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let commit = (object["coreCommit"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !snapshot.isEmpty, !coreSha.isEmpty {
            return "\(base) (dev-\(String(coreSha.prefix(7))))"
        }
        if !commit.isEmpty {
            return "\(base) (\(String(commit.prefix(7))))"
        }
        return base
    }
}

struct AboutPage: View {
    @Environment(Pocket.self) private var app
    @Environment(\.themeAccent) private var themeAccent

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                        Image("desket_icon")
                            .resizable()
                            .scaledToFit()
                            .padding(8)
                    }
                    .frame(width: 64, height: 64)
                    .shadow(color: themeAccent.opacity(0.12), radius: 8, y: 3)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Image("desket_pocket_wordmark")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 22)
                            .accessibilityLabel("Desket Pocket")
                        Text("Time Inside Studio")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(Color.clear)

            Section("版本信息") {
                LabeledContent("应用版本", value: AppVersionInfo.shortVersion)
                    .monospacedDigit()
                LabeledContent("构建号", value: AppVersionInfo.buildNumber)
                    .monospacedDigit()
                LabeledContent("Desket Core", value: AppVersionInfo.desketCoreDisplay)
                    .monospacedDigit()
            }
        }
        .scrollContentBackground(.hidden)
    }
}
