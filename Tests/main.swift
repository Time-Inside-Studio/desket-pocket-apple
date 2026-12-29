// Run from the iOS repository with the two desktop example packages as arguments.
import Foundation
import CryptoKit

// Widget framing uses the unmirrored pose canvas, including transparent margins.
do {
    let crop: JSON = ["x": 0.25, "y": 0.05, "width": 0.5, "height": 0.25]
    let poses: JSON = ["standing": ["avatarCrop": crop], "sitting": ["avatarCrop": ["x": false, "y": 0, "width": 1, "height": 1]]]
    let head: JSON = ["head": ["x": 0.75, "y": 0.31]]
    let profile: JSON = ["defaults": ["head": ["x": 0.5, "y": 0.06]], "states": ["hat": head]]
    let profiles: JSON = ["poses": ["sitting": ["outfits": ["base": profile]]]]
    let portrait = WidgetPortrait(composition: ["poses": poses, "anchorProfiles": profiles])
    let eyes: JSON = ["dynamic": true, "x": 35, "y": 30, "width": 30, "height": 10]
    let mouth: JSON = ["dynamic": true, "x": 45, "y": 55, "width": 10, "height": 5]
    let accessory: JSON = ["dynamic": true, "frames": ["a", "b"], "x": 10, "y": 120, "width": 40, "height": 40]
    var frame: JSON = ["pose": "standing", "outfit": "base", "substate": "hat", "width": 100, "height": 200,
                       "pool": [eyes, mouth, accessory], "contentTop": 0.25]
    precondition(portrait.crop(frame: frame) == CGRect(x: 25, y: 10, width: 50, height: 50))
    frame["pose"] = "sitting"
    precondition(portrait.crop(frame: frame) == CGRect(x: 25, y: 20, width: 50, height: 50))
    frame["pool"] = [accessory]
    precondition(portrait.crop(frame: frame) == CGRect(x: 25, y: 50, width: 75, height: 75))
    frame["substate"] = "original"
    precondition(portrait.crop(frame: frame) == CGRect(x: 8, y: 0, width: 84, height: 84))
    frame["pose"] = "other"
    precondition(portrait.crop(frame: frame) == CGRect(x: 13, y: 50, width: 75, height: 75))
    for mode in WidgetAvatarMode.allCases {
        precondition(mode.cropHeight(width: 100, height: 100) == 100)
    }
    precondition(WidgetAvatarMode.large.cropHeight(width: 100, height: 145) == 145)
    precondition(WidgetAvatarMode.large.cropHeight(width: 100, height: 146) == 125)
    precondition(WidgetAvatarMode.bust.cropHeight(width: 100, height: 200) == 85)
    precondition(WidgetAvatarMode.full.cropHeight(width: 100, height: 200) == 200)
}

