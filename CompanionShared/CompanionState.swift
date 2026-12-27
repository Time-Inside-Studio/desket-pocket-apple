#if os(iOS)
    import ActivityKit
    import Foundation

    /// The extension only sees this projection. The profile and its messages stay in the app sandbox.
    nonisolated struct CompanionSnapshot: Codable, Equatable {
        static let kind = "DesketCompanion"
        private static let scheme = Bundle.main.object(forInfoDictionaryKey: "DesketURLScheme") as? String ?? "desket-pocket"
        static let link = URL(string: "\(scheme)://companion")!
        static let wardrobeLink = URL(string: "\(scheme)://wardrobe")!
        static let settingsLink = URL(string: "\(scheme)://settings")!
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
        let showMeters: Bool
        let outfit: String
        let pose: String
        let expression: String
        let tapAction: String
        let avatarMode: String
        // Full artwork and close-up come from the same sampled outfit and expression.
        let avatar: Data?
        let faceAvatar: Data?
        let updated: Date

        init(name: String, hunger: Int, energy: Int, cleanliness: Int, showMeters: Bool = true, outfit: String = "", pose: String = "", expression: String = "", tapAction: String = WidgetTapAction.quickChat.rawValue, avatarMode: String = WidgetAvatarMode.bust.rawValue, avatar: Data?, faceAvatar: Data? = nil, updated: Date) {
            self.name = name
            self.hunger = hunger
            self.energy = energy
            self.cleanliness = cleanliness
            self.showMeters = showMeters
            self.outfit = outfit
            self.pose = pose
            self.expression = expression
            self.tapAction = tapAction
            self.avatarMode = avatarMode
            self.avatar = avatar
            self.faceAvatar = faceAvatar
            self.updated = updated
        }

        enum CodingKeys: String, CodingKey { case name, hunger, energy, cleanliness, showMeters, outfit, pose, expression, tapAction, avatarMode, avatar, faceAvatar, updated }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            hunger = try values.decode(Int.self, forKey: .hunger)
            energy = try values.decode(Int.self, forKey: .energy)
            cleanliness = try values.decode(Int.self, forKey: .cleanliness)
            showMeters = try values.decodeIfPresent(Bool.self, forKey: .showMeters) ?? true
            outfit = try values.decodeIfPresent(String.self, forKey: .outfit) ?? ""
            pose = try values.decodeIfPresent(String.self, forKey: .pose) ?? ""
            expression = try values.decodeIfPresent(String.self, forKey: .expression) ?? ""
            tapAction = try values.decodeIfPresent(String.self, forKey: .tapAction) ?? WidgetTapAction.quickChat.rawValue
            avatarMode = try values.decodeIfPresent(String.self, forKey: .avatarMode) ?? WidgetAvatarMode.large.rawValue
            avatar = try values.decodeIfPresent(Data.self, forKey: .avatar)
            faceAvatar = try values.decodeIfPresent(Data.self, forKey: .faceAvatar)
            updated = try values.decode(Date.self, forKey: .updated)
        }

        static func link(for action: WidgetTapAction) -> URL {
            switch action {
            case .quickChat: link
            case .companion: companionLink
            case .wardrobe: wardrobeLink
            case .settings: settingsLink
            }
        }
        static let companionLink = URL(string: "\(scheme)://home-companion")!
    }

    nonisolated enum WidgetTapAction: String, CaseIterable, Codable {
        case quickChat, companion, wardrobe, settings
        var label: String {
            switch self {
            case .quickChat: "快速聊天"
            case .companion: "打开陪伴"
            case .wardrobe: "打开衣柜"
            case .settings: "打开设置"
            }
        }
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
