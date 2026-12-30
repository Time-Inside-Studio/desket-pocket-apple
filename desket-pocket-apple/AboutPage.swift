import CryptoKit
import SwiftUI
import UIKit

enum AppVersionInfo {
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.0-beta"
    }

    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "6"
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

private struct AboutRepository: Identifiable {
    let id: String
    let label: String
    let display: String
    let url: URL
}

private struct AboutPerson: Identifiable {
    var id: String { github }
    let name: String
    let github: String
    let email: String
    let profileURL: URL
    var role: String? = nil
    var showEmail: Bool = true
}

private struct AboutOpenSourceProject: Identifiable {
    var id: String { name }
    let name: String
    let url: URL
}

private enum AboutCredits {
    static let repositories: [AboutRepository] = [
        AboutRepository(
            id: "core",
            label: "Desket Core",
            display: "Time-Inside-Studio/desket-core",
            url: URL(string: "https://github.com/Time-Inside-Studio/desket-core")!
        ),
        AboutRepository(
            id: "pc",
            label: "Desket (for Windows / macOS)",
            display: "Time-Inside-Studio/desket",
            url: URL(string: "https://github.com/Time-Inside-Studio/desket")!
        ),
        AboutRepository(
            id: "pocket-android",
            label: "Desket Pocket (for Android)",
            display: "Time-Inside-Studio/desket-pocket-android",
            url: URL(string: "https://github.com/Time-Inside-Studio/desket-pocket-android")!
        ),
        AboutRepository(
            id: "pocket-apple",
            label: "Desket Pocket (for iOS / iPadOS)",
            display: "Time-Inside-Studio/desket-pocket-apple",
            url: URL(string: "https://github.com/Time-Inside-Studio/desket-pocket-apple")!
        ),
    ]

    static let authors: [AboutPerson] = [
        AboutPerson(
            name: "霜叶渔火",
            github: "shuangyeyuhuo",
            email: "colour_sy@qq.com",
            profileURL: URL(string: "https://github.com/shuangyeyuhuo")!,
            role: "初版文治桌宠 & 产品设计"
        ),
        AboutPerson(
            name: "玖叁",
            github: "colour93",
            email: "x@fur93.icu",
            profileURL: URL(string: "https://github.com/colour93")!,
            role: "工程化开发"
        ),
        AboutPerson(
            name: "阿泰",
            github: "torahiko",
            email: "srkgou@gmail.com",
            profileURL: URL(string: "https://github.com/torahiko")!,
            role: "协助开发"
        ),
    ]

    static let specialThanks: [AboutPerson] = [
        AboutPerson(
            name: "Kaito",
            github: "Ishikawa-Kaito",
            email: "x@ikaito.icu",
            profileURL: URL(string: "https://github.com/Ishikawa-Kaito")!,
            showEmail: false
        ),
    ]

    static let deepTesters: [String] = ["Kaito", "Adrain", "Emergence", "懷念", "熊岂"]

    static let testers: [String] = ["咲伊", "小恨同学", "天门冬氨酸", "接與", "浣", "a9", "黯"]

    // Sorted by total Afdian support amount descending; usernames only.
    static let afdianSupporters: [String] = [
        "香草草莓蛋糕",
        "百里胖胖",
        "TIGERni",
        "ink",
        "幕晨",
        "打个盹儿工作室",
        "江屿",
    ]

    static let openSourceProjects: [AboutOpenSourceProject] = [
        AboutOpenSourceProject(name: "SwiftUI", url: URL(string: "https://developer.apple.com/xcode/swiftui")!),
        AboutOpenSourceProject(name: "Swift", url: URL(string: "https://www.swift.org")!),
        AboutOpenSourceProject(name: "JavaScriptCore", url: URL(string: "https://developer.apple.com/documentation/javascriptcore")!),
        AboutOpenSourceProject(name: "CryptoKit", url: URL(string: "https://developer.apple.com/documentation/cryptokit")!),
    ]
}

