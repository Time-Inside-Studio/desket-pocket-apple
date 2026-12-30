import Foundation

struct GithubAnnouncement: Codable, Identifiable {
    let id: String
    let revision: Int
    let enabled: Bool?
    let platforms: [String]?
    let publishedAt: String?
    let expiresAt: String?
    let content: [String: GithubAnnouncementText]
}
struct GithubAnnouncementText: Codable { let title: String; let body: String }
struct GithubAnnouncementPayload: Codable { let schemaVersion: Int; let announcements: [GithubAnnouncement] }

enum AnnouncementService {
    static let url = URL(string: "https://raw.githubusercontent.com/Time-Inside-Studio/desket/master/announcements/v1.json")!
    static func pending() async -> GithubAnnouncementText? {
        guard let data = try? await GithubAccess.shared.data(from: url),
              let payload = try? JSONDecoder().decode(GithubAnnouncementPayload.self, from: data), payload.schemaVersion == 1 else { return nil }
        let now = Date()
        for item in payload.announcements {
            guard item.enabled != false, item.platforms?.contains("apple") != false else { continue }
            if let date = item.publishedAt.flatMap(ISO8601DateFormatter().date(from:)), date > now { continue }
            if let date = item.expiresAt.flatMap(ISO8601DateFormatter().date(from:)), date <= now { continue }
            let key = "announcement.\(item.id)"
            if UserDefaults.standard.integer(forKey: key) == item.revision { continue }
            UserDefaults.standard.set(item.revision, forKey: key)
            let language = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
            return item.content[language] ?? item.content[language.split(separator: "-").first.map(String.init) ?? ""] ?? item.content["zh-CN"] ?? item.content.values.first
        }
        return nil
    }
}
