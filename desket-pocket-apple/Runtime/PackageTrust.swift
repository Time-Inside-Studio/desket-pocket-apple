import CryptoKit
import CoreFoundation
import Foundation

nonisolated func packageError(_ message: String) -> PocketError {
    PocketError(Bundle.main.localizedString(forKey: message, value: message, table: nil))
}

// Check the original JSON before Foundation can merge duplicate object keys.
nonisolated private struct StrictJSON {
    private let bytes: [UInt8]
    private var index = 0
    private let invalid = packageError("资源包元数据无效、重复或超出限制")

    init(_ data: Data) throws {
        guard (1...1_048_576).contains(data.count), String(data: data, encoding: .utf8) != nil,
              !data.starts(with: [0xef, 0xbb, 0xbf]) else { throw packageError("资源包元数据无效或大小超限") }
        bytes = Array(data)
    }

    mutating func parse() throws -> Any {
        try value(depth: 0)
        whitespace()
        guard index == bytes.count else { throw invalid }
        return try JSONSerialization.jsonObject(with: Data(bytes), options: .fragmentsAllowed)
    }

    private mutating func whitespace() {
        while index < bytes.count && [0x20, 0x09, 0x0a, 0x0d].contains(bytes[index]) { index += 1 }
    }

    private mutating func string() throws -> String {
        guard index < bytes.count, bytes[index] == 0x22 else { throw invalid }
        let start = index
        index += 1
        while index < bytes.count {
            let byte = bytes[index]; index += 1
            if byte == 0x22 {
                guard let result = try JSONSerialization.jsonObject(with: Data(bytes[start..<index]), options: .fragmentsAllowed) as? String else { throw invalid }
                return result
            }
            if byte == 0x5c {
                guard index < bytes.count else { throw invalid }
                index += 1
            } else if byte < 0x20 { throw invalid }
        }
        throw invalid
    }

    private mutating func value(depth: Int) throws {
        guard depth <= 64 else { throw invalid }
        whitespace()
        guard index < bytes.count else { throw invalid }
        switch bytes[index] {
        case 0x7b:
            index += 1; whitespace()
            if index < bytes.count && bytes[index] == 0x7d { index += 1; return }
            var names = Set<String>()
            while true {
                whitespace()
                guard try names.insert(string()).inserted else { throw invalid }
                whitespace()
                guard index < bytes.count && bytes[index] == 0x3a else { throw invalid }
                index += 1
                try value(depth: depth + 1); whitespace()
                guard index < bytes.count else { throw invalid }
                let next = bytes[index]; index += 1
                if next == 0x7d { return }
                guard next == 0x2c else { throw invalid }
            }
        case 0x5b:
            index += 1; whitespace()
            if index < bytes.count && bytes[index] == 0x5d { index += 1; return }
            while true {
                try value(depth: depth + 1); whitespace()
                guard index < bytes.count else { throw invalid }
                let next = bytes[index]; index += 1
                if next == 0x5d { return }
                guard next == 0x2c else { throw invalid }
            }
        case 0x22: _ = try string()
        default:
            let start = index
            while index < bytes.count && ![0x20, 0x09, 0x0a, 0x0d, 0x2c, 0x5d, 0x7d].contains(bytes[index]) { index += 1 }
            guard index > start else { throw invalid }
        }
    }
}

nonisolated func strictPackageJSON(_ data: Data) throws -> Any {
    var parser = try StrictJSON(data)
    return try parser.parse()
}

nonisolated private func identifier(_ value: String) throws -> String {
    guard value.count <= 100,
          value.range(of: "^[a-z][a-z0-9]*([.-][a-z0-9]+)+$", options: .regularExpression) != nil else {
        throw packageError("发布者或密钥标识无效")
    }
    return value
}

nonisolated private func base64(_ value: String, size: Int) throws -> Data {
    guard let result = Data(base64Encoded: value), result.count == size, result.base64EncodedString() == value else {
        throw packageError("签名或公钥格式无效")
    }
    return result
}

nonisolated func strictPackageInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          !["f", "d"].contains(String(cString: number.objCType)) else { return nil }
    return number.int64Value
}

nonisolated private let spkiHeader = Data([0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00])