for reason in [nil, "stop"] as [String?] {
    var stream = ChatStream()
    if let reason {
        _ = try stream.push(#"data: {"choices":[{"index":0,"finish_reason":"\#(reason)"}]}"#)
        _ = try stream.push("")
    }
    _ = try stream.push("data: [DONE]")
    _ = try stream.push("")
    let choice = try stream.result().rows("choices").first
    precondition(choice?["finish_reason"] as? String == reason)
}

await MainActor.run {
    let events = DeviceEvents()
    let lan = NSObject(), nearby = NSObject()
    var frames: [JSON] = []
    var fallback = 0
    var received: [String] = []
    events.onEvent = { received.append([$0, $1, $2].joined(separator: "/")) }
    events.attach(nearby, peer: "peer", nearby: true, active: { true }, write: { _ in fallback += 1 })
    events.attach(lan, peer: "peer", active: { true }, write: { frames.append($0) })
    precondition(events.send(peer: "peer", topic: "gesture.wave", body: "你好", ttlMs: 5000))
    precondition(frames.count == 1 && fallback == 0)
    var frame = frames[0]
    events.receive(lan, frame: frame)
    events.receive(nearby, frame: frame)
    frame["seq"] = true
    events.receive(lan, frame: frame)
    frame["seq"] = 2
    frame["sentAt"] = 1
    events.receive(lan, frame: frame)
    precondition(received == ["peer/gesture.wave/你好"])
    precondition(!events.send(peer: "peer", topic: "gesture.wave", body: String(repeating: "界", count: 800), ttlMs: 5000))
    events.detach(lan)
    precondition(events.send(peer: "peer", topic: "gesture.wave", body: "", ttlMs: 5000) && fallback == 1)
    events.detach(nearby)
    precondition(!events.send(peer: "peer", topic: "gesture.wave", body: "", ttlMs: 5000))
}

let args = CommandLine.arguments
precondition(args.count >= 4, "Expected character.petpkg collection.petpkg signed.petpkg ...")
let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let library = PackageLibrary(root: root)
let source = URL(fileURLWithPath: args[1])
let preview = try library.preview(source)
precondition(preview.trust.status == .unsigned)
precondition((try? library.install(preview)) == nil)
let role = try library.install(preview, approval: preview.token)
let copyPreview = try library.preview(source)
let copy = try library.install(copyPreview, approval: copyPreview.token)
precondition(role.id == copy.id)
let groupPreview = try library.preview(URL(fileURLWithPath: args[2]))
let group = try library.install(groupPreview, approval: groupPreview.token)

// Sign real v4 archive bytes in the same format as the desktop and Android hosts.
let trustRoot = root.appendingPathComponent(".trust-test")
let trustLibrary = PackageLibrary(root: trustRoot)
let signingKey = Curve25519.Signing.PrivateKey()
let header = Data([0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x70, 3, 0x21, 0])
let pem = "-----BEGIN PUBLIC KEY-----\n" + (header + signingKey.publicKey.rawRepresentation).base64EncodedString() + "\n-----END PUBLIC KEY-----\n"
let publisher = try PublisherKey(publisherID: group.outer.string("publisherId"), keyID: "example.key", publicKey: pem)
func makeSignedArchive(includeKey: Bool, corrupt: Bool = false) throws -> URL {
    let folder = root.appendingPathComponent(".fixture-" + UUID().uuidString)
    try FileManager.default.copyItem(at: group.folder, to: folder)
    defer { try? FileManager.default.removeItem(at: folder) }
    let metadata = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
    let index = try Data(contentsOf: folder.appendingPathComponent("files.json"))
    var bytes = Data("pet-platform-package-v4\0".utf8)
    for data in [metadata, index] {
        var size = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
        bytes.append(data)
    }
    let signature = try signingKey.signature(for: corrupt ? index : bytes).base64EncodedString()
    var descriptor: JSON = ["schemaVersion": 1, "algorithm": "ed25519", "keyId": publisher.keyID, "signature": signature]
    if includeKey { descriptor["publicKey"] = pem }
    try JSONSerialization.data(withJSONObject: descriptor).write(to: folder.appendingPathComponent("signature.json"))
    let archive = root.appendingPathComponent(".signed-" + UUID().uuidString + ".petpkg")
    try PackageArchive.pack(folder: folder, to: archive)
    return archive
}
let signedArchive = try makeSignedArchive(includeKey: true)
let missingKeyArchive = try makeSignedArchive(includeKey: false)
let invalidArchive = try makeSignedArchive(includeKey: true, corrupt: true)
for (index, archive) in args.dropFirst(3).enumerated() {
    let desktopLibrary = PackageLibrary(root: root.appendingPathComponent(".desktop-signed-\(index)"))
    let desktopSigned = try desktopLibrary.preview(URL(fileURLWithPath: archive))
    precondition(desktopSigned.trust.status == .signed && desktopSigned.trust.keyID == "example.key",
                 "Desktop signature status: \(desktopSigned.trust.status), key: \(desktopSigned.trust.keyID ?? "none")")
    _ = try desktopLibrary.install(desktopSigned, approval: desktopSigned.token)
}
precondition((try? trustLibrary.preview(invalidArchive)) == nil)
precondition((try? strictPackageJSON(Data("{\"keyId\":\"a\",\"keyId\":\"b\"}".utf8))) == nil)
precondition((try? strictPackageJSON(Data("{\"a\":{\"x\":1,\"\\u0078\":2}}".utf8))) == nil)
precondition((try? strictPackageJSON(Data("{\"a\":1,}".utf8))) == nil)
let integerJSON = try strictPackageJSON(Data("1".utf8))
let decimalJSON = try strictPackageJSON(Data("1.0".utf8))
let booleanJSON = try strictPackageJSON(Data("true".utf8))
precondition(strictPackageInteger(integerJSON) == 1 && strictPackageInteger(decimalJSON) == nil && strictPackageInteger(booleanJSON) == nil)
let schemaPreview = try trustLibrary.preview(signedArchive)
let schemaURL = schemaPreview.pack.folder.appendingPathComponent("signature.json")
var invalidSchema = try Data(contentsOf: schemaURL).object()
invalidSchema["schemaVersion"] = true
try JSONSerialization.data(withJSONObject: invalidSchema).write(to: schemaURL)
precondition((try? trustLibrary.install(schemaPreview, approval: schemaPreview.token)) == nil)
schemaPreview.discard()
let windowsPublisher = try PublisherKey(publisherID: publisher.publisherID, keyID: publisher.keyID,
                                        publicKey: pem.replacingOccurrences(of: "\n", with: "\r\n"))
precondition(windowsPublisher.fingerprint == publisher.fingerprint)
let missingKey = try trustLibrary.preview(missingKeyArchive)
precondition(missingKey.trust.status == .missingKey)
precondition((try? trustLibrary.install(missingKey, approval: missingKey.token)) == nil)
let supplied = try trustLibrary.supplyKey(missingKey, key: publisher)
precondition(supplied.trust.status == .signed && supplied.token != missingKey.token)
precondition((try? trustLibrary.install(supplied, approval: missingKey.token)) == nil)
supplied.discard()
let legacyLibrary = PackageLibrary(root: root.appendingPathComponent(".legacy-signed"))
let legacyPreview = try legacyLibrary.preview(missingKeyArchive)
let legacySupplied = try legacyLibrary.supplyKey(legacyPreview, key: publisher)
let legacyInstalled = try legacyLibrary.install(legacySupplied, approval: legacySupplied.token)
precondition(legacyLibrary.signatureStatus(legacyInstalled) == .verified)
_ = try legacyInstalled.collection(enabled: true, spoilers: false)
let reviewed = try trustLibrary.preview(signedArchive)
precondition(reviewed.trust.status == .signed && reviewed.trust.key?.fingerprint == (header + signingKey.publicKey.rawRepresentation).digest)
precondition((try? trustLibrary.install(reviewed)) == nil)
try trustLibrary.queueReview(reviewed, archive: signedArchive)
let queuedKeys = try trustLibrary.pendingKeys()
precondition(queuedKeys == [reviewed.pack.id])
let installedSigned = try trustLibrary.install(reviewed, approval: reviewed.token)
let remainingKeys = try trustLibrary.pendingKeys()
let trustedKeys = try trustLibrary.trustedPublishers()
precondition(remainingKeys.isEmpty && trustedKeys == [publisher])
_ = try installedSigned.collection(enabled: true, spoilers: false)
let verified = try trustLibrary.preview(missingKeyArchive)
precondition(verified.trust.status == .verified)
try trustLibrary.revokePublisher(publisher.keyID)
precondition((try? trustLibrary.install(verified)) == nil)
precondition((try? installedSigned.collection(enabled: true, spoilers: false)) == nil)
precondition((try? trustLibrary.preview(signedArchive)) == nil)
let revokedKeys = try trustLibrary.trustedPublishers()
precondition(revokedKeys.isEmpty)
verified.discard()

let unsignedRoot = root.appendingPathComponent(".unsigned-test")
let unsignedLibrary = PackageLibrary(root: unsignedRoot)
let unsigned = try unsignedLibrary.preview(URL(fileURLWithPath: args[2]))
precondition((try? unsignedLibrary.install(unsigned, approval: "wrong")) == nil)
let changedFile = try FileHandle(forWritingTo: unsigned.pack.folder.appendingPathComponent("payload/collection.json"))
try changedFile.seekToEnd()
try changedFile.write(contentsOf: Data(" ".utf8))
try changedFile.close()
precondition((try? unsignedLibrary.install(unsigned, approval: unsigned.token)) == nil)
let unsignedKeys = try unsignedLibrary.trustedPublishers()
precondition(unsignedKeys.isEmpty)
unsigned.discard()
let unsignedApproved = try unsignedLibrary.preview(URL(fileURLWithPath: args[2]))
_ = try unsignedLibrary.install(unsignedApproved, approval: unsignedApproved.token)
let unsignedPublishers = try unsignedLibrary.trustedPublishers()
precondition(unsignedPublishers.isEmpty)

let directoryEntry: JSON = ["publisherId": publisher.publisherID, "keyId": publisher.keyID, "publicKey": pem, "scopes": ["content"]]
let directoryData = try JSONSerialization.data(withJSONObject: ["format": "desket-publisher-directory", "version": 1,
    "revision": 2, "expiresAt": Int64(Date().timeIntervalSince1970 * 1000) + 60_000, "keys": [directoryEntry], "revoked": []])
let signedDirectory = SignedDirectory(keyID: "example.root", payload: directoryData, signature: try signingKey.signature(for: directoryData).base64EncodedString())
let provisionedRoot = root.appendingPathComponent(".provisioned-test")
let sourceDirectory = PublisherSource(roots: ["example.root": pem], minimumRevision: 2, read: { signedDirectory })
let provisioned = PackageLibrary(root: provisionedRoot, publisherSource: sourceDirectory)
let provisionedPreview = try provisioned.preview(missingKeyArchive)
precondition(provisionedPreview.trust.status == .verified)
let provisionedPack = try provisioned.install(provisionedPreview)
_ = try provisionedPack.collection(enabled: true, spoilers: false)
let obsoleteDirectory = PublisherSource(roots: ["example.root": pem], minimumRevision: 3, read: { signedDirectory })
precondition((try? PackagePublishers(root: provisionedRoot, source: obsoleteDirectory)) == nil)
precondition((try? PackagePublishers(root: provisionedRoot, source: PublisherSource(read: { signedDirectory }))) == nil)
print("PASS · signed, unsigned, pending, key import, approval, tamper, revocation and publisher directory")

var pack = try role.documents()
pack["collection"] = try group.collection(enabled: true, spoilers: false)
let scripts = URL(fileURLWithPath: "desket-pocket-apple/Runtime")
do {
    let file = root.appendingPathComponent("privacy.json")
    let inspection = try PocketCore(resources: scripts)
    let options: JSON = ["instanceId": "inspect", "assetRevision": role.id, "pack": pack, "textOnly": true]
    let initial = try inspection.start(options, file: file, owner: role.identity)
    precondition(!initial.view.flag("adultMode"))
    let enabled = try inspection.call("character.privacy", ["characterId": role.identity, "enabled": true])
    precondition(enabled.view.flag("adultMode") && enabled.events.isEmpty)
    let active = try PocketCore(resources: scripts)
    let restored = try active.start(["instanceId": "active", "assetRevision": role.id, "pack": pack], file: file, owner: role.identity)
    precondition(restored.view.flag("adultMode"))
    let disabled = try active.call("character.privacy", ["characterId": role.identity, "enabled": false])
    precondition(!disabled.view.flag("adultMode"))
}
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
// A legacy messageCount can exceed the surviving rows. Page only actual stored bodies.
do {
    // SQLite keys profiles by owner in the parent directory, shared across JSON filenames.
    let migrationRoot = root.appendingPathComponent("legacy-migration")
    let file = migrationRoot.appendingPathComponent("legacy.json")
    try FileManager.default.createDirectory(at: migrationRoot, withIntermediateDirectories: true)
    var legacy = chat.save!
    let active = legacy.string("activeSessionId")
    var sessions = legacy.rows("sessions")
    let index = sessions.firstIndex { $0.object("info").string("id") == active }!
    let rows: [JSON] = (0..<500).map { i in
        ["id": "m-\(i)", "time": i, "role": i % 2 == 0 ? "user" : "assistant", "text": "测试🙂\(i)", "channel": "pocket"]
    }
    sessions[index]["messages"] = rows
    var info = sessions[index].object("info")
    info["messageCount"] = 800
    sessions[index]["info"] = info
    legacy["sessions"] = sessions
    let bytes = try JSONSerialization.data(withJSONObject: legacy)
    try bytes.write(to: file)
    let first = try PocketCore(resources: scripts)
    let migrated = try first.start(params, file: file, owner: role.identity)
    precondition(migrated.view.number("historyTotal") == 500)
    let sent = try first.call("chat.send", ["text": "稍后见"])
    precondition(sent.view.number("historyTotal") == 502)
    precondition(sent.save!.rows("sessions")[index].rows("additions").count == 2)
    let flush = try first.call("runtime.save")
    precondition(flush.save!.rows("sessions")[index].rows("additions").isEmpty)
    let second = try PocketCore(resources: scripts)
    let opened = try second.start(params, file: file, owner: role.identity)
    precondition(opened.view.number("historyTotal") == 502 && opened.view.rows("memories").count == 1)
    let page = try second.call("session.history", ["offset": 480]).view.rows("historyPage")
    precondition(page.count == 22 && page.first?.string("text") == "测试🙂0" && page.last?.string("id") == "m-21")
    var conflicting = rows[0]
    conflicting["text"] = "冲突"
    let sync: JSON = ["scope": ["kind": "messages", "sessionId": active], "value": ["rows": [conflicting]]]
    precondition((try? second.call("sync.apply", sync)) == nil)
    let files = ChatFiles(file: file, owner: role.identity, session: active, name: "测试", user: "我")
    let txt = try files.prepare(.txt)[0]
    let png = try files.prepare(.png)
    let archive = try files.prepare(.json)[0]
    defer { for url in [txt, png[0], archive] { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
    let text = try String(contentsOf: txt, encoding: .utf8)
    precondition(text.contains("测试🙂0") && text.contains("稍后见") && !text.contains("喜欢海风"))
    let signature = try Data(contentsOf: png[0]).prefix(8)
    precondition(png.count > 1 && signature == Data([137,80,78,71,13,10,26,10]))
    let (document, count) = try files.preview(archive)
    precondition(count == 1 && !document.contains("m-21"))
    let duplicate = try second.call("session.import", ["file": document])
    precondition(duplicate.view.object("session").string("id") == active)
    let imported = duplicate.view.rows("sessions").first { $0.string("memoryPolicy") == "isolated" }!
    let copy = try second.call("session.select", ["id": imported.string("id")])
    precondition(copy.view.number("historyTotal") == 502)
    let subsetArchive = try files.prepare(.json, sessionIDs: [imported.string("id")])[0]
    defer { try? FileManager.default.removeItem(at: subsetArchive.deletingLastPathComponent()) }
    let (_, subsetCount) = try files.preview(subsetArchive)
    precondition(subsetCount == 1)
    let plain = try files.plainText()
    precondition(plain.contains("测试🙂0") && plain.contains("稍后见"))
    let earlier = try second.call("session.history", ["offset": 480])
    precondition(earlier.view.rows("historyPage").first?.string("text") == "测试🙂0")
    _ = try second.call("session.select", ["id": active])
    _ = try second.call("session.delete", ["id": imported.string("id")])
    let backupFile = try second.call("backup.export").view.string("file")
    let roleBackup = try Data(backupFile.utf8).object()
    precondition(roleBackup.string("format") == "desket.role" && !backupFile.contains("modelSettings"))
    precondition(roleBackup.object("profile").object("memories").rows("rows").count == 1)
    let removed = try second.call("session.delete", ["id": active])
    precondition(removed.view.number("historyTotal") == 0)
    precondition((try? first.call("runtime.save")) == nil)
    let check = try TranscriptStore(file: file, owner: role.identity).load()!
    let untouched = try Data(contentsOf: file)
    precondition(check.rows("sessions").count == 1 && untouched == bytes)
    var wrong = roleBackup
    wrong["packageVersion"] = "unknown"
    let badFile = String(decoding: try JSONSerialization.data(withJSONObject: wrong), as: UTF8.self)
    precondition((try? second.call("backup.restore", ["file":badFile])) == nil)
    let restoredBackup = try second.call("backup.restore", ["file":backupFile])
    precondition(restoredBackup.view.number("historyTotal") == 502)
    let again = try PocketCore(resources: scripts).start(params,file:file,owner:role.identity)
    precondition(again.view.number("historyTotal") == 502 && again.view.rows("events").count == 1)
    print("PASS · SQLite migration, incremental saves, full history, stale writer, delete and role backup")
}
params["saved"] = chat.save
params["instanceId"] = "reopened"
let reopened = try PocketCore(resources: scripts)
let restart = try reopened.call("runtime.start", params)
let restored = restart.view
precondition(restored.rows("messages").count == 2 && restored.rows("sessions").count == 2)
precondition(
    restored.rows("memories").count == 1 && restored.rows("events").count == 1
        && restored.object("book").rows("entries").count == 1)

// The host retries without tools when the provider rejects the initial request.
func startStreamingTurn(_ host: PocketCore, _ input: JSON) throws {
    let initial = try host.call("chat.send", input)
    precondition(initial.transport?.rows("tools").isEmpty == false)
    let retry = try host.finish(["error": "工具不受支持", "httpStatus": 400])
    precondition(retry.transport?.flag("stream") == true && retry.transport?["tools"] == nil)
}

func dialogueContent(_ text: String) throws -> String {
    let content: JSON = ["intent": "respond", "happiness": 1, "desktopAction": "none",
                         "segments": [["mood": "neutral", "action": -1, "text": text]]]
    return String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
}

func completion(_ content: String) -> JSON {
    ["body": ["choices": [["message": ["role": "assistant", "content": content], "finish_reason": "stop"]]]]
}

let streamingModel: JSON = ["enabled": true, "model": "mock", "streaming": true]
_ = try reopened.call("model.settings", streamingModel)
try startStreamingTurn(reopened, ["text": "你好呀"])
let content = try dialogueContent("听到了。")
let draft = try reopened.delta(content)
precondition(draft == "听到了。")
let reply = try reopened.finish(completion(content))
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
var other = speaker
other["characterId"] = "demo.peer"
other["name"] = "乙"
let imPrompt = try groupHost.call("group.prompt", ["record": record, "participantsContext": [speaker, other]])
precondition(imPrompt.view.number("collectMs") > 0 && imPrompt.view.rows("messages").count == 2)
let plan = try groupHost.call("group.delivery", ["record": record, "content": #"{"beats":[{"speaker":"demo.peer","text":"走吧"}]}"#])
precondition(plan.view.rows("beats").first?.string("name") == "乙")
var shared = record
shared["id"] = "group"
shared["started"] = 123
shared["status"] = "completed"
shared["lines"] = [["id":"a", "kind":"user", "text":"散步", "time":124]]
let mergedGroup = try groupHost.call("group.merge", ["record": shared])
precondition(mergedGroup.view.flag("changed") && SyncProtocol.groupHead(mergedGroup.view.object("record")) == "1:a:0:")
let im = try PocketCore(resources: scripts)
_ = try im.call("runtime.start", ["pack":pack, "textOnly":true, "instanceId":"im", "assetRevision":role.id])
_ = try im.call("model.settings", streamingModel)
let sent = try im.call("chat.accept", ["text":"今晚见"])
try startStreamingTurn(im, ["acceptedId": sent.view.string("acceptedId")])
let oldDraft = try im.delta(dialogueContent("旧草稿"))
precondition(oldDraft == "旧草稿")
let cancelled = try im.finish(["superseded":true])
precondition(cancelled.view.rows("messages").map { $0.string("text") } == ["今晚见"])
let correction = try im.call("chat.accept", ["text":"改明天"])
_ = try im.call("chat.send", ["acceptedId":correction.view.string("acceptedId")])
let fresh = try im.finish(completion(dialogueContent("明天见")))
precondition(fresh.view.rows("messages").map { $0.string("text") } == ["今晚见", "改明天", "明天见"])
let slow = try im.call("chat.accept", ["text":"几点出发", "replySpeed":"slow"])
precondition(slow.view["collectMs"] as? Int == 420)
_ = try im.call("chat.send", ["acceptedId":slow.view.string("acceptedId"), "replySpeed":"slow"])
let planned = try im.finish(completion(dialogueContent("未发出的时间建议")))
precondition(planned.deliveryMs == 650 && planned.transport == nil)
let stopped = try im.finish(["superseded":true])
precondition(stopped.view.rows("messages").last?.string("text") == "几点出发")
let update = try im.call("chat.accept", ["text":"我下午有空", "replySpeed":"fast"])
precondition(update.view["collectMs"] as? Int == 0)
let replan = try im.call("chat.send", ["acceptedId":update.view.string("acceptedId")])
precondition(replan.transport!.rows("messages").contains { $0.string("content").contains("未发出的时间建议") })
_ = try im.finish(["superseded":true])
print("PASS · IM rapid correction, cancelled draft, group prompt, delivery and sync")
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
precondition(edited.view.object("session").string("memoryPolicy") == "isolated")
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
let testIPv6 = PocketNet.ipv6Bytes("2001:db8::1")!
let v3Bytes = BoundCode.packV2(primaryIP: [192, 168, 1, 5], secondaryIP: [100, 80, 1, 4], port: 39761,
    fingerprint: fpStr, token: tokStr, ipv6: testIPv6)!
precondition(v3Bytes.count == 105 && v3Bytes.first == 0xD3)
precondition(BoundCode.unpack(v3Bytes)?.endpoints.last == "[2001:db8:0:0:0:0:0:1]:39761")
precondition(PocketNet.listenerAddresses([("pdp_ip0", "2001:db8::1")]) == ["2001:db8::1"])
precondition(PocketNet.reconnectRoutes(["sync.example.org:443"]).first == "sync.example.org:443")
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

// Cross-platform compatibility vector matching Android DesketBoundCodeTest.codeV1
do {
    let androidFP = BoundCode.base64URLNoPad(Data((0..<32).map { UInt8($0) }))
    let androidTok = BoundCode.base64URLNoPad(Data((0..<32).map { UInt8(255 - $0) }))
    let hexV1 =
        "d1645001049b51"
        + (0..<32).map { String(format: "%02x", $0) }.joined()
        + (0..<32).map { String(format: "%02x", 255 - $0) }.joined()
        + "b22848d814410333863adaaae1893bd1276d06efa29ee700dc01caee6df8761584f8"
    var bytesV1: [UInt8] = []
    var idx = hexV1.startIndex
    while idx < hexV1.endIndex {
        let next = hexV1.index(idx, offsetBy: 2)
        bytesV1.append(UInt8(hexV1[idx..<next], radix: 16)!)
        idx = next
    }
    let decodedAndroidV1 = BoundCode.unpack(bytesV1)!
    precondition(decodedAndroidV1.endpoints == ["100.80.1.4:39761"])
    precondition(decodedAndroidV1.fingerprint == androidFP && decodedAndroidV1.token == androidTok)
    let packedV1 = BoundCode.packV1(primaryIP: [100, 80, 1, 4], port: 39761, fingerprint: androidFP, token: androidTok)!
    precondition(packedV1 == bytesV1, "iOS packV1 must match Android/desktop vector byte-for-byte")
}

// Realistic optical Bound Code tests: rotation, perspective tilt, dark backdrop, rotating outer purple ring,
// glare splitting the calibration ring, missing north dot, defocus blur, low contrast, and 1080p luma plane.
do {
    func solveHomography(_ src: [(Double, Double)], _ dst: [(Double, Double)]) -> [Double] {
        // Maps (x, y) in src -> (u, v) in dst using 8-DOF homography [h0..h7, 1]
        var a = [[Double]](repeating: [Double](repeating: 0, count: 8), count: 8)
        var b = [Double](repeating: 0, count: 8)
        for i in 0..<4 {
            let (x, y) = src[i]
            let (u, v) = dst[i]
            a[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y]
            b[2 * i] = u
            a[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y]
            b[2 * i + 1] = v
        }
        for col in 0..<8 {
            var pivot = col
            for row in (col + 1)..<8 where abs(a[row][col]) > abs(a[pivot][col]) { pivot = row }
            a.swapAt(col, pivot)
            b.swapAt(col, pivot)
            let diag = a[col][col]
            for row in (col + 1)..<8 {
                let f = a[row][col] / diag
                for k in col..<8 { a[row][k] -= f * a[col][k] }
                b[row] -= f * b[col]
            }
        }
        var h = [Double](repeating: 0, count: 8)
        for row in stride(from: 7, through: 0, by: -1) {
            var s = b[row]
            for k in (row + 1)..<8 { s -= a[row][k] * h[k] }
            h[row] = s / a[row][row]
        }
        return h
    }

    func renderPixel(
        code: [UInt8],
        horizontal: Double,
        vertical: Double,
        outerSpinDeg: Double = 0.0,
        darkBackdrop: Bool = false,
        glareSpots: [(Double, Double, Double)] = []
    ) -> Int {
        let distance = hypot(horizontal, vertical)
        if distance > 196.0 { return darkBackdrop ? 0x18181B : 0xFFFFFF }
        for (gx, gy, gr) in glareSpots {
            if hypot(horizontal - gx, vertical - gy) <= gr { return 0xFFFFFF }
        }
        if distance < 21.0 {
            let inPaw = hypot(horizontal + 4.0, vertical + 3.0) < 11.0 || hypot(horizontal - 7.0, vertical - 5.0) < 7.0
            return inPaw ? 0x222328 : 0xFFFFFF
        }
        // Inner calibration ring r = 36, stroke 5.2
        if abs(distance - 36.0) <= 2.6 { return 0x171832 }
        // Outer kinetic dashed purple ring r = 178, stroke 3.8 + satellite dot
        let angleDeg = (atan2(vertical, horizontal) * 180.0 / .pi - outerSpinDeg + 720.0).truncatingRemainder(dividingBy: 360.0)
        let satX = 178.0 * cos(outerSpinDeg * .pi / 180.0)
        let satY = 178.0 * sin(outerSpinDeg * .pi / 180.0)
        if hypot(horizontal - satX, vertical - satY) <= 4.8 { return 0x6552CE }
        if abs(distance - 178.0) <= 1.9 {
            let pct = angleDeg / 3.6
            let inDash =
                (0.0...30.0).contains(pct) || (35.0...41.0).contains(pct) || (46.0...60.0).contains(pct)
                || (65.0...87.0).contains(pct) || (92.0...95.0).contains(pct)
            if inDash { return 0x6552CE }
        }
        // Calibration ring r = 158, stroke 6.4, 16-deg gap at -90 deg + north-star dot at (0, -158)
        if hypot(horizontal, vertical + 158.0) <= 4.6 { return 0x171832 }
        if abs(distance - 158.0) <= 3.2 {
            let rawDeg = atan2(vertical, horizontal) * 180.0 / .pi
            let diffFromNorth = abs(((rawDeg + 90.0 + 540.0).truncatingRemainder(dividingBy: 360.0)) - 180.0)
            if diffFromNorth >= 8.0 { return 0x171832 }
        }
        // 10 Data rings: r = 50..140 step 10, slots = 48..120 step 8, stroke 5.6
        let ringIndex = Int(((distance - 50.0) / 10.0).rounded())
        if ringIndex < 0 || ringIndex > 9 { return 0xFFFFFF }
        let radius = Double(50 + ringIndex * 10)
        let slots = 48 + ringIndex * 8
        let slotFloat = atan2(vertical, horizontal) * Double(slots) / (2.0 * .pi)
        let nearest = Int(slotFloat.rounded())
        let startBit = ringIndex * (48 + 48 + (ringIndex - 1) * 8) / 2
        func marked(_ slot: Int) -> Bool {
            let wrapped = ((slot % slots) + slots) % slots
            let bit = startBit + wrapped
            return (code[bit >> 3] & UInt8(0x80 >> (bit & 7))) != 0
        }
        let neighbor = nearest + (slotFloat > Double(nearest) ? 1 : -1)
        let along = marked(neighbor) ? 0.0 : (slotFloat - Double(nearest)) * 2.0 * .pi * radius / Double(slots)
        return (marked(nearest) && hypot(radius - distance, along) < 2.8) ? 0x171832 : 0xFFFFFF
    }

    func renderLuma(
        code: [UInt8],
        width: Int,
        height: Int,
        corners: [(Double, Double)],
        outerSpinDeg: Double = 0.0,
        darkBackdrop: Bool = false,
        glareSpots: [(Double, Double, Double)] = [],
        blur: Bool = false,
        lowContrastGradient: Bool = false
    ) -> [UInt8] {
        let h = solveHomography(corners, [(-196, -196), (196, -196), (196, 196), (-196, 196)])
        var luma = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let yd = Double(y)
            for x in 0..<width {
                let xd = Double(x)
                let w = h[6] * xd + h[7] * yd + 1.0
                let cx = (h[0] * xd + h[1] * yd + h[2]) / w
                let cy = (h[3] * xd + h[4] * yd + h[5]) / w
                let rgb = renderPixel(
                    code: code, horizontal: cx, vertical: cy,
                    outerSpinDeg: outerSpinDeg, darkBackdrop: darkBackdrop, glareSpots: glareSpots
                )
                let r = (rgb >> 16) & 0xFF
                let g = (rgb >> 8) & 0xFF
                let b = rgb & 0xFF
                luma[y * width + x] = UInt8((r * 30 + g * 59 + b * 11) / 100)
            }
        }
        if blur {
            let src = luma
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    var sum = 0
                    for dy in -1...1 {
                        for dx in -1...1 { sum += Int(src[(y + dy) * width + (x + dx)]) }
                    }
                    luma[y * width + x] = UInt8(sum / 9)
                }
            }
        }
        if lowContrastGradient {
            for y in 0..<height {
                for x in 0..<width {
                    let lum = Int(luma[y * width + x])
                    let grad = Int(((Double(x) / Double(width) - 0.5) * 36.0 + (Double(y) / Double(height) - 0.5) * 28.0).rounded())
                    let mapped = min(245, max(15, 68 + lum * 125 / 255 + grad))
                    luma[y * width + x] = UInt8(mapped)
                }
            }
        }
        return luma
    }

    let cases: [(Int, Int, [(Double, Double)])] = [
        (512, 512, [(76, 76), (436, 76), (436, 436), (76, 436)]),
        (512, 512, [(432, 70), (465, 410), (90, 448), (65, 80)]),
        (512, 512, [(180, 18), (488, 193), (344, 486), (43, 326)]),
        (512, 512, [(106, 106), (406, 106), (406, 406), (106, 406)]),
        (512, 512, [(130, 75), (382, 75), (472, 432), (40, 432)]),
        (640, 480, [(505, 415), (195, 425), (185, 95), (495, 85)]),
    ]
    for (idx, (w, h, corners)) in cases.enumerated() {
        let img = renderLuma(
            code: v2Bytes, width: w, height: h, corners: corners,
            outerSpinDeg: Double(idx) * 53.0,
            darkBackdrop: idx % 2 == 1,
            lowContrastGradient: idx >= 2
        )
        let decoded = BoundCode.decodeGrayscale(img, width: w, height: h)
        precondition(decoded == unpackedV2, "Optical Bound Code tilt/rotation case \(idx) failed")
    }

    // Glare spots splitting the calibration ring into disconnected arcs
    let corners: [(Double, Double)] = [(76, 76), (436, 76), (436, 436), (76, 436)]
    let splitRing = renderLuma(
        code: v2Bytes, width: 512, height: 512, corners: corners,
        outerSpinDeg: 127.0, darkBackdrop: true,
        glareSpots: [(115, 105, 24), (-150, 45, 20)],
        lowContrastGradient: true
    )
    precondition(BoundCode.decodeGrayscale(splitRing, width: 512, height: 512) == unpackedV2, "Split-ring glare decode failed")

    // Glare erasing the 12 o'clock north-star dot
    let dotErased = renderLuma(
        code: v2Bytes, width: 512, height: 512, corners: corners,
        outerSpinDeg: 215.0, glareSpots: [(0, -158, 8)]
    )
    precondition(BoundCode.decodeGrayscale(dotErased, width: 512, height: 512) == unpackedV2, "Erased north-dot decode failed")

    // Small code (~39% of frame) with camera defocus blur and low contrast gradient
    let smallBlurred = renderLuma(
        code: v2Bytes, width: 512, height: 512,
        corners: [(156, 156), (356, 156), (356, 356), (156, 356)],
        outerSpinDeg: 310.0, darkBackdrop: true, blur: true, lowContrastGradient: true
    )
    precondition(BoundCode.decodeGrayscale(smallBlurred, width: 512, height: 512) == unpackedV2, "Blurred small code decode failed")

    // Simulated 1280x720 landscape camera buffer (portrait-held iPhone rotated 90 deg) with strided rows
    let camW = 1280
    let camH = 720
    let rowStride = 1312
    let camCorners: [(Double, Double)] = [(820, 180), (835, 540), (455, 550), (470, 175)]
    let camImg = renderLuma(
        code: v2Bytes, width: camW, height: camH, corners: camCorners,
        outerSpinDeg: 77.0, darkBackdrop: true, lowContrastGradient: true
    )
    var strided = [UInt8](repeating: 0, count: rowStride * camH)
    for y in 0..<camH {
        for x in 0..<camW { strided[y * rowStride + x] = camImg[y * camW + x] }
    }
    let decodedCam = strided.withUnsafeBufferPointer { buf in
        BoundCode.decodeLumaPlane(baseAddress: buf.baseAddress!, width: camW, height: camH, bytesPerRow: rowStride)
    }
    precondition(decodedCam == unpackedV2, "1280x720 landscape camera buffer decode failed")

    // Blank and checkerboard frames must cleanly return nil
    let blank = [UInt8](repeating: 240, count: 320 * 320)
    precondition(BoundCode.decodeGrayscale(blank, width: 320, height: 320) == nil)
    var grid = [UInt8](repeating: 240, count: 320 * 320)
    for y in 40..<280 {
        for x in 40..<280 where ((x / 10) + (y / 10)) % 2 == 0 {
            grid[y * 320 + x] = 20
        }
    }
    precondition(BoundCode.decodeGrayscale(grid, width: 320, height: 320) == nil)
}
print("PASS · Reed-Solomon GF(256), Bound Code v1/v2 pack/unpack and optical perspective/glare decode")

// MARK: - PocketNet, SyncProtocol & Package ZIP32/Tombstone Round-Trip
precondition(PocketNet.classify("192.168.1.10") == .lan)
precondition(PocketNet.classify("100.80.12.34") == .tailscale)
precondition(PocketNet.classify("100.100.100.100") == nil)
precondition(PocketNet.classify("fd7a:115c:a1e0::1") == .tailscale)
precondition(PocketNet.classify("2408:8207::1") == .ipv6)
precondition(PocketNet.sameIPv4Subnet("192.168.1.5", "192.168.1.99", prefixBits: 24))
precondition(!PocketNet.sameIPv4Subnet("192.168.1.5", "192.168.2.5", prefixBits: 24))
let cellularFirst = [("pdp_ip0", "10.83.105.7"), ("utun2", "10.8.0.1"), ("en0", "10.31.0.154")]
precondition(PocketNet.listenerAddress(cellularFirst) == "10.31.0.154")
precondition(PocketNet.listenerAddress(Array(cellularFirst.prefix(2))) == nil)
precondition(PocketNet.listenerAddress([("en0", "fe80::1"), ("en4", "192.168.5.20")]) == "192.168.5.20")
precondition(PocketNet.listenerAddress([("bridge100", "172.20.10.1")]) == "172.20.10.1")
precondition(PocketNet.listenerAddresses(cellularFirst + [("en3", "192.168.2.1"), ("en0", "fd12::5")]) == ["10.31.0.154", "192.168.2.1", "fd12::5"])
let orderedEps = PocketNet.orderPairingEndpoints(
    ["100.80.1.2:39761", "192.168.1.8:39761"],
    local: [("192.168.1.20", .lan, 24), ("100.80.1.9", .tailscale, 32)])
precondition(orderedEps == ["192.168.1.8:39761", "100.80.1.2:39761"])
let alternate = "192.168.1.8:\(PocketNet.alternatePort)"
precondition(PocketNet.cachedRoutes(current: alternate, advertised: ["192.168.1.8:80"], previous: []) == [alternate])

let h1 = SyncProtocol.canonicalHash(["b": 2, "a": 1])
let h2 = SyncProtocol.canonicalHash(["a": 1, "b": 2])
precondition(h1 == h2 && h1.count == 64)
let blankPref: JSON = ["address": "", "relationship": "", "catchphrase": "", "notes": ""]
let filledPref: JSON = ["address": "你", "relationship": "伙伴", "catchphrase": "", "notes": ""]
precondition(SyncProtocol.direction(kind: .preferences, localValue: blankPref, remoteValue: filledPref, baseline: nil) == .pull)
precondition(SyncProtocol.direction(kind: .preferences, localValue: filledPref, remoteValue: blankPref, baseline: nil) == .push)
precondition(SyncProtocol.direction(kind: .preferences, localValue: filledPref, remoteValue: ["address": "他", "relationship": "", "catchphrase": "", "notes": ""], baseline: nil) == .conflict)
precondition((1...7).map { SyncProtocol.retryDelay(failures: $0) } == [1, 3, 10, 60, 300, 300, 300])
precondition(SyncProtocol.syncWait(lastCheckedAt: 100, failures: 0, quietMinutes: 0, now: 101) == 299)
precondition(SyncProtocol.syncWait(lastCheckedAt: 100, failures: 1, quietMinutes: 0, now: 101) == 0)
precondition(PocketNet.reconnectRoutes(["10.0.0.5:39761", "10.0.0.5:8000"]) == ["10.0.0.5:39761", "10.0.0.5:39763"])
precondition(SyncProtocol.mergedMessageOrder(localIDs: ["a", "b"], remoteOrderedIDs: ["b", "c", "d"]) == ["a", "b", "c", "d"])

// ZIP32 pack -> preview -> contentHash -> sha256File -> uninstall tombstone -> reinstall clear
// One group policy, with independent credentials and merge checkpoints for each member.
do {
    let suite = "pocket.trust.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let peers = PeerStore(defaults: defaults, useKeychain: false)
    precondition(peers.scopes.count == 12 && !peers.scopes.contains("credentials"))
    precondition(SyncScopeKind.grants(for: ["model"]) == ["model", "credentials"])
    precondition(SyncScopeKind.savedScopes(["model", "messages"]) == ["messages"])
    precondition(SyncScopeKind.savedScopes(["credentials"]).isEmpty)
    precondition(peers.scopes == Set(SyncScopeKind.allCases.map(\.rawValue)) && peers.automatic && !peers.needsReview)
    peers.address = "192.168.1.1:39761"
    try peers.saveCredentials(fingerprint: "first", bearer: "one")
    peers.scopes = ["messages"]
    peers.setBaseline("first-revision", for: "chat")
    let first = peers.selection
    try peers.add(fingerprint: "second", bearer: "two", endpoint: "192.168.1.2:39761")
    precondition(peers.devices.count == 2 && peers.credentials()?.bearer == "two")
    precondition(!peers.needsReview && peers.scopes == ["messages"] && peers.baseline(for: "chat") == nil)
    peers.scopes = ["care"]
    peers.automatic = false
    peers.setBaseline("second-revision", for: "chat")
    peers.select(first)
    precondition(peers.credentials()?.bearer == "one" && peers.scopes == ["care"] && !peers.automatic)
    let second = peers.forMember("second")
    second.platform = "Android"
    peers.platform = "PC"
    precondition(peers.forMember("second").platform == "Android" && peers.platform == "PC")
    precondition(second.credentials()?.bearer == "two" && second.baseline(for: "chat") == "second-revision")
    precondition(peers.selection == first && second.scopes == peers.scopes)
    precondition(peers.baseline(for: "chat") == "first-revision")
    peers.clearAll()
    precondition(peers.devices == ["second"] && peers.scopes == ["care"])
    precondition(peers.baseline(for: "chat") == "second-revision" && peers.credentials()?.bearer == "two")
    peers.clearAll()
    let restored = PeerStore(defaults: defaults, useKeychain: false)
    precondition(restored.devices.isEmpty && !restored.automatic && restored.scopes == ["care"])
    restored.scopes = []
    precondition(PeerStore(defaults: defaults, useKeychain: false).scopes.isEmpty)
}
do {
    let suite = "pocket.migrate.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["a", "b"], forKey: "trusted.pocket.peer.")
    defaults.set(["messages", "care"], forKey: "a.pocket.peer.scopes")
    defaults.set(["care", "model"], forKey: "b.pocket.peer.scopes")
    defaults.set(true, forKey: "a.pocket.peer.automatic")
    let store = PeerStore(defaults: defaults, useKeychain: false)
    precondition(store.needsReview && !store.automatic && store.scopes == ["care"])
    store.needsReview = false
    store.scopes = ["model"]
    let restored = PeerStore(defaults: defaults, useKeychain: false)
    precondition(!restored.needsReview && restored.scopes == ["model"])
}
print("PASS · shared device group options, legacy migration, isolated credentials and checkpoints")

let packedURL = root.appendingPathComponent("repacked.petpkg")
try PackageArchive.pack(folder: role.folder, to: packedURL)
let archiveSha = try PocketPeerClient.sha256File(packedURL)
let packedDigest = try Data(contentsOf: packedURL).digest
precondition(archiveSha.count == 64 && archiveSha == packedDigest)
let repackedPreview = try library.preview(packedURL)
let repackedHash = try repackedPreview.pack.contentHash()
let originalHash = try role.contentHash()
precondition(repackedHash == originalHash)
repackedPreview.discard()
try library.uninstall(role)
precondition(library.isRemoved(type: role.packageType, packageID: role.packageID, version: role.version))
let restoredPreview = try library.preview(source)
_ = try library.install(restoredPreview, approval: restoredPreview.token)
precondition(!library.isRemoved(type: role.packageType, packageID: role.packageID, version: role.version))
print("PASS · PocketNet routing, SyncProtocol 3-way hash/merge, ZIP32 pack, streaming SHA-256 and uninstall tombstones")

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
        "usage": ["prompt_tokens": 12, "completion_tokens": 6, "total_tokens": 18, "prompt_tokens_details": ["cached_tokens": 8]],
    ], contextChars: ["history": 76, "raw": "不可记录"])