private actor AboutAvatarCache {
    static let shared = AboutAvatarCache()

    private let cacheTTL: TimeInterval = 7 * 24 * 60 * 60
    private let maxAvatarBytes = 512 * 1024
    private let memory = NSCache<NSString, UIImage>()

    private var cacheDirectory: URL? {
        guard let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = root.appendingPathComponent("AboutAvatars", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fileURL(for github: String) -> URL? {
        cacheDirectory?.appendingPathComponent("\(github.lowercased()).img")
    }

    private static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func downloadImage(from url: URL) async -> Data? {
        if url.host == "github.com" {
            return try? await GithubAccess.shared.data(from: url)
        }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 6)
        request.setValue("Desket-Pocket-Apple", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            guard !data.isEmpty, data.count <= maxAvatarBytes else {
                return nil
            }
            if let contentType = http.value(forHTTPHeaderField: "Content-Type"),
               !contentType.lowercased().hasPrefix("image/") {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    func load(for person: AboutPerson) async -> UIImage? {
        let key = person.github as NSString
        if let cached = memory.object(forKey: key) {
            return cached
        }

        let diskURL = fileURL(for: person.github)
        let staleData = diskURL.flatMap { try? Data(contentsOf: $0) }
        if let diskURL, let staleData,
           let attrs = try? FileManager.default.attributesOfItem(atPath: diskURL.path),
           let modified = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < cacheTTL,
           let image = UIImage(data: staleData) {
            memory.setObject(image, forKey: key)
            return image
        }

        var candidateURLs: [URL] = []
        let normalizedEmail = person.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalizedEmail.isEmpty {
            let hash = Self.sha256Hex(normalizedEmail)
            if let url = URL(string: "https://www.gravatar.com/avatar/\(hash)?s=128&d=404") {
                candidateURLs.append(url)
            }
        }
        if let encodedGithub = person.github.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "https://github.com/\(encodedGithub).png?size=128") {
            candidateURLs.append(url)
        }

        for url in candidateURLs {
            if let data = await downloadImage(from: url), let image = UIImage(data: data) {
                if let diskURL {
                    try? data.write(to: diskURL, options: .atomic)
                }
                memory.setObject(image, forKey: key)
                return image
            }
        }

        if let staleData, let image = UIImage(data: staleData) {
            memory.setObject(image, forKey: key)
            return image
        }

        return nil
    }
}

private struct PersonAvatarView: View {
    let person: AboutPerson
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle().fill(Color.primary.opacity(0.08))
                    Text(person.name.prefix(1))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .accessibilityHidden(true)
        .task(id: person.github) {
            if let loaded = await AboutAvatarCache.shared.load(for: person) {
                image = loaded
            }
        }
    }
}

private struct AboutPersonRow: View {
    let person: AboutPerson

    var body: some View {
        Link(destination: person.profileURL) {
            HStack(spacing: 12) {
                PersonAvatarView(person: person)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(person.name)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("@\(person.github)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let role = person.role, !role.isEmpty {
                        Text(role)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if person.showEmail, !person.email.isEmpty {
                        Text(person.email)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
        }
    }
}

private struct NameFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + (x > 0 ? spacing : 0)
            totalWidth = max(totalWidth, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, totalWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct NameChipGroup: View {
    let names: [String]

    var body: some View {
        NameFlowLayout(spacing: 8) {
            ForEach(names, id: \.self) { name in
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
            }
        }
        .padding(.vertical, 4)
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
                        Text("临时小组 · Time Inside Studio")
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

            GithubAccessSettings()

            Section("about_license") {
                VStack(alignment: .leading, spacing: 4) {
                    Link("about_license_name", destination: URL(string: "https://github.com/Time-Inside-Studio/desket-pocket-apple/blob/main/LICENSE")!)
                        .font(.body.weight(.medium))
                    Text("about_license_notice")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Section("仓库地址") {
                ForEach(AboutCredits.repositories) { repo in
                    Link(destination: repo.url) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(repo.label)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(repo.display)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("作者") {
                ForEach(AboutCredits.authors) { author in
                    AboutPersonRow(person: author)
                }
            }

            Section("鸣谢") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("特别鸣谢")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(AboutCredits.specialThanks) { person in
                        AboutPersonRow(person: person)
                    }
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 8) {
                    Text("深度测试用户")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    NameChipGroup(names: AboutCredits.deepTesters)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("测试用户")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    NameChipGroup(names: AboutCredits.testers)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("爱发电支持用户")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    NameChipGroup(names: AboutCredits.afdianSupporters)
                }
                .padding(.vertical, 4)
            }

            Section("开源项目") {
                NameFlowLayout(spacing: 8) {
                    ForEach(AboutCredits.openSourceProjects) { project in
                        Link(destination: project.url) {
                            Text(project.name)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                NavigationLink("data_usage_title") { DataUsagePage() }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

private struct GithubAccessSettings: View {
    @State private var mode = GithubAccess.shared.mode
    @State private var proxies = GithubAccess.shared.proxies.joined(separator: "\n")
    var body: some View {
        Section("GitHub 请求方式") {
            Picker("访问方式", selection: $mode) {
                Text("自动").tag(GithubAccessMode.auto)
                Text("官方").tag(GithubAccessMode.official)
                Text("代理站").tag(GithubAccessMode.proxy)
            }
            .onChange(of: mode) { _, value in GithubAccess.shared.configure(mode: value, proxies: proxies.split(separator: "\n").map(String.init)) }
            if mode == .proxy {
                TextEditor(text: $proxies)
                    .frame(minHeight: 80)
                    .font(.caption.monospaced())
                    .onChange(of: proxies) { _, value in GithubAccess.shared.configure(mode: mode, proxies: value.split(separator: "\n").map(String.init)) }
            }
            Text("成功的访问源会按请求路径缓存 7 天")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct DataUsagePage: View {
    var body: some View {
        Form {
            Section("data_usage_local") { Text("data_usage_local_body") }
            Section("data_usage_ai") { Text("data_usage_ai_body") }
            Section("data_usage_daily") { Text("data_usage_daily_body") }
            Section("data_usage_sync") { Text("data_usage_sync_body") }
            Section("data_usage_display") { Text("data_usage_display_body") }
            Section("data_usage_network") { Text("data_usage_network_body") }
            Section("data_usage_diagnostics") { Text("data_usage_diagnostics_body") }
            Section("data_usage_manage") { Text("data_usage_manage_body") }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("data_usage_title")
        .compactTitle()
    }
}
