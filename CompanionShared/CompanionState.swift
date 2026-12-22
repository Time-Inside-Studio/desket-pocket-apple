#if os(iOS)
    import ActivityKit
    import Foundation

    /// The extension only sees this projection. The profile and its messages stay in the app sandbox.
    nonisolated struct CompanionSnapshot: Codable, Equatable {
        static let kind = "DesketCompanion"
        private static let scheme = Bundle.main.object(forInfoDictionaryKey: "DesketURLScheme") as? String ?? "desket-pocket"
        static let link = URL(string: "\(scheme)://companion")!
        static let groupsLink = URL(string: "\(scheme)://groups")!
        static let syncLink = URL(string: "\(scheme)://sync")!
        static var groupDirectory: URL? {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "DesketGroup") as? String else { return nil }
            return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        }
        static var file: URL? {
            groupDirectory?.appendingPathComponent("Companion.json")
        }
        static func liveAvatarURL(_ fileName: String?) -> URL? {
            guard let fileName, !fileName.isEmpty,
                !fileName.contains("/"), !fileName.contains("..")
            else { return nil }
            return groupDirectory?.appendingPathComponent("live-avatars", isDirectory: true)
                .appendingPathComponent(fileName)
        }
        let name: String
        let hunger: Int
        let energy: Int
        let cleanliness: Int
        let avatar: Data?
        let updated: Date
    }

    nonisolated struct CompanionTimer: ActivityAttributes {
        struct ContentState: Codable, Hashable {
            let deadline: Date
        }
        let name: String
        let packID: String
        let started: Date
        let avatarFile: String?
        let accentHex: String?
    }

    nonisolated enum CompanionProgressKind: String, Codable, Hashable {
        case chat
        case group
        case sync

        var link: URL {
            switch self {
            case .chat: CompanionSnapshot.link
            case .group: CompanionSnapshot.groupsLink
            case .sync: CompanionSnapshot.syncLink
            }
        }
    }

    nonisolated struct CompanionProgress: ActivityAttributes {
        struct ContentState: Codable, Hashable {
            let title: String
            let subtitle: String
            let detail: String
            let avatarFile: String?
            let step: Int?
            let totalSteps: Int?
            let progress: Double?
            let completed: Bool
        }
        let kind: CompanionProgressKind
        let accentHex: String?
    }
#endif
