import CryptoKit
import Foundation

@main struct PackageReceivingTest {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtureLibrary = PackageLibrary(root: root.appendingPathComponent("fixture"))
        let character = try fixtureLibrary.preview(URL(fileURLWithPath: CommandLine.arguments[1]))
        let signingKey = Curve25519.Signing.PrivateKey()
        let header = Data([0x30, 0x2a, 0x30, 5, 6, 3, 0x2b, 0x65, 0x70, 3, 0x21, 0])
        let pem = "-----BEGIN PUBLIC KEY-----\n" + (header + signingKey.publicKey.rawRepresentation).base64EncodedString() + "\n-----END PUBLIC KEY-----\n"
        let publisher = try PublisherKey(publisherID: character.pack.outer.string("publisherId"), keyID: "example.key", publicKey: pem)
        func sign(_ folder: URL) throws {
            let metadata = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
            let index = try Data(contentsOf: folder.appendingPathComponent("files.json"))
            var message = Data("pet-platform-package-v4\0".utf8)
            for data in [metadata, index] {
                var count = UInt64(data.count).bigEndian
                withUnsafeBytes(of: &count) { message.append(contentsOf: $0) }
                message.append(data)
            }
            let signature: JSON = ["schemaVersion": 1, "algorithm": "ed25519", "keyId": publisher.keyID,
                                   "publicKey": pem, "signature": try signingKey.signature(for: message).base64EncodedString()]
            try JSONSerialization.data(withJSONObject: signature).write(to: folder.appendingPathComponent("signature.json"))
        }
        try sign(character.pack.folder)
        let signedArchive = root.appendingPathComponent("signed.petpkg")
        try PackageArchive.pack(folder: character.pack.folder, to: signedArchive)
        let characterID = character.pack.packageID
        character.discard()
        let collectionArchive = URL(fileURLWithPath: CommandLine.arguments[2])
        let collection = try fixtureLibrary.preview(collectionArchive)
        let manifestURL = collection.pack.folder.appendingPathComponent("manifest.json")
        var manifest = try Data(contentsOf: manifestURL).object()
        manifest["dependencies"] = [["packageType": "character", "packageId": characterID, "optional": false]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        try sign(collection.pack.folder)
        let signedCollection = root.appendingPathComponent("signed-collection.petpkg")
        try PackageArchive.pack(folder: collection.pack.folder, to: signedCollection)
        collection.discard()
        let scopes: Set<String> = ["characters", "collections"]

        func upload(_ receiver: ReceivingPackages, directory: URL, archive: URL, type: String) async throws {
            let bytes = try Data(contentsOf: archive)
            let begin = try await receiver.request(["op": "begin", "categories": Array(scopes), "type": type,
                                                    "size": bytes.count, "sha256": bytes.digest], allowed: scopes)
            let id = begin.string("id")
            guard !id.isEmpty else { throw PocketError("Missing transfer id") }
            try bytes.write(to: directory.appendingPathComponent(id))
            _ = try await receiver.request(["op": "finish", "categories": Array(scopes), "id": id], allowed: scopes)
        }

        let mixedLibrary = PackageLibrary(root: root.appendingPathComponent("mixed"))
        try mixedLibrary.trustPublisher(publisher)
        let mixedDirectory = root.appendingPathComponent("mixed-transfers")
        let mixedReceiver = try ReceivingPackages(library: mixedLibrary, directory: mixedDirectory)
        try await upload(mixedReceiver, directory: mixedDirectory, archive: signedArchive, type: "character")
        try await upload(mixedReceiver, directory: mixedDirectory, archive: collectionArchive, type: "collection")
        let mixedResult = try await mixedReceiver.request(["op": "commit", "categories": Array(scopes)], allowed: scopes)
        precondition(mixedResult.number("added") == 0 && mixedResult.number("pending") == 2)
        let queued = try mixedLibrary.pendingKeys()
        let before = try mixedLibrary.installed()
        precondition(queued.count == 2 && before.isEmpty)
        for id in queued {
            let preview = try mixedLibrary.preview(mixedLibrary.pendingFile(id))
            _ = try mixedLibrary.install(preview, approval: preview.token)
        }
        let after = try mixedLibrary.installed()
        let remaining = try mixedLibrary.pendingKeys()
        precondition(after.count == 2 && remaining.isEmpty)
        await mixedReceiver.close()

        let verifiedLibrary = PackageLibrary(root: root.appendingPathComponent("verified"))
        try verifiedLibrary.trustPublisher(publisher)
        let verifiedDirectory = root.appendingPathComponent("verified-transfers")
        let verifiedReceiver = try ReceivingPackages(library: verifiedLibrary, directory: verifiedDirectory)
        try await upload(verifiedReceiver, directory: verifiedDirectory, archive: signedCollection, type: "collection")
        try await upload(verifiedReceiver, directory: verifiedDirectory, archive: signedArchive, type: "character")
        let verifiedResult = try await verifiedReceiver.request(["op": "commit", "categories": Array(scopes)], allowed: scopes)
        precondition(verifiedResult.number("added") == 2 && verifiedResult.number("pending") == 0)
        let installed = try verifiedLibrary.installed()
        precondition(installed.count == 2 && installed.allSatisfy { verifiedLibrary.signatureStatus($0) == .verified })
        await verifiedReceiver.close()
        print("PASS · push sync installs trusted signatures and queues mixed batches for review")
    }
}