nonisolated struct PublisherKey: Identifiable, Equatable {
    let publisherID: String
    let keyID: String
    let publicKey: String
    let fingerprint: String
    var id: String { keyID }
    var descriptor: JSON { ["publisherId": publisherID, "keyId": keyID, "publicKey": publicKey] }

    init(publisherID: String, keyID: String, publicKey: String) throws {
        self.publisherID = try identifier(publisherID)
        self.keyID = try identifier(keyID)
        self.publicKey = publicKey
        fingerprint = try Self.der(publicKey).digest
    }
    init(_ data: Data) throws {
        guard let object = try strictPackageJSON(data) as? JSON else { throw packageError("公钥文件格式无效") }
        try self.init(object)
    }
    init(_ object: JSON) throws {
        guard let publisher = object["publisherId"] as? String, let id = object["keyId"] as? String,
              let key = object["publicKey"] as? String else { throw packageError("公钥文件格式无效") }
        try self.init(publisherID: publisher, keyID: id, publicKey: key)
    }
    private static func der(_ pem: String) throws -> Data {
        let normalized = pem.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        guard lines.count == 3, lines[0] == "-----BEGIN PUBLIC KEY-----", lines[2] == "-----END PUBLIC KEY-----" else {
            throw packageError("请选择 Ed25519 公钥")
        }
        let der = try base64(lines[1], size: 44)
        guard der.starts(with: spkiHeader) else { throw packageError("公钥类型无效") }
        return der
    }
    func verify(signature: Data, payload: Data) throws {
        let der = try Self.der(publicKey)
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(der.dropFirst(spkiHeader.count)))
        guard key.isValidSignature(signature, for: payload) else { throw packageError("签名校验失败，请重新获取资源包") }
    }
}

nonisolated enum SignatureStatus: Equatable { case verified, signed, missingKey, unsigned, invalid }
nonisolated struct PackageTrust: Equatable {
    let status: SignatureStatus
    var keyID: String? = nil
    var key: PublisherKey? = nil
}
nonisolated struct SignedDirectory {
    let keyID: String
    let payload: Data
    let signature: String
}
// Release provisioning may inject a signed directory and its revision floor.
nonisolated struct PublisherSource {
    var roots: [String: String] = [:]
    var minimumRevision: Int64 = 0
    var read: () throws -> SignedDirectory? = { nil }
}