precondition(usageRow.object("contextChars").count == 1)
precondition(usageRow.number("cachedInput") == 8)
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

// ThemeAccentMath verification
do {
    let defaultPair = ThemeAccentColorMath.resolvePair(for: ThemeAccentSettings())
    precondition(defaultPair.lightHex == "#3B322C" && defaultPair.darkHex == "#DDD2C4")
    for preset in themeAccentPresets {
        let lightContrast = ThemeAccentColorMath.contrastRatio(
            ThemeAccentColorMath.parseRGB(preset.lightHex),
            ThemeAccentColorMath.parseRGB("#F4F4F6"))
        let darkContrast = ThemeAccentColorMath.contrastRatio(
            ThemeAccentColorMath.parseRGB(preset.darkHex),
            ThemeAccentColorMath.parseRGB("#18181C"))
        precondition(lightContrast >= 4.5, "Preset \(preset.id) light contrast \(lightContrast)")
        precondition(darkContrast >= 4.5, "Preset \(preset.id) dark contrast \(darkContrast)")
    }
    for seed in ["#4849CD", "#A6ACFF", "#2563EB", "#E11D48", "#18181B", "#FAFAFA", "#FFCC00", "#00FF88"] {
        let dark = ThemeAccentColorMath.deriveCounterpartHex(from: seed, targetDark: true)!
        let light = ThemeAccentColorMath.deriveCounterpartHex(from: seed, targetDark: false)!
        precondition(
            ThemeAccentColorMath.contrastRatio(ThemeAccentColorMath.parseRGB(dark), ThemeAccentColorMath.parseRGB("#121318")) >= 4.5)
        precondition(
            ThemeAccentColorMath.contrastRatio(ThemeAccentColorMath.parseRGB(light), ThemeAccentColorMath.parseRGB("#FFFFFF")) >= 4.5)
    }
    precondition(ThemeAccentColorMath.deriveCounterpartHex(from: "invalid", targetDark: true) == nil)
    let manual = ThemeAccentSettings(
        mode: .custom, customLightHex: "#0369A1", customDarkHex: "#FBBF24", customAutoPair: false)
    let manualPair = ThemeAccentColorMath.resolvePair(for: manual)
    precondition(manualPair.lightHex == "#0369A1" && manualPair.darkHex == "#FBBF24")
    print("PASS · ThemeAccentMath presets, counterpart derivation, and contrast")
}

