import Foundation

@main struct DesktopInterop {
    static func main() async throws {
        let suite = "desket.loopback." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PeerStore(defaults: defaults, useKeychain: false)
        let sync = SyncCoordinator(store: store, allowLoopback: true)
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = ["bun", "Tests/loopback.ts"] + Array(CommandLine.arguments.dropFirst())
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.terminate() } }
        func line(_ command: String? = nil) throws -> String {
            if let command { try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8)) }
            let reply = output.fileHandleForReading.availableData
            guard !reply.isEmpty else { throw PocketError("Desktop test process ended") }
            return String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let invite = try line()
        guard invite.hasPrefix("127.0.0.1:") else { throw PocketError("Expected a loopback invitation") }
        let original = try await sync.pair(invite: invite)
        let first = try await sync.connect()
        precondition(first.supportsWs && first.platform == "PC" && first.endpoint == original.address)
        let mixedLibrary = PackageLibrary(root: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("ios-direct"))
        let downloads = try await sync.syncResources(categories: ["characters", "collections"], library: mixedLibrary, manual: true)
        let pending = try mixedLibrary.pendingKeys()
        let directInstalled = try mixedLibrary.installed()
        precondition(downloads.downloaded == 2 && pending.isEmpty && directInstalled.count == 2)
        precondition(first.supportsObjects)
        let objectLibrary = PackageLibrary(root: mixedLibrary.root.deletingLastPathComponent().appendingPathComponent("ios-objects"))
        let objects = try await sync.syncResources(categories: ["characters", "collections"], library: objectLibrary, manual: true, supportsObjects: true)
        let objectPacks = try objectLibrary.installed()
        precondition(objects.downloaded == 2 && Set(objectPacks.map(\.id)) == Set(directInstalled.map(\.id)))
        let again = try await sync.syncResources(categories: ["characters", "collections"], library: objectLibrary, manual: true, supportsObjects: true)
        precondition(again.downloaded == 0 && again.uploaded == 0)
        print("PASS · desktop object transfer keeps archive installation IDs and skips duplicates")
        let verifiedLibrary = PackageLibrary(root: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("ios-verified"))
        let signedPreview = try verifiedLibrary.preview(URL(fileURLWithPath: CommandLine.arguments[3]))
        guard let key = signedPreview.trust.key else { throw PocketError("Missing test publisher") }
        try verifiedLibrary.trustPublisher(key)
        signedPreview.discard()
        let verifiedDownload = try await sync.syncResources(categories: ["characters"], library: verifiedLibrary, manual: true)
        let installed = try verifiedLibrary.installed()
        let verifiedPending = try verifiedLibrary.pendingKeys()
        precondition(verifiedDownload.downloaded == 1 && installed.count == 1 && verifiedPending.isEmpty)
        precondition(verifiedLibrary.signatureStatus(installed[0]) == .verified)
        print("PASS · desktop pull installs synced batches directly without review")
        let moved = try line("move")
        precondition(moved.hasPrefix("127.0.0.1:") && moved != first.endpoint)
        store.endpoints = [first.endpoint, moved]
        let next = try await sync.connect()
        precondition(next.endpoint == moved && store.address == moved && store.platform == "PC")
        guard let creds = store.credentials() else { throw PocketError("Missing test credentials") }
        let watch = Task {
            try await sync.client.watchSocket(endpoint: next.endpoint, fingerprint: creds.fingerprint,
                bearer: creds.bearer, onOpen: { _ in }, onEvent: { _ in }, onClose: {})
        }
        defer { watch.cancel() }
        var status: JSON = [:]
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            status = try Data(line("status").utf8).object()
            if status.flag("realtime") { break }
        }
        guard status.flag("realtime") else { throw PocketError("Missing WebSocket after port change") }
        precondition(status.number("count") == 1 && status.number("online") == 1 && status.string("platform") == "iOS")
        print("PASS · Swift client pairs with desktop and resumes real-time sync on a new port")
    }
}
