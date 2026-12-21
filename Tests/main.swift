// Run from the iOS repository with the two desktop example packages as arguments.
import Foundation

let args = CommandLine.arguments
precondition(args.count == 3, "Expected character.petpkg collection.petpkg")
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let library = PackageLibrary(root: root)
let source = URL(fileURLWithPath: args[1])
let preview = try library.preview(source)
let role = try library.install(preview)
let copy = try library.install(library.preview(source))
precondition(role.id == copy.id)
let group = try library.install(library.preview(URL(fileURLWithPath: args[2])))
var pack = try role.documents()
pack["collection"] = try group.collection(enabled: true, spoilers: false)
let scripts = URL(fileURLWithPath: "desket-pocket-ios/Runtime")
let host = try PocketCore(resources: scripts)
var params: JSON = ["instanceId": "ios-test", "assetRevision": role.id, "pack": pack]
let start = try host.call("runtime.start", params)
precondition(start.events.first?.string("kind") == "describe" && start.view.string("name") == role.name)
precondition(start.view.object("collection").string("name") == group.name)
let touch = try host.call("role.touch", ["x": 0.5, "y": 0.12])
precondition(!touch.view.string("status").isEmpty)
for action in ["feed", "play", "rest", "rest"] { _ = try host.call("role.action", ["action": action]) }
let closet = try host.call("wardrobe.open").view.object("wardrobe")
let card = closet.rows("cards").first { $0.flag("enabled") }!
_ = try host.call("wardrobe.select", ["id": card.string("id")])
_ = try host.call("wardrobe.confirm")
_ = try host.call("wardrobe.close")
_ = try host.call("session.create", ["title": "测试会话"])
_ = try host.call("memory.add", ["text": "喜欢海风"])
_ = try host.call("event.save", ["title": "纪念日", "when": "2027-01-01T10:00"])
_ = try host.call("book.save", ["title": "相遇", "content": "海边", "keywords": ["海"], "always": false, "enabled": true])
let chat = try host.call("chat.send", ["text": "你好"])
precondition(chat.view.rows("messages").count == 2)
params["saved"] = chat.save
params["instanceId"] = "reopened"
let reopened = try PocketCore(resources: scripts)
let restart = try reopened.call("runtime.start", params)
let restored = restart.view
precondition(restored.rows("messages").count == 2 && restored.rows("sessions").count == 2)
precondition(
    restored.rows("memories").count == 1 && restored.rows("events").count == 1
        && restored.object("book").rows("entries").count == 1)