let outfitBase = SyncProtocol.fieldHashes(["headwear": "", "pose": "sit"])
let outfitA: JSON = ["headwear": "cap", "pose": "sit"]
let outfitB: JSON = ["headwear": "", "pose": "stand"]
let combined = SyncProtocol.merge(.wardrobe, outfitA, outfitB, previous: outfitBase, initial: false)!
precondition(combined.string("headwear") == "cap" && combined.string("pose") == "stand")
let autoCombined = SyncProtocol.merge(.wardrobe, outfitA, ["headwear": "hat", "pose": "stand"], previous: outfitBase, initial: false, localTime: 100, remoteTime: 200)!
precondition(autoCombined.string("headwear") == "hat" && autoCombined.string("pose") == "stand")
precondition(SyncProtocol.merge(.care, ["at": 10], ["at": 20], previous: nil, initial: true)?.number("at") == 20)
let eventMerge = SyncProtocol.merge(.events, ["rows": [["id": "b"]]], ["rows": [["id": "a"], ["id": "c"]]],
    previous: SyncProtocol.fieldHashes(["rows": [["id": "a"]]]), initial: false)
precondition(eventMerge?.rows("rows").map { $0.string("id") } == ["b", "c"])
print("PASS · merge concurrent fields and rows, preserve deletions and auto-resolve conflicts")