nonisolated struct PackagePublishers {
    private let root: URL
    private var local: [String: PublisherKey] = [:]
    private var directory: [String: PublisherKey] = [:]
    private var contentKeys = Set<String>()
    private var revoked = Set<String>()
    private var blocked = Set<String>()
    private var file: URL { root.appendingPathComponent(".publisher-trust.json") }

    init(root: URL, source: PublisherSource = PublisherSource()) throws {
        self.root = root
        if let catalog = try source.read() {
            guard let anchor = source.roots[catalog.keyID] else { throw packageError("发布者目录签名来源未知") }
            let rootKey = try PublisherKey(publisherID: "directory.root", keyID: catalog.keyID, publicKey: anchor)
            try rootKey.verify(signature: base64(catalog.signature, size: 64), payload: catalog.payload)
            guard let data = try strictPackageJSON(catalog.payload) as? JSON,
                  data.string("format") == "desket-publisher-directory", strictPackageInteger(data["version"]) == 1,
                  let revision = strictPackageInteger(data["revision"]), revision >= source.minimumRevision,
                  let expires = strictPackageInteger(data["expiresAt"]), expires > Int64(Date().timeIntervalSince1970 * 1000),
                  let entries = data["keys"] as? [JSON], let ids = data["revoked"] as? [String] else {
                throw packageError("发布者目录已过期或版本无效")
            }
            for entry in entries {
                let key = try PublisherKey(entry)
                guard directory[key.keyID] == nil, let scopes = entry["scopes"] as? [String], !scopes.isEmpty,
                      scopes.allSatisfy({ ["content", "plugin"].contains($0) }) else { throw packageError("发布者目录无效") }
                directory[key.keyID] = key
                if scopes.contains("content") { contentKeys.insert(key.keyID) }
            }
            blocked = Set(try ids.map(identifier))
        }
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try strictPackageJSON(Data(contentsOf: file)) as? JSON,
                  data.string("format") == "pet-package-manager-trust", strictPackageInteger(data["version"]) == 1,
                  let entries = data["keys"] as? [JSON], let ids = data["revoked"] as? [String] else {
                throw packageError("发布者信任记录无效")
            }
            for entry in entries {
                let key = try PublisherKey(entry)
                if let other = directory[key.keyID] {
                    guard other.publisherID == key.publisherID && other.fingerprint == key.fingerprint else { throw packageError("发布者密钥冲突") }
                }
                guard local[key.keyID] == nil else { throw packageError("发布者密钥重复") }
                local[key.keyID] = key
            }
            revoked = Set(try ids.map(identifier))
        }
    }
    func active() -> [PublisherKey] {
        local.merging(directory, uniquingKeysWith: { _, directory in directory }).values
            .filter { !revoked.contains($0.keyID) && !blocked.contains($0.keyID) && (directory[$0.keyID] == nil || contentKeys.contains($0.keyID)) }
            .sorted { $0.keyID < $1.keyID }
    }
    func inspect(_ folder: URL, supplied: PublisherKey? = nil) throws -> PackageTrust {
        let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        guard let meta = try strictPackageJSON(manifest) as? JSON, let publisher = meta["publisherId"] as? String else { throw packageError("资源包发布者无效") }
        _ = try identifier(publisher)
        let signatureURL = folder.appendingPathComponent("signature.json")
        guard FileManager.default.fileExists(atPath: signatureURL.path) else { return PackageTrust(status: .unsigned) }
        guard let sig = try strictPackageJSON(Data(contentsOf: signatureURL)) as? JSON,
              Set(sig.keys).isSubset(of: ["schemaVersion", "algorithm", "keyId", "signature", "publicKey"]),
              strictPackageInteger(sig["schemaVersion"]) == 1, sig["algorithm"] as? String == "ed25519",
              let idString = sig["keyId"] as? String, let signatureString = sig["signature"] as? String else {
            throw packageError("签名格式无效")
        }
        let id = try identifier(idString)
        let signature = try base64(signatureString, size: 64)
        guard !revoked.contains(id), !blocked.contains(id) else { throw packageError("发布者密钥已撤销") }
        guard directory[id] == nil || contentKeys.contains(id) else { throw packageError("该密钥未获资源签名授权") }
        let trusted = directory[id] ?? local[id]
        var embedded: PublisherKey?
        if let value = sig["publicKey"] {
            guard let pem = value as? String else { throw packageError("公钥格式无效") }
            embedded = try PublisherKey(publisherID: publisher, keyID: id, publicKey: pem)
        }
        guard let key = trusted ?? supplied ?? embedded else { return PackageTrust(status: .missingKey, keyID: id) }
        guard key.keyID == id, key.publisherID == publisher, embedded == nil || key.fingerprint == embedded?.fingerprint else {
            throw packageError("发布者或公钥指纹冲突")
        }
        try checkAllowed(key)
        let index = try Data(contentsOf: folder.appendingPathComponent("files.json"))
        var payload = Data("pet-platform-package-v4\0".utf8)
        for data in [manifest, index] {
            var count = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &count) { payload.append(contentsOf: $0) }
            payload.append(data)
        }
        try key.verify(signature: signature, payload: payload)
        return PackageTrust(status: trusted == nil ? .signed : .verified, keyID: id, key: key)
    }
    private func checkAllowed(_ key: PublisherKey) throws {
        for id in revoked.union(blocked) {
            if id == key.keyID || (directory[id] ?? local[id])?.fingerprint == key.fingerprint { throw packageError("发布者密钥已撤销") }
        }
    }
    mutating func trust(_ key: PublisherKey) throws {
        try checkAllowed(key)
        if let previous = directory[key.keyID] ?? local[key.keyID] {
            guard previous.publisherID == key.publisherID && previous.fingerprint == key.fingerprint else { throw packageError("发布者密钥冲突") }
            return
        }
        local[key.keyID] = key
        try save()
    }
    mutating func revoke(_ id: String) throws {
        guard local[id] != nil || directory[id] != nil else { throw packageError("发布者不存在") }
        revoked.insert(id)
        try save()
    }
    private func save() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["format": "pet-package-manager-trust", "version": 1,
            "keys": local.values.map(\.descriptor), "revoked": Array(revoked).sorted()], options: [.sortedKeys])
        guard data.count <= 1_048_576 else { throw packageError("信任列表已满") }
        try data.write(to: file, options: .atomic)
    }
}
