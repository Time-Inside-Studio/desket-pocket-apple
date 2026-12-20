#if os(iOS)
    import ActivityKit
    import Foundation

    /// The extension only sees this projection. The profile and its messages stay in the app sandbox.
    nonisolated struct CompanionSnapshot: Codable, Equatable {
        static let kind = "DesketCompanion"
        static let link = URL(string: "desket-pocket://companion")!
        static var file: URL? {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "DesketGroup") as? String else { return nil }
            return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
                .appendingPathComponent("Companion.json")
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
    }
#endif