let groupSuite = "desket.test." + UUID().uuidString
let groupPrefs = UserDefaults(suiteName: groupSuite)!
defer { groupPrefs.removePersistentDomain(forName: groupSuite) }
let testGroup = PocketGroup(defaults: groupPrefs)
let pins = [1, 2, 3].map { urlToken(Data(repeating: UInt8($0), count: 32)) }
testGroup.pin = pins[0]
let intro: JSON = ["self": pins[1], "id": "", "endpoints": ["192.168.1.12:39761"],
                   "peers": [["pin": pins[2], "endpoints": ["192.168.1.13:39761"]]]]
try testGroup.receive(intro, owner: "B", joining: true)
precondition(testGroup.id == pins[0] && testGroup.known(pins[1]) && !testGroup.known(pins[2]))
let grantStore = PeerStore(defaults: groupPrefs, useKeychain: false)
groupPrefs.set(["B": "test-grant"], forKey: "pocket.listener.v1")
precondition(testGroup.needsConnection(grantStore, live: []))
precondition(!testGroup.needsConnection(grantStore, live: [pins[1]]))
try grantStore.add(fingerprint: pins[1], bearer: pins[2], endpoint: "192.168.1.12:39761")
precondition(!testGroup.needsConnection(grantStore, live: []))
try testGroup.receive(intro, owner: "B")
precondition(testGroup.known(pins[2]))
let hint = PocketGroup.alias(pins[2], "12345678abcdabcd")
precondition(testGroup.match(hint) == pins[2])
testGroup.forget(pins[2])
try testGroup.receive(intro, owner: "B")
precondition(!testGroup.known(pins[2]) && testGroup.match(hint) == nil)
precondition(!testGroup.needsConnection(grantStore, live: []))
print("PASS · member discovery respects enrollment and revocation")

