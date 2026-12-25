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
        let scope: JSON = ["kind": "model"]
        let empty = try await sync.request(route: "read", body: ["scope": scope])
        var service = ModelService()
        service.base = "https://example.test/v1"
        service.model = "first"
        service.enabled = true
        service = try service.saving(key: "", clear: false, providerID: "", providerName: "A", defaults: defaults)
        var revision = empty.string("revision")
        for count in 1...2 {
            if count == 2 {
                service.base = "https://second.example/v1"
                service.model = "second"
                service = try service.saving(key: "", clear: false, providerID: "", providerName: "B", defaults: defaults)
            }
            let receipt = try await sync.request(route: "apply", body: ["scope": scope, "value": service.syncPayload, "revision": revision])
            precondition(receipt.string("state") == "applied")
            let response = try await sync.request(route: "read", body: ["scope": scope])
            let loaded = try ModelService().importingPortable(response.object("value"), defaults: defaults)
            precondition(loaded.providers == service.providers && loaded.activeProviderID == service.activeProviderID)
            revision = response.string("revision")
        }
        print("PASS · Swift client and desktop round trip single and multiple providers")
        precondition(first.supportsModelKeys && first.desktopScopes.contains("model"))
        precondition(!store.scopes.contains("credentials"))
        let keys = try await sync.request(route: "modelkeys", body: ["op": "index"])
        precondition(keys.rows("providers").count == 2)
        let row = keys.rows("providers")[0]
        let version = "1700000000000-" + UUID().uuidString.lowercased()
        var put: JSON = ["op": "put", "id": row.string("id"), "baseUrl": row.string("baseUrl"),
                         "version": version, "expected": "", "apiKey": "fixture"]
        let saved = try await sync.request(route: "modelkeys", body: put)
        precondition(saved.string("state") == "applied")
        let read = try await sync.request(route: "modelkeys", body: ["op": "get", "id": row.string("id"), "baseUrl": row.string("baseUrl"), "version": version])
        precondition(read.string("apiKey") == "fixture")
        put["expected"] = version
        put["version"] = "1700000000001-" + UUID().uuidString.lowercased()
        put["apiKey"] = nil
        put["clear"] = true
        let cleared = try await sync.request(route: "modelkeys", body: put)
        precondition(cleared.string("state") == "applied")
        print("PASS · paired key transfer and clear on an inactive provider without approval")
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
        let probe = SocketProbe()
        let watch = Task {
            try await sync.client.watchSocket(endpoint: next.endpoint, fingerprint: creds.fingerprint,
                bearer: creds.bearer, onOpen: { socket in probe.socket = socket }, onEvent: { event in
                    if event.string("type") == "events.ready" { probe.ready = true }
                    if event.string("type") == "change", event.string("kind") == "model" { probe.changed = true }
                }, onClose: {})
        }
        defer { watch.cancel(); probe.socket?.close() }
        var status: JSON = [:]
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            status = try Data(line("status").utf8).object()
            if status.flag("realtime") && probe.socket != nil && probe.ready { break }
        }
        guard status.flag("realtime") else { throw PocketError("Missing WebSocket after port change") }
        precondition(probe.socket != nil && probe.ready, "Client did not finish the live handshake")
        precondition(status.number("count") == 1 && status.number("online") == 1 && status.string("platform") == "iOS")
        _ = try line("change")
        for _ in 0..<100 {
            if probe.changed { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(probe.changed, "Client missed the change after the live handshake")
        print("PASS · Swift client pairs with desktop and receives live changes on a new port")
    }
}

@MainActor private final class SocketProbe {
    var socket: PocketPeerClient.LiveSocket?
    var ready = false
    var changed = false
}
