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
            return "\(base) · dev-\(String(coreSha.prefix(7)))"
        }
        if !commit.isEmpty {
            return "\(base) · \(String(commit.prefix(7)))"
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
                    Image("desket_icon")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: themeAccent.opacity(0.18), radius: 10, y: 4)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Desket Pocket")
                            .font(.title2.weight(.semibold))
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

            Section {
                Button("重播品牌开场动画", systemImage: "play.circle") {
                    app.replayBrandIntro = true
                }
            }
        }
        .scrollContentBackground(.hidden)
    }
}