let proofData = try Data(contentsOf: URL(fileURLWithPath: "Tests/group-proof.json")).object()
let proofTarget = proofData.string("target"), proofCaller = proofData.string("caller")
let proofSuite = "desket.proof." + UUID().uuidString
let proofPrefs = UserDefaults(suiteName: proofSuite)!
defer { proofPrefs.removePersistentDomain(forName: proofSuite) }
let proofGroup = PocketGroup(defaults: proofPrefs)
proofGroup.pin = proofTarget
try proofGroup.receive(["self": proofCaller, "endpoints": []], owner: "test", joining: true)
precondition(proofGroup.verify(proofCaller, nonce: proofData.string("nonce"), body: proofData))
precondition(!proofGroup.verify(proofCaller, nonce: "wrong", body: proofData))
proofGroup.forget(proofCaller)
precondition(!proofGroup.verify(proofCaller, nonce: proofData.string("nonce"), body: proofData))
print("PASS · desktop group signature interoperability and revocation")

// Verify IPv4-mapped IPv6 classification, explicit QR re-pair pardon & epoch convergence, and discoverPin completion.
precondition(PocketNet.classify("::ffff:192.168.1.20") == .lan)
precondition(PocketNet.sameScope(peer: "::ffff:192.168.1.20", listener: "192.168.1.10"))
precondition(PocketNet.sameScope(peer: "100.64.1.2", listener: "100.64.1.3"))
precondition(!PocketNet.sameScope(peer: "100.64.1.2", listener: "192.168.1.10"))