_ = try reopened.call("model.settings", ["enabled": true, "model": "mock", "streaming": true])
let request = try reopened.call("chat.send", ["text": "你好呀"])
precondition(request.transport?.flag("stream") == true)
_ = try reopened.delta("听到了。")
let reply = try reopened.finish([
    "body": ["choices": [["message": ["role": "assistant", "content": "听到了。"], "finish_reason": "stop"]]]
])
precondition(reply.view.rows("messages").last?.string("text") == "听到了。")
for path in ["../file", "payload/../a", "/var", "payload//a", "payload/.", "payload/a\\b"] {
    precondition((try? PackageArchive.path(path)) == nil)
}
var damaged = try Data(contentsOf: source)
damaged[60] ^= 1
let broken = root.appendingPathComponent(".broken.petpkg")
try damaged.write(to: broken)
precondition((try? library.preview(broken)) == nil)
let installed = try library.installed()
precondition(installed.count == 2)
print(
    "PASS · v4 character + collection, touch, care, wardrobe, sessions, memory, events, worldbook, local chat, reload, simulated streaming, invalid archives"
)
var stream = ChatStream()
_ = try stream.push(#"data: {"choices":[{"delta":{"content":"第一句"}}]}"#)
let first = try stream.push("")
precondition(first == "第一句" && (try? stream.result()) == nil)
_ = try stream.push("data: [DONE]")
_ = try stream.push("")
let complete = try stream.result()
precondition(complete.rows("choices").first?.object("message").string("content") == first)
let failed = try reopened.call("chat.send", ["text": "模拟网络失败"])
precondition(failed.transport != nil)
let failure = try reopened.finish(["error": "模拟中断"])
precondition(failure.view.rows("messages").count == 4 && !failure.view.string("notice").isEmpty)
let background = try reopened.call("runtime.activity", ["active": false])
let foreground = try reopened.call("runtime.activity", ["active": true])
precondition(
    background.events.contains { $0.string("kind") == "activity" }
        && foreground.events.contains { $0.string("kind") == "plan" })
var player = Player()
for response in [restart, reply, failure, background, foreground] {
    try player.apply(response.events) { $0 == "body" }
}
precondition(player.frame.string("pose") == "standing")
let invalidPlan: JSON = [
    "protocolVersion": 1, "generation": "reopened", "seq": Int(foreground.events.last!.number("seq")) + 1,
    "kind": "plan", "payload": ["version": 1, "baseSeq": 999],
]
precondition((try? player.apply([invalidPlan]) { _ in true }) == nil)
let user: JSON = ["characterId": role.identity, "name": role.name, "version": role.version]
let peer: JSON = ["characterId": "demo.peer", "name": "乙", "version": "1"]
let record: JSON = ["topic": "散步", "participants": [user, peer], "lines": [JSON]()]
var speaker = user
speaker["profile"] = pack["profile"]
speaker["persona"] = pack["persona"]
speaker["collection"] = pack["collection"]
let groupHost = try PocketCore(resources: scripts)
let prompt = try groupHost.call("group.prompt", ["record": record, "speaker": speaker, "prompt": ""])
precondition(!prompt.view.rows("messages").isEmpty)
let note: JSON = ["source": "multi-chat:1", "text": "一起散步", "characterId": role.identity]
_ = try reopened.call("group.remember", note)
let repeated = try reopened.call("group.remember", note)
precondition(repeated.view.rows("memories").count == 2)
for kind in ["care", "memories", "events", "summaries", "wardrobe"] {
    let scope = ["kind": kind, "characterId": role.identity, "version": role.version]
    let value = try reopened.call("sync.read", ["scope": scope]).view.object("value")
    let imported = try reopened.call("sync.apply", ["scope": scope, "value": value])
    precondition(!imported.view.flag("adultMode"))
}
print("PASS · SSE, failed request, suspend/resume, group prompt and idempotent memory, five local sync scopes")
let standalone = try PocketCore(resources: scripts)
let opened = try standalone.call(
    "runtime.start", ["pack": pack, "textOnly": true, "instanceId": "text", "assetRevision": role.id])
let message = try standalone.call("chat.send", ["text": "你好", "action": "挥手", "textOnly": true])
precondition(opened.events.isEmpty && message.events.isEmpty && message.view.rows("messages").count == 2)
let session = message.view.object("session").string("id")
let edited = try standalone.call(
    "session.update",
    [
        "id": session,
        "patch": ["title": "相遇", "summary": "问候", "pinned": true, "archived": false, "memoryPolicy": "isolated"]
            as JSON,
    ])
precondition(edited.view.object("session").string("title") == "相遇")
print("PASS · independent text-only chat, action, session edits")

let midnight = EventTime.read("2027-01-01T00:00")!
precondition(ISO8601DateFormatter().string(from: midnight) == "2026-12-31T16:00:00Z")
precondition(EventTime.write(midnight.addingTimeInterval(-60)) == "2026-12-31T23:59")
precondition(EventTime.read("2027-02-29T10:00") == nil)

// Only mutate installed copies under the temporary test root.
let relations = try group.resource(group.manifest.object("entrypoints").string("relations"))
let graphDocument: JSON = [
    "collectionId": group.identity,
    "nodes": [
        ["id": "main", "entityId": role.identity], ["id": "friend", "name": "朋友"],
        ["id": "secret", "name": "隐藏人物", "spoiler": true],
    ] as [JSON],
    "edges": [
        ["source": "main", "target": "friend", "label": "邻居"],
        ["source": "main", "target": "secret", "label": "朋友"],
        ["source": "friend", "target": "main", "label": "隐藏关系", "spoiler": true],
    ] as [JSON],
]
try JSONSerialization.data(withJSONObject: graphDocument).write(to: relations)
let visible = try RelationshipMap(group: group, members: [role], spoilers: false)
let completeGraph = try RelationshipMap(group: group, members: [role], spoilers: true)
let filtered = try group.collection(enabled: true, spoilers: false)
precondition(visible.people.count == 2 && visible.people.first?.name == role.name)
precondition(visible.links.count == 1 && visible.links.first?.to == "friend")
precondition(filtered.rows("nodes").count == 2 && filtered.rows("edges").count == 1)
precondition(completeGraph.people.count == 3 && completeGraph.links.count == 3)
let collectionFile = try group.resource(group.outer.string("contentManifest"))
var updated = group.manifest
var entries = updated.object("entrypoints")
entries["scenes"] = "payload/scenes.json"
updated["entrypoints"] = entries
try JSONSerialization.data(withJSONObject: updated).write(to: collectionFile)
let withScenes = try ResourcePack(group.folder)
let scenesFile = try withScenes.resource("payload/scenes.json")
let scene: JSON = ["id": "garden", "name": "花园", "scenery": ["background": "payload/garden.png"]]
func writeScenes(_ rows: [JSON]) throws {
    let document: JSON = ["collectionId": group.identity, "scenes": rows]
    try JSONSerialization.data(withJSONObject: document).write(to: scenesFile)
}
try writeScenes([scene])
precondition((try? withScenes.scenes()) == nil)
let imageFile = try withScenes.resource("payload/garden.png")
try Data(contentsOf: role.avatar!).write(to: imageFile)
precondition((try? withScenes.scenes().first?.name) == "花园")
try writeScenes([scene, scene])
precondition((try? withScenes.scenes()) == nil)
print("PASS · UTC+8 dates, relationship visibility, entity names and scene validation")

// A simulated chat-completions response exercises the same revision and payload checks as the app.
_ = try standalone.call("model.settings", ["enabled": true, "model": "mock"])
func assistance(_ kind: String, content: String, stale: Bool = false) throws -> JSON {
    let prefix = kind == "complete" ? "去" : ""
    var params: JSON = [
        "kind": kind, "sessionId": session, "prefix": prefix,
        "settings": [kind: ["enabled": true, "model": ""] as JSON],
    ]
    let prepared = try standalone.call("assist.prepare", params).view
    precondition(prepared.object("body").string("model") == "mock")
    params["revision"] = stale ? "expired" : prepared.string("revision")
    params["response"] = ["choices": [["message": ["role": "assistant", "content": content]]]]
    return try standalone.call("assist.finish", params).view
}
let suggestions = try assistance("suggest", content: #"{"suggestions":["一起散步吧","一起散步吧","你好"]}"#)
precondition(suggestions["suggestions"] as? [String] == ["一起散步吧", "你好"])
let completion = try assistance("complete", content: #"{"suffix":"去海边吧"}"#)
precondition(completion.string("suffix") == "海边吧")
precondition((try? assistance("title", content: #"{"title":"无效标题"}"#, stale: true)) == nil)
let titled = try assistance("title", content: #"{"title":"海边漫步"}"#)
precondition(titled.object("session").string("title") == "海边漫步" && titled.rows("messages").count == 2)
print("PASS · manual title, suggestions, draft suffix and stale revision rejection")
try writeScenes([])
precondition((try? withScenes.scenes()) == nil)
try writeScenes([scene])
let themeFile = try group.resource(entries.string("theme"))
let theme: JSON = [
    "collectionId": group.identity, "scene": ["background": "art"], "assets": ["art": ["file": "theme.png"]],
]
try JSONSerialization.data(withJSONObject: theme).write(to: themeFile)
try FileManager.default.copyItem(at: imageFile, to: group.resource("payload/theme.png"))
let choices = try withScenes.backgrounds()
precondition(choices.map(\.name) == ["集合主题", "花园"])
let loreFile = try group.resource(entries.string("worldbook"))
let entry = ["id": "a", "title": "海边", "content": "散步"]
let lore: JSON = ["collectionId": group.identity, "entries": [entry, entry]]
try JSONSerialization.data(withJSONObject: lore).write(to: loreFile)
precondition((try? withScenes.collection(enabled: true, spoilers: false)) == nil)
print("PASS · optional theme backgrounds and duplicate worldbook rejection")

// MARK: - Reed-Solomon GF(256) & Desket Bound Code v1/v2 + Optical Decode
let sampleData: [UInt8] = (0..<79).map { UInt8(($0 * 37 + 11) & 0xFF) }
let encoded26 = ReedSolomonGF256.encode(sampleData, eccCount: 26)
precondition(encoded26.count == 105)
precondition(ReedSolomonGF256.decode(encoded26, eccCount: 26) == encoded26)
var corrupted13 = encoded26
for idx in stride(from: 0, to: 104, by: 8).prefix(13) { corrupted13[idx] ^= 0xA5 }
precondition(ReedSolomonGF256.decode(corrupted13, eccCount: 26) == encoded26)
var corrupted14 = corrupted13
corrupted14[104] ^= 0x5A
precondition(ReedSolomonGF256.decode(corrupted14, eccCount: 26) == nil)

let fp32 = Data((0..<32).map { UInt8(($0 * 7 + 3) & 0xFF) })
let tok32 = Data((0..<32).map { UInt8(($0 * 13 + 9) & 0xFF) })
let fpStr = BoundCode.base64URLNoPad(fp32)
let tokStr = BoundCode.base64URLNoPad(tok32)
let v2Bytes = BoundCode.packV2(
    primaryIP: [192, 168, 1, 42], secondaryIP: [100, 72, 8, 9], port: 39761,
    fingerprint: fpStr, token: tokStr)!
let unpackedV2 = BoundCode.unpack(v2Bytes)!
precondition(unpackedV2.endpoints == ["192.168.1.42:39761", "100.72.8.9:39761"])
precondition(unpackedV2.fingerprint == fpStr && unpackedV2.token == tokStr)
let parsedInvite = BoundCode.parseInvite(unpackedV2.raw)!
precondition(parsedInvite == unpackedV2)

let v1Bytes = BoundCode.packV1(primaryIP: [10, 0, 0, 5], port: 39761, fingerprint: fpStr, token: tokStr)!
var v1Damaged = v1Bytes
for idx in 0..<15 { v1Damaged[idx * 6] ^= 0xFF }
let unpackedV1 = BoundCode.unpack(v1Damaged)!
precondition(unpackedV1.endpoints == ["10.0.0.5:39761"] && unpackedV1.fingerprint == fpStr)

// Synthetic 392x392 Bound Code optical rasterization + full optical decode round-trip
do {
    let dim = 392
    let cx = 196.0
    let cy = 196.0
    var img = [UInt8](repeating: 248, count: dim * dim)
    func drawDot(_ x0: Double, _ y0: Double, radius: Double) {
        let r2 = radius * radius
        let xMin = max(0, Int(floor(x0 - radius - 1)))
        let xMax = min(dim - 1, Int(ceil(x0 + radius + 1)))
        let yMin = max(0, Int(floor(y0 - radius - 1)))
        let yMax = min(dim - 1, Int(ceil(y0 + radius + 1)))
        for y in yMin...yMax {
            for x in xMin...xMax {
                let dx = Double(x) - x0
                let dy = Double(y) - y0
                if dx * dx + dy * dy <= r2 { img[y * dim + x] = 24 }
            }
        }
    }
    // Outer ring r=158 with 16-deg north gap around -pi/2 (-90 deg)
    for step in 0..<1440 {
        let deg = Double(step) * 0.25
        // -90 deg == 270 deg
        let diff = abs(deg - 270.0)
        if min(diff, 360.0 - diff) < 8.0 { continue }
        let rad = deg * .pi / 180.0
        drawDot(cx + 158.0 * cos(rad), cy + 158.0 * sin(rad), radius: 3.2)
    }
    // North calibration dot at (0, -158)
    drawDot(cx, cy - 158.0, radius: 4.6)
    // Inner calibration ring r=36
    for step in 0..<720 {
        let rad = Double(step) * 0.5 * .pi / 180.0
        drawDot(cx + 36.0 * cos(rad), cy + 36.0 * sin(rad), radius: 2.6)
    }
    // 10 data rings (840 bits MSB-first)
    var bitIdx = 0
    for rIdx in 0..<10 {
        let r = BoundCode.ringRadii[rIdx]
        let slots = BoundCode.ringSlots[rIdx]
        for s in 0..<slots {
            let bit = (v2Bytes[bitIdx >> 3] & UInt8(0x80 >> (bitIdx & 7))) != 0
            if bit {
                let theta = Double(s) * 2.0 * .pi / Double(slots)
                drawDot(cx + r * cos(theta), cy + r * sin(theta), radius: 2.9)
            }
            bitIdx += 1
        }
    }
    let optical = BoundCode.decodeGrayscale(img, width: dim, height: dim)
    precondition(optical == unpackedV2, "Optical Bound Code decode failed")
}
print("PASS · Reed-Solomon GF(256), Bound Code v1/v2 pack/unpack and optical grayscale decode")

// MARK: - PocketNet, SyncProtocol & Package ZIP32/Tombstone Round-Trip
precondition(PocketNet.classify("192.168.1.10") == .lan)
precondition(PocketNet.classify("100.80.12.34") == .tailscale)
precondition(PocketNet.classify("100.100.100.100") == nil)
precondition(PocketNet.classify("fd7a:115c:a1e0::1") == .tailscale)
precondition(PocketNet.classify("2408:8207::1") == .ipv6)
precondition(PocketNet.sameIPv4Subnet("192.168.1.5", "192.168.1.99", prefixBits: 24))
precondition(!PocketNet.sameIPv4Subnet("192.168.1.5", "192.168.2.5", prefixBits: 24))
let orderedEps = PocketNet.orderPairingEndpoints(
    ["100.80.1.2:39761", "192.168.1.8:39761"],
    local: [("192.168.1.20", .lan, 24), ("100.80.1.9", .tailscale, 32)])
precondition(orderedEps == ["192.168.1.8:39761", "100.80.1.2:39761"])

let h1 = SyncProtocol.canonicalHash(["b": 2, "a": 1])
let h2 = SyncProtocol.canonicalHash(["a": 1, "b": 2])
precondition(h1 == h2 && h1.count == 64)
let blankPref: JSON = ["address": "", "relationship": "", "catchphrase": "", "notes": ""]
let filledPref: JSON = ["address": "你", "relationship": "伙伴", "catchphrase": "", "notes": ""]
precondition(SyncProtocol.direction(kind: .preferences, localValue: blankPref, remoteValue: filledPref, baseline: nil) == .pull)
precondition(SyncProtocol.direction(kind: .preferences, localValue: filledPref, remoteValue: blankPref, baseline: nil) == .push)
precondition(SyncProtocol.direction(kind: .preferences, localValue: filledPref, remoteValue: ["address": "他", "relationship": "", "catchphrase": "", "notes": ""], baseline: nil) == .conflict)
precondition(SyncProtocol.retryDelay(failures: 1) == 5 && SyncProtocol.retryDelay(failures: 5) == 300)
precondition(SyncProtocol.mergedMessageOrder(localIDs: ["a", "b"], remoteOrderedIDs: ["b", "c", "d"]) == ["a", "b", "c", "d"])

// ZIP32 pack -> preview -> contentHash -> uninstall tombstone -> reinstall clear
let packedURL = root.appendingPathComponent("repacked.petpkg")
try PackageArchive.pack(folder: role.folder, to: packedURL)
let repackedPreview = try library.preview(packedURL)
let repackedHash = try repackedPreview.pack.contentHash()
let originalHash = try role.contentHash()
precondition(repackedHash == originalHash)
repackedPreview.discard()
try library.uninstall(role)
precondition(library.isRemoved(type: role.packageType, packageID: role.packageID, version: role.version))
_ = try library.install(library.preview(source))
precondition(!library.isRemoved(type: role.packageType, packageID: role.packageID, version: role.version))
print("PASS · PocketNet routing, SyncProtocol 3-way hash/merge, ZIP32 pack and uninstall tombstones")

// MARK: - Keyframe Tracks, UsageJournal, Proactive Care & Worldbook Budget
let trackJSON: [JSON] = [
    [
        "id": "bob", "property": "y", "priority": "action", "mode": "loop",
        "interpolation": "linear", "durationMs": 1000,
        "keyframes": [["timeMs": 0, "value": 0], ["timeMs": 500, "value": -10], ["timeMs": 1000, "value": 0]] as [JSON],
    ],
    [
        "id": "squish", "property": "squashY", "priority": "presentation", "mode": "hold",
        "interpolation": "linear", "durationMs": 400,
        "keyframes": [["timeMs": 0, "value": 0], ["timeMs": 400, "value": 0.2]] as [JSON],
    ],
]
let decodedTracks = Player.decodeTracks(trackJSON)
precondition(decodedTracks.count == 2)
precondition(abs((decodedTracks[0].sample(elapsedMs: 250) ?? 0) - (-5.0)) < 0.01)
precondition(abs((decodedTracks[1].sample(elapsedMs: 900) ?? 0) - 0.2) < 0.01)

let journalDir = root.appendingPathComponent("journal")
let journal = UsageJournal(directory: journalDir)
let usageRow = UsageRecord.make(
    time: 1_700_000_000_000, durationMs: 420, provider: "api.example.com",
    character: role.identity, feature: "chat.send", status: "success",
    body: ["model": "demo-chat", "messages": [["role": "user", "content": "你好世界"]]],
    response: [
        "choices": [["message": ["content": "你好！"]]],
        "usage": ["prompt_tokens": 12, "completion_tokens": 6, "total_tokens": 18],
    ])
journal.append(usageRow)
let readUsage = journal.read()
precondition(readUsage.records.count == 1 && !readUsage.hasUnsaved)
precondition(readUsage.records[0].total == 18 && readUsage.records[0].inputLength == 4 && readUsage.records[0].outputLength == 3)

let proactiveSaved = try reopened.call("proactive.save", [
    "enabled": true, "minHours": 1.5, "maxHours": 4.0, "quietStart": 23, "quietEnd": 8, "maxUnanswered": 3,
])
precondition(proactiveSaved.view.object("proactive").object("config").flag("enabled"))
let memAuto = try reopened.call("memory.settings", ["enabled": true])
precondition(memAuto.view.object("memorySettings").flag("automatic"))
let bookBudgeted = try reopened.call("book.settings", ["budget": 3200])
precondition(Int(bookBudgeted.view.object("book").number("budget")) == 3200)
print("PASS · Keyframe tracks, UsageJournal redaction/stats, proactive care and memory/book settings")