let rejoinSuite = "desket.rejoin." + UUID().uuidString
let rejoinPrefs = UserDefaults(suiteName: rejoinSuite)!
defer { rejoinPrefs.removePersistentDomain(forName: rejoinSuite) }
let rejoinGroup = PocketGroup(defaults: rejoinPrefs)
rejoinGroup.pin = pins[0]
try rejoinGroup.receive(["self": pins[1], "id": "", "endpoints": ["192.168.1.12:39761"]], owner: "B", joining: true)
rejoinGroup.forget(pins[1])
precondition(rejoinGroup.removed(pins[1]))
// Explicit QR pairing pardons previously removed peer by advancing its epoch to even.
try rejoinGroup.receive(["self": pins[1], "id": "", "endpoints": ["192.168.1.12:39761"]], owner: "B2", joining: true)
precondition(!rejoinGroup.removed(pins[1]) && rejoinGroup.known(pins[1]))
let rejoinStore = PeerStore(defaults: rejoinPrefs, useKeychain: false)
try rejoinStore.add(fingerprint: pins[1], bearer: pins[2], endpoint: "192.168.1.12:39761")
try rejoinStore.add(fingerprint: pins[1], bearer: pins[0], endpoint: "192.168.1.15:39761", replacing: true)
precondition(rejoinStore.devices.count == 1 && rejoinStore.address == "192.168.1.15:39761")
rejoinStore.forgetMember(pins[1])
precondition(rejoinStore.devices.isEmpty)
rejoinGroup.removeLocally(pins[1])
rejoinGroup.resetIfEmpty()
precondition(rejoinGroup.id.isEmpty)

let discovered = await PocketGroup.discoverPin(pins[2], timeoutSeconds: 0.15)
precondition(discovered.isEmpty)
print("PASS · IPv4-mapped IPv6 scope, QR re-pair pardon, PeerStore replace/forget, and discoverPin completion")


do {
    let suite = "model-tests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var first = ModelService()
    for host in ["localhost", "127.0.0.8", "[::1]", "10.0.2.2", "172.16.0.1", "172.31.255.254", "192.168.1.1", "[fd00::1]", "[::ffff:10.0.0.1]"] {
        var local = ModelService()
        local.base = host + ":8080/v1/"
        let (draft, _) = try local.requestDraft(providerID: "", key: "", clear: false)
        let request = try draft.modelListRequest(key: nil)
        precondition(request.url?.scheme == "http" && request.url?.path == "/v1/models")
        let saved = try local.saving(key: "", clear: false, providerID: "", defaults: defaults)
        let received = try ModelService().importingPortable(saved.syncPayload, defaults: defaults)
        precondition(received.base == "http://" + host + ":8080/v1")
    }
    for invalid in ["172.15.0.1", "172.32.0.1", "10.0.0.1.example.com", "[2001:db8::1]", "[::ffff:192.0.2.1]",
                    "http://example.com", "ftp://localhost", "http://localhost?query", "http://localhost#fragment", "http://user@localhost"] {
        var service = ModelService()
        service.base = invalid
        precondition((try? service.requestDraft(providerID: "", key: "", clear: false)) == nil)
    }
    let plain = try ModelService.origin(of: "http://localhost:443")
    let secure = try ModelService.origin(of: "https://localhost")
    precondition(plain != secure)
    first.base = "https://a.example/v1"
    first.model = "first"
    first.enabled = true
    first = try first.saving(key: "", clear: false, providerID: "", providerName: "A", defaults: defaults)
    precondition(first.providers.count == 1 && first.syncPayload.rows("providers").count == 1)
    precondition(first.syncPayload.rows("providers")[0]["hasKey"] == nil)
    precondition(first.syncPayload.rows("providers")[0]["protocol"] == nil)
    for (kind, header) in [("messages", "x-api-key"), ("interactions", "x-goog-api-key"), ("responses", "Authorization")] {
        var service = first
        service.wireProtocol = kind
        service.base += "/" + kind
        let saved = try service.saving(key: "", clear: false, defaults: defaults)
        let received = try ModelService().importingPortable(saved.syncPayload, defaults: defaults)
        precondition(received.settings.string("protocol") == kind)
        precondition(ModelService.load(defaults: defaults).wireProtocol == kind)
        let models = try received.modelListRequest(key: "fixture")
        precondition(models.url?.absoluteString == "https://a.example/v1/models")
        precondition(models.value(forHTTPHeaderField: header) == (kind == "responses" ? "Bearer fixture" : "fixture"))
    }
    _ = try first.saving(key: "", clear: false, defaults: defaults)
    let codec = try ModelCodec("responses", resources: scripts)
    let encoded = try codec.call("encode", ["body": ["messages": [["role":"user", "content":"test"]], "model":"demo", "stream":true]])
    precondition(encoded.flag("stream") && encoded.rows("input").count == 1)
    var stream = ChatStream(codec: codec)
    _ = try stream.push(#"data: {"type":"response.output_text.delta","delta":"你好"}"#)
    let draftText = try stream.push("")
    precondition(draftText == "你好" && (try? stream.result()) == nil)
    _ = try stream.push(#"data: {"type":"response.completed","response":{"status":"completed"}}"#)
    _ = try stream.push("")
    let reply = try stream.result()
    precondition(reply.rows("choices").first?.object("message").string("content") == "你好")
    var editing = first
    editing.providers[0].hasKey = true
    editing.base = " https://b.example/v1/ "
    editing.model = "second"
    let (draft, token) = try editing.requestDraft(providerID: "", key: " fixture-only ", clear: false)
    let request = try draft.modelListRequest(key: token)
    precondition(request.url?.absoluteString == "https://b.example/v1/models")
    precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
    precondition(ModelService.load(defaults: defaults).base == first.base)
    precondition((try? editing.requestDraft(providerID: first.activeProviderID, key: "", clear: false)) == nil)
    let (empty, noToken) = try editing.requestDraft(providerID: "", key: "", clear: false)
    let anonymous = try empty.modelListRequest(key: noToken)
    precondition(anonymous.value(forHTTPHeaderField: "Authorization") == nil)
    editing.providers = first.providers
    let two = try editing.saving(key: "", clear: false, providerID: "", providerName: "B", defaults: defaults)
    precondition(two.providers.count == 2 && two.base == draft.base)
    let imported = try ModelService().importingPortable(two.syncPayload, defaults: defaults)
    precondition(imported.providers == two.providers && imported.activeProviderID == two.activeProviderID)
    var protected = two
    protected.providers[1].hasKey = true
    precondition((try? protected.importingPortable(first.syncPayload, defaults: defaults)) == nil)
    let blank: JSON = ["baseUrl": "", "model": "first", "memoryModel": "", "enabled": false]
    let base = SyncProtocol.canonicalHash(first.syncPayload)
    precondition(SyncProtocol.direction(kind: .model, localValue: first.syncPayload, remoteValue: blank, baseline: base) == .push)
    precondition(SyncProtocol.direction(kind: .model, localValue: blank, remoteValue: first.syncPayload, baseline: base) == .pull)
    let index = try protected.exchangeKey(["op": "index"], defaults: defaults)
    precondition(index.rows("providers").map { $0.string("version") } == ["", "0"])
    let version = "1700000000000-" + UUID().uuidString.lowercased()
    var change: JSON = ["op": "put", "version": version, "id": two.activeProviderID, "baseUrl": first.base, "expected": "0", "apiKey": "fixture"]
    precondition((try? protected.exchangeKey(change, defaults: defaults)) == nil)
    change["baseUrl"] = two.base
    change["expected"] = ""
    precondition((try? protected.exchangeKey(change, defaults: defaults)) == nil)
    protected.providers[1].keyVersion = version
    let restored = try protected.importingPortable(two.syncPayload, defaults: defaults)
    precondition(restored.providers[1].storedVersion == version && restored.syncPayload.rows("providers")[1]["keyVersion"] == nil)
    let previous = SyncProtocol.fieldHashes(two.syncPayload)
    var local = two, remote = two
    local.providers[0].name = "changed"
    remote.providers[1].name = "other"
    let merged = SyncProtocol.merge(.model, local.syncPayload, remote.syncPayload, previous: previous, initial: false)!
    precondition(merged.string("activeProviderId") == two.activeProviderID)
    precondition(Set(merged.rows("providers").map { $0.string("name") }) == ["changed", "other"])
    remote.providers[0].name = "conflict"
    precondition(SyncProtocol.merge(.model, local.syncPayload, remote.syncPayload, previous: previous, initial: false) == nil)
}
print("PASS · model drafts, provider identities, credential isolation and three-way sync")
