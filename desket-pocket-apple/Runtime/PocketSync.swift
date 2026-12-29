import CryptoKit
import Foundation

nonisolated enum SyncScopeKind: String, CaseIterable, Identifiable, Sendable {
    case preferences
    case worldbook
    case memories
    case events
    case summaries
    case care
    case wardrobe
    case messages
    case groups
    case model
    case characters
    case collections

    var id: String { rawValue }

    var label: String {
        switch self {
        case .preferences: "相处方式"
        case .worldbook: "个人世界书"
        case .memories: "长期记忆"
        case .events: "重要事件"
        case .summaries: "会话摘要"
        case .care: "养成状态"
        case .wardrobe: "衣柜搭配"
        case .messages: "对话记录"
        case .groups: "多人文字记录"
        case .model: "模型配置"
        case .characters: "角色包"
        case .collections: "集合包"
        }
    }

    var detail: String {
        switch self {
        case .preferences: "当前角色称呼、关系、口头禅与备注"
        case .worldbook: "当前角色的个人世界书条目与预算"
        case .memories: "当前角色的长期记忆条目"
        case .events: "当前角色的重要事件与提醒"
        case .summaries: "已同步会话的摘要内容"
        case .care: "当前角色的饱腹、精力与洁净度"
        case .wardrobe: "当前角色的衣服、配件、姿态与表情"
        case .messages: "同版本单人文字会话（同步最近 500 条，本机保留历史）"
        case .groups: "已结束的 2–4 人共同文字聊天"
        case .model: "聊天与记忆使用的服务和模型"
        case .characters: "双向补齐双方缺失的 v4 角色包"
        case .collections: "双向补齐双方缺失的 v4 集合包"
        }
    }

    static let threeWayScopes: [Self] = [
        .preferences, .worldbook, .model, .memories, .events, .summaries, .care, .wardrobe,
    ]
    static let characterThreeWayScopes: [Self] = [
        .preferences, .worldbook, .memories, .events, .summaries, .care, .wardrobe,
    ]
    static let defaults = Set(allCases.map(\.rawValue))

    // v1 stores and advertises both grants. Respect an earlier opt-out on upgrade.
    static func grants(for scopes: Set<String>) -> Set<String> {
        let selected = defaults.intersection(scopes)
        return selected.contains("model") ? selected.union(["credentials"]) : selected
    }

    static func savedScopes(_ grants: Set<String>) -> Set<String> {
        let selected = defaults.intersection(grants)
        return grants.contains("credentials") ? selected : selected.subtracting(["model"])
    }
}

nonisolated enum SyncDirection: Equatable, Sendable {
    case same, pull, push, conflict
}

nonisolated struct SyncScopeRef: Equatable, Hashable, Sendable {
    let kind: SyncScopeKind
    let characterID: String?
    let version: String?

    init(kind: SyncScopeKind, characterID: String? = nil, version: String? = nil) {
        self.kind = kind
        self.characterID = characterID
        self.version = version
    }

    var json: JSON {
        var obj: JSON = ["kind": kind.rawValue]
        if let characterID, !characterID.isEmpty { obj["characterId"] = characterID }
        if let version, !version.isEmpty { obj["version"] = version }
        return obj
    }

    var baselineKey: String {
        SyncProtocol.canonicalHash(json)
    }
}

nonisolated struct SyncPreview: Equatable {
    let scope: SyncScopeRef
    let localRevision: String
    let remoteRevision: String
    let summary: String
    let valueJSON: Data

    func value() throws -> JSON {
        try valueJSON.object()
    }
}

nonisolated enum SyncProtocol {
    static let chunkSize = 512 * 1024
    static let maxArchiveBytes = 512 * 1024 * 1024
    static let maxBatchItems = 64
    static let transcriptWindow = 500
    static let uploadMessageBatch = 20

    /// Deterministic canonical JSON (recursively sorted object keys) -> lowercase hex SHA-256.
    static func canonicalData(_ value: Any) throws -> Data {
        func normalize(_ v: Any) -> Any {
            if let dict = v as? JSON {
                var out: JSON = [:]
                for (k, val) in dict { out[k] = normalize(val) }
                return out
            }
            if let arr = v as? [Any] {
                return arr.map(normalize)
            }
            return v
        }
        return try JSONSerialization.data(withJSONObject: normalize(value), options: [.sortedKeys])
    }

    static func canonicalHash(_ value: Any) -> String {
        guard let data = try? canonicalData(value) else { return "" }
        return data.digest
    }

    /// Mirrors Android `blank()` semantics for 3-way sync initial bootstrap.
    static func isBlank(kind: SyncScopeKind, value: JSON) -> Bool {
        switch kind {
        case .preferences:
            return ["address", "relationship", "catchphrase", "notes"].allSatisfy {
                value.string($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .memories, .events, .summaries:
            return value.rows("rows").isEmpty
        case .worldbook:
            let entries = value.rows("entries")
            let enabled = value["enabled"] as? Bool ?? true
            let budget = Int(value.number("budget", 2400))
            return entries.isEmpty && enabled && budget == 2400
        case .model:
            return value.string("baseUrl").isEmpty && value.string("model").isEmpty
                && value.string("memoryModel").isEmpty && !value.flag("enabled")
        case .care, .wardrobe:
            return false
        default:
            return false
        }
    }

    private static func fields(_ value: JSON) -> JSON? {
        var output: JSON = [:]
        for (key, item) in value {
            if key == "entries" || key == "rows" || key == "providers" {
                guard let rows = item as? [JSON] else { return nil }
                for row in rows {
                    let id = row.string("id")
                    guard !id.isEmpty, output[":" + id] == nil else { return nil }
                    output[":" + id] = row
                }
            } else { output[key] = item }
        }
        return output
    }

    static func fieldHashes(_ value: JSON) -> [String: String]? {
        fields(value)?.mapValues { canonicalHash([$0]) }
    }

    private static func itemTime(_ value: Any?) -> Double {
        guard let obj = value as? JSON else { return 0 }
        for key in ["updatedAt", "updated_at", "at", "time", "createdAt", "created_at"] {
            if let num = obj[key] as? NSNumber, num.doubleValue > 0 { return num.doubleValue }
            if let str = obj[key] as? String, !str.isEmpty, let date = ISO8601DateFormatter().date(from: str) {
                return date.timeIntervalSince1970 * 1000
            }
        }
        return 0
    }

    private static func pickWinner(_ left: Any, _ right: Any, localTime: Double = 0, remoteTime: Double = 0) -> Any {
        let lt = itemTime(left) > 0 ? itemTime(left) : localTime
        let rt = itemTime(right) > 0 ? itemTime(right) : remoteTime
        if lt != rt { return lt > rt ? left : right }
        return canonicalHash([left]) >= canonicalHash([right]) ? left : right
    }

    static func merge(_ kind: SyncScopeKind, _ local: JSON, _ remote: JSON,
                      previous: [String: String]?, initial: Bool,
                      localTime: Double = 0, remoteTime: Double = 0) -> JSON? {
        if kind == .care {
            let cap = Date().timeIntervalSince1970 * 1000 + 300_000
            let a = (local.number("at") > 0 && local.number("at") <= cap) ? local.number("at") : 0
            let b = (remote.number("at") > 0 && remote.number("at") <= cap) ? remote.number("at") : 0
            if a != b { return a > b ? local : remote }
            return canonicalHash(local) >= canonicalHash(remote) ? local : remote
        }
        if kind == .model {
            if local.string("baseUrl").isEmpty { return remote }
            if remote.string("baseUrl").isEmpty { return local }
            if local["providers"] != nil && remote["providers"] != nil {
                guard let a = fields(local), let b = fields(remote) else { return nil }
                var providers: [JSON] = []
                for key in Set(a.keys).union(b.keys).filter({ $0.hasPrefix(":") }).sorted() {
                    let x = a[key] as? JSON, y = b[key] as? JSON
                    let old = previous?[key]
                    let row: JSON?
                    if let x, let y, canonicalHash(x) == canonicalHash(y) { row = x }
                    else if let x, canonicalHash([x]) == old { row = y }
                    else if let y, canonicalHash([y]) == old { row = x }
                    else if x == nil || y == nil { row = x ?? y }
                    else { return nil }
                    if let row { providers.append(row) }
                }
                let ids = [local, remote].map { $0.string("activeProviderId") }.sorted()
                let preferred = ids.first { canonicalHash([$0]) != previous?["activeProviderId"] } ?? ids.first
                guard let active = providers.first(where: { $0.string("id") == preferred }) ?? providers.first else { return nil }
                return ["baseUrl": active.string("baseUrl"), "model": active.string("model"),
                        "memoryModel": active.string("memoryModel"), "enabled": active.flag("enabled"),
                        "activeProviderId": active.string("id"), "providers": providers]
            }
            if local["providers"] != nil || remote["providers"] != nil {
                guard local.string("baseUrl") == remote.string("baseUrl") else { return nil }
                return local["providers"] != nil ? local : remote
            }
            let lBase = local.string("baseUrl").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let rBase = remote.string("baseUrl").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if lBase != rBase {
                if let previous, canonicalHash([local.string("baseUrl")]) == previous["baseUrl"] { return remote }
                if let previous, canonicalHash([remote.string("baseUrl")]) == previous["baseUrl"] { return local }
                return pickWinner(local, remote, localTime: localTime, remoteTime: remoteTime) as? JSON
            }
            var out: JSON = ["baseUrl": local.string("baseUrl").isEmpty ? remote.string("baseUrl") : local.string("baseUrl")]
            for key in ["model", "memoryModel", "enabled"] {
                let a = local[key], b = remote[key]
                let ah = a.map { canonicalHash([$0]) }, bh = b.map { canonicalHash([$0]) }
                let next: Any?
                if ah == bh { next = a }
                else if let previous, ah == previous[key] { next = b }
                else if let previous, bh == previous[key] { next = a }
                else if initial, (a as? String == "" || a as? Bool == false) { next = b }
                else if initial, (b as? String == "" || b as? Bool == false) { next = a }
                else if let a, let b { next = pickWinner(a, b, localTime: localTime, remoteTime: remoteTime) }
                else { next = a ?? b }
                if let next { out[key] = next }
            }
            if out.flag("enabled") && (out.string("baseUrl").isEmpty || out.string("model").isEmpty) {
                out["enabled"] = false
            }
            return out
        }
        guard [.preferences, .wardrobe, .events, .summaries, .memories, .worldbook].contains(kind),
              let left = fields(local), let right = fields(remote) else { return nil }
        var output: JSON = [:], rows: [JSON] = []
        for key in Set(left.keys).union(right.keys) {
            let a = left[key], b = right[key]
            let ah = a.map { canonicalHash([$0]) }, bh = b.map { canonicalHash([$0]) }
            let next: Any?
            if ah == bh { next = a }
            else if let previous, ah == previous[key] { next = b }
            else if let previous, bh == previous[key] { next = a }
            else if key.hasPrefix(":") {
                if let a, let b { next = pickWinner(a, b, localTime: localTime, remoteTime: remoteTime) }
                else { next = a ?? b }
            } else if initial, kind == .preferences, a as? String == "" { next = b }
            else if initial, kind == .preferences, b as? String == "" { next = a }
            else if let a, let b { next = pickWinner(a, b, localTime: localTime, remoteTime: remoteTime) }
            else { next = a ?? b }
            guard let next else { continue }
            if key.hasPrefix(":"), let row = next as? JSON { rows.append(row) }
            else { output[key] = next }
        }
        let limit = kind == .events ? 200 : 1000
        let trimmed = rows.count > limit ? Array(rows.sorted { itemTime($0) > itemTime($1) }.prefix(limit)) : rows
        if local["rows"] != nil { output["rows"] = trimmed.sorted { $0.string("id") < $1.string("id") } }
        if local["entries"] != nil {
            let order = (local.rows("entries") + remote.rows("entries")).map { $0.string("id") }
            let positions = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
            output["entries"] = trimmed.sorted { positions[$0.string("id"), default: 0] < positions[$1.string("id"), default: 0] }
        }
        return output
    }

    static func direction(
        kind: SyncScopeKind,
        localValue: JSON,
        remoteValue: JSON,
        baseline: String?
    ) -> SyncDirection {
        let localHash = canonicalHash(localValue)
        let remoteHash = canonicalHash(remoteValue)
        if localHash == remoteHash { return .same }
        if kind == .care, localValue["at"] == nil, remoteValue["at"] == nil { return .same }
        if kind == .model {
            func normalized(_ value: JSON) -> String {
                var copy = value, url = value.string("baseUrl")
                while url.hasSuffix("/") { url.removeLast() }
                copy["baseUrl"] = url
                return canonicalHash(copy)
            }
            if normalized(localValue) == normalized(remoteValue) { return .same }
            let here = !localValue.string("baseUrl").isEmpty, there = !remoteValue.string("baseUrl").isEmpty
            if here != there { return here ? .push : .pull }
            if (localValue["providers"] == nil) != (remoteValue["providers"] == nil) { return .conflict }
        }
        if kind == .care, baseline == nil, (localValue["at"] == nil) != (remoteValue["at"] == nil) {
            return localValue["at"] == nil ? .pull : .push
        }
        if localHash == baseline || (baseline == nil && isBlank(kind: kind, value: localValue)) {
            return .pull
        }
        if remoteHash == baseline || (baseline == nil && isBlank(kind: kind, value: remoteValue)) {
            return .push
        }
        return .conflict
    }

    /// Human-readable preview summary shown before replacing local data with desktop data.
    static func summary(kind: SyncScopeKind, value: JSON) -> String {
        switch kind {
        case .preferences:
            let items = [
                ("称呼", value.string("address")),
                ("关系", value.string("relationship")),
                ("口头禅", value.string("catchphrase")),
                ("备注", value.string("notes")),
            ].filter { !$0.1.isEmpty }.map { "\($0.0)：\($0.1)" }
            return items.isEmpty ? "电脑上的相处方式为空" : items.joined(separator: "\n")
        case .worldbook:
            let entries = value.rows("entries")
            let enabled = value["enabled"] as? Bool ?? true
            let budget = Int(value.number("budget", 2400))
            let titles = entries.prefix(5).map { $0.string("title") }.filter { !$0.isEmpty }
            let preview = titles.isEmpty ? "" : "\n条目：" + titles.joined(separator: "、")
            return "状态：\(enabled ? "启用" : "停用")，预算 \(budget) 字，共 \(entries.count) 条\(preview)"
        case .model:
            let base = value.string("baseUrl")
            let model = value.string("model")
            let mem = value.string("memoryModel")
            let on = value.flag("enabled")
            return "在线对话：\(on ? "开启" : "关闭")\n地址：\(base.isEmpty ? "未填写" : base)\n聊天模型：\(model.isEmpty ? "未填写" : model)\n记忆模型：\(mem.isEmpty ? "未填写" : mem)"
        case .memories:
            let rows = value.rows("rows")
            let preview = rows.prefix(4).map { String($0.string("text").prefix(40)) }
            return "共 \(rows.count) 条长期记忆" + (preview.isEmpty ? "" : "\n" + preview.joined(separator: "\n"))
        case .events:
            let rows = value.rows("rows")
            let preview = rows.prefix(4).map { "\($0.string("title")) (\($0.string("when")))" }
            return "共 \(rows.count) 个重要事件" + (preview.isEmpty ? "" : "\n" + preview.joined(separator: "\n"))
        case .summaries:
            let rows = value.rows("rows")
            return "共 \(rows.count) 条会话摘要"
        case .care:
            return "饱腹 \(Int(value.number("hunger"))) / 精力 \(Int(value.number("energy"))) / 洁净 \(Int(value.number("cleanliness")))"
        case .wardrobe:
            let outfit = value.string("outfit")
            let pose = value.string("pose")
            let expr = value.string("expression")
            return "服饰：\(outfit)，姿态：\(pose)" + (expr.isEmpty ? "" : "，表情：\(expr)")
        default:
            return kind.label
        }
    }

    static func retryDelay(failures: Int) -> TimeInterval {
        [0, 1, 3, 10, 60, 300][min(5, max(0, failures))]
    }

    /// Computes remaining wait before next scheduled sync attempt.
    static func syncWait(lastCheckedAt: Double, failures: Int, quietMinutes: Int, now: Double) -> TimeInterval {
        guard lastCheckedAt > 0, now >= lastCheckedAt else { return 0 }
        let interval: TimeInterval
        if quietMinutes <= 0 {
            interval = failures > 0 ? retryDelay(failures: failures) : 300
        } else {
            if failures >= 3 {
                interval = 3600
            } else if failures > 0 {
                interval = 1800
            } else {
                interval = TimeInterval(quietMinutes * 60)
            }
        }
        return max(0, (lastCheckedAt + interval) - now)
    }

    /// Computes retained message IDs after merging remote ordered window (max 500).
    static func mergedMessageOrder(localIDs: [String], remoteOrderedIDs: [String]) -> [String] {
        let remoteSet = Set(remoteOrderedIDs)
        let localOnly = localIDs.filter { !remoteSet.contains($0) }
        let combined = localOnly + remoteOrderedIDs
        return Array(combined.suffix(transcriptWindow))
    }

    /// Validates whether a group chat record is eligible for cross-device sync.
    static func isSyncableGroupRecord(_ record: JSON) -> Bool {
        let status = record.string("status")
        guard ["completed", "cancelled", "interrupted", "failed"].contains(status) else { return false }
        let participants = record.rows("participants")
        let ids = Set(participants.map { $0.string("characterId") }.filter { !$0.isEmpty })
        guard (2...4).contains(participants.count), ids.count == participants.count else { return false }
        let lines = record.rows("lines")
        guard (1...2000).contains(lines.count) else { return false }
        return lines.allSatisfy { $0.string("text").count <= 2000 }
    }

    static func groupHead(_ record: JSON) -> String {
        let lines = record.rows("lines")
        let renamed = Int(record.number("renamedAt"))
        return [String(lines.count), lines.last?.string("id") ?? "", String(renamed), renamed > 0 ? record.string("topic") : ""].joined(separator: ":")
    }

    /// Strips local-only memory candidate/confirmation fields before uploading a group record.
    static func sanitizedGroupForUpload(_ record: JSON) -> JSON {
        var copy = record
        copy.removeValue(forKey: "candidate")
        copy.removeValue(forKey: "confirmed")
        return copy
    }
}

/// Coordinates network route probing, pairing, 3-way sync, conversation merge, group sync, and chunked package transfer.
nonisolated final class SyncCoordinator: Sendable {
    let client: PocketPeerClient
    let store: PeerStore

    init(store: PeerStore = PeerStore(), allowLoopback: Bool = false) {
        self.store = store
        self.client = PocketPeerClient(allowLoopback: allowLoopback)
    }

    var isPaired: Bool { store.isPaired }
    var automaticReady: Bool { isPaired && store.automatic && !store.needsReview }

    func localAdvertisedEndpoints() -> [String] {
        PocketNet.localAddresses().map(\.ip)
    }

    func pair(invite raw: String) async throws -> (address: String, scopes: Set<String>) {
        guard let invite = BoundCode.parseInvite(raw) else {
            throw PocketError("配对邀请格式无效")
        }
        if !client.allowLoopback { PocketGroup.shared.pin = try ListenerIdentity.load().1 }
        PocketGroup.shared.resetIfEmpty()
        if !PocketGroup.shared.pin.isEmpty && invite.fingerprint == PocketGroup.shared.pin {
            throw PocketError("不能扫描本机自己的配对码")
        }
        let direct = invite.endpoints.filter { !$0.hasPrefix("0.0.0.0:") }

        func attemptPair(_ candidates: [String]) async throws -> (address: String, scopes: Set<String>) {
            let ordered = PocketNet.orderPairingEndpoints(candidates, allowLoopback: client.allowLoopback)
            guard !ordered.isEmpty else {
                throw PocketError("未在局域网发现目标设备，请在对方设备手动选择网络地址后重试")
            }
            let fast = ordered.count > 1
            var lastError: Error = PocketError("无法连接对方设备，请检查同一网络或防火墙")
            for endpoint in ordered {
                let resp: JSON
                do {
                    resp = try await client.post(
                        endpoint: endpoint, fingerprint: invite.fingerprint, bearer: invite.token,
                        route: "pair", body: ["platform": "iOS", "addresses": localAdvertisedEndpoints(), "mesh": PocketGroup.shared.packet()], fastConnect: fast)
                } catch let err as PeerError where err.kind == .forbidden || err.kind == .protocolError {
                    throw err
                } catch {
                    lastError = error
                    continue
                }
                let token = resp.string("token")
                guard BoundCode.decodeBase64URL(token)?.count == 32 else {
                    throw PocketError("对方返回的配对凭据无效")
                }
                try PocketGroup.shared.receive(resp.object("mesh"), expected: invite.fingerprint, joining: true)
                let desktopAddrs = resp["addresses"] as? [String] ?? []
                try savePairing(endpoint: endpoint, fingerprint: invite.fingerprint, bearer: token, advertised: candidates + desktopAddrs)
                // Send hello so desktop pairing ring closes to green checkmark
                _ = try? await hello(endpoint: endpoint, fingerprint: invite.fingerprint, bearer: token)
                return (endpoint, store.scopes)
            }
            throw lastError
        }

        if !direct.isEmpty {
            do {
                return try await attemptPair(direct)
            } catch let err as PeerError where err.kind == .forbidden || err.kind == .protocolError {
                throw err
            } catch let err as PocketError {
                throw err
            } catch {
                if !client.allowLoopback {
                    let discovered = await PocketGroup.discoverPin(invite.fingerprint)
                    if !discovered.isEmpty {
                        return try await attemptPair(discovered)
                    }
                }
                throw error
            }
        }
        let discovered = client.allowLoopback ? [] : await PocketGroup.discoverPin(invite.fingerprint)
        return try await attemptPair(discovered)
    }

    func pair(address: String, fingerprint: String, pin: String) async throws -> (address: String, scopes: Set<String>) {
        if !PocketGroup.shared.pin.isEmpty && fingerprint == PocketGroup.shared.pin {
            throw PocketError("不能连接本机设备")
        }
        guard pin.range(of: "^\\d{8}$", options: .regularExpression) != nil else {
            throw PocketError("请输入 8 位数字配对码")
        }
        let resp = try await client.post(
            endpoint: address, fingerprint: fingerprint, bearer: pin,
            route: "pin", body: ["platform": "iOS", "addresses": localAdvertisedEndpoints()], fastConnect: false)
        let token = resp.string("token")
        guard BoundCode.decodeBase64URL(token)?.count == 32 else {
            throw PocketError("电脑返回的配对凭据无效")
        }
        let desktopAddrs = resp["addresses"] as? [String] ?? []
        try savePairing(endpoint: address, fingerprint: fingerprint, bearer: token, advertised: desktopAddrs)
        _ = try? await hello(endpoint: address, fingerprint: fingerprint, bearer: token)
        return (address, store.scopes)
    }

    private func savePairing(endpoint: String, fingerprint: String, bearer: String, advertised: [String]) throws {
        try store.add(fingerprint: fingerprint, bearer: bearer, endpoint: endpoint, replacing: true)
        store.endpoints = PocketNet.cachedRoutes(
            current: endpoint, advertised: advertised, previous: store.endpoints, allowLoopback: client.allowLoopback)
        store.failures = 0
        if let p = PocketNet.parseEndpoint(endpoint), let net = PocketNet.classify(p.host, allowLoopback: client.allowLoopback) {
            store.lastNetwork = p.host.hasPrefix("dk-") && p.port == 443 ? "加密中继" : net.rawValue
        }
    }

    struct HelloResult: Sendable {
        let endpoint: String
        let desktopScopes: Set<String>
        let otherMembers: Int
        let platform: String
        let mobile: Bool
        let characterID: String
        let characterVersion: String
        let desktopAutomatic: Bool
        let desktopNeedsReview: Bool
        let cursor: String
        let supportsWs: Bool
        let supportsModelKeys: Bool
        let supportsObjects: Bool
        let careActions: Bool
        let turns: Bool
        let addresses: [String]
    }

    func hello(endpoint: String, fingerprint: String, bearer: String) async throws -> HelloResult {
        guard !PocketGroup.shared.removed(fingerprint) else { throw PocketError("设备已移出组") }
        var body: JSON = ["platform": "iOS", "addresses": localAdvertisedEndpoints()]
        if !PocketGroup.shared.pin.isEmpty { body["mesh"] = PocketGroup.shared.packet() }
        let resp = try await client.post(endpoint: endpoint, fingerprint: fingerprint, bearer: bearer,
            route: "hello", body: body, fastConnect: true)
        if store.automatic && resp.flag("automatic") { try PocketGroup.shared.receive(resp.object("mesh"), expected: fingerprint, established: true) }
        let desktopAddrs = resp["addresses"] as? [String] ?? []
        let scopes = Set(resp["scopes"] as? [String] ?? [])
        let caps = resp["capabilities"] as? [String] ?? []
        return HelloResult(
            endpoint: endpoint,
            desktopScopes: scopes,
            otherMembers: min(999, max(0, resp["otherMembers"] as? Int ?? 0)),
            platform: resp.string("platform"),
            mobile: ["iOS", "Android"].contains(resp.string("platform")),
            characterID: resp.object("activeCharacter").string("id"),
            characterVersion: resp.object("activeCharacter").string("version"),
            desktopAutomatic: resp.flag("automatic"),
            desktopNeedsReview: resp.flag("needsReview"),
            cursor: resp.string("cursor"),
            supportsWs: caps.contains("ws"),
            supportsModelKeys: scopes.contains("credentials") && caps.contains("modelKeysV1"),
            supportsObjects: caps.contains("objects"),
            careActions: caps.contains("careAction"),
            turns: caps.contains("turns"),
            addresses: desktopAddrs)
    }

    /// Prefer a working saved address and race alternatives only on failure.
    func connect(discovered: [DiscoveredPeer] = []) async throws -> HelloResult {
        guard let creds = store.credentials(), !store.address.isEmpty else {
            throw PocketError("尚未加入设备组")
        }
        var pool: [String] = []
        var seen = Set<String>()
        let extra = discovered.filter { $0.fingerprint == creds.fingerprint }.map(\.address)
        var gossiped = PocketGroup.shared.routes(creds.fingerprint)
        if let relay = PocketNet.relayAddress(creds.fingerprint) { gossiped.append(relay) }
        for ep in ([store.address] + extra + PocketGroup.shared.nearby(creds.fingerprint) + gossiped + store.endpoints) {
            guard let p = PocketNet.parseEndpoint(ep),
                PocketNet.validPort(p) || client.allowLoopback,
                PocketNet.classify(p.host, allowLoopback: client.allowLoopback) != nil
            else { continue }
            if seen.insert(ep).inserted {
                pool.append(ep)
                if pool.count >= 32 { break }
            }
        }
        if !client.allowLoopback { pool = PocketNet.reconnectRoutes(pool) }
        let localLAN = PocketNet.localAddresses().filter { $0.network == .lan && PocketNet.ipv4Bytes($0.ip) != nil }
        let direct = pool.filter { ep in
            guard let p = PocketNet.parseEndpoint(ep) else { return false }
            return localLAN.contains { PocketNet.sameIPv4Subnet($0.ip, p.host, prefixBits: $0.prefix) }
        }
        let remote = pool.filter { !direct.contains($0) }

        var lastIssue: PeerError?
        func probeBatch(_ endpoints: [String]) async throws -> HelloResult? {
            guard !endpoints.isEmpty else { return nil }
            return try await withThrowingTaskGroup(of: Result<HelloResult, PeerError>?.self) { group in
                for ep in endpoints {
                    group.addTask {
                        do {
                            if ep.hasPrefix("dk-") { try await Task.sleep(for: .milliseconds(350)) }
                            return .success(try await self.hello(endpoint: ep, fingerprint: creds.fingerprint, bearer: creds.bearer))
                        } catch let err as PeerError {
                            if err.kind == .forbidden { throw err }
                            return .failure(err)
                        } catch {
                            return nil
                        }
                    }
                }
                for try await item in group {
                    switch item {
                    case .success(let hit): group.cancelAll(); return hit
                    case .failure(let error): if lastIssue == nil { lastIssue = error }
                    case nil: break
                    }
                }
                return nil
            }
        }

        func probe(_ routes: [String]) async throws -> HelloResult? {
            let pending = routes.filter { ep in
                guard let parts = PocketNet.parseEndpoint(ep) else { return false }
                return client.allowLoopback || PocketNet.permits(parts.host)
            }
            for start in stride(from: 0, to: pending.count, by: 4) {
                if Task.isCancelled { throw CancellationError() }
                if let hit = try await probeBatch(Array(pending.dropFirst(start).prefix(4))) { return hit }
            }
            return nil
        }
        var resolved = try await probe(direct)
        if resolved == nil { resolved = try await probe(remote) }
        if resolved == nil && !client.allowLoopback && discovered.isEmpty {
            let fresh = await PocketGroup.discoverPin(creds.fingerprint, timeoutSeconds: 1.5)
            if !fresh.isEmpty {
                _ = PocketGroup.shared.discovered(creds.fingerprint, routes: fresh)
                let unseen = fresh.filter { !seen.contains($0) }
                if !unseen.isEmpty {
                    resolved = try await probeBatch(unseen)
                }
            }
        }
        if let hit = resolved {
            store.platform = hit.platform
            store.address = hit.endpoint
            store.endpoints = PocketNet.cachedRoutes(
                current: hit.endpoint, advertised: hit.addresses, previous: store.endpoints,
                allowLoopback: client.allowLoopback)
            if let p = PocketNet.parseEndpoint(hit.endpoint),
                let net = PocketNet.classify(p.host, allowLoopback: client.allowLoopback)
            {
                store.lastNetwork = p.host.hasPrefix("dk-") && p.port == 443 ? "加密中继" : net.rawValue
            }
            return hit
        }
        throw lastIssue ?? PeerError(kind: .network, message: "请确认设备在线并核对网络与高级设置")
    }

    func verifyAndSaveEndpoint(_ endpoint: String) async throws -> HelloResult {
        guard let creds = store.credentials() else { throw PocketError("尚未加入设备组") }
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PocketNet.parseEndpoint(trimmed) != nil else { throw PocketError("请输入设备地址和端口") }
        let res = try await hello(endpoint: trimmed, fingerprint: creds.fingerprint, bearer: creds.bearer)
        store.address = trimmed
        store.endpoints = PocketNet.cachedRoutes(
            current: trimmed, advertised: res.addresses, previous: store.endpoints,
            allowLoopback: client.allowLoopback)
        if let p = PocketNet.parseEndpoint(trimmed),
            let net = PocketNet.classify(p.host, allowLoopback: client.allowLoopback)
        {
            store.lastNetwork = p.host.hasPrefix("dk-") && p.port == 443 ? "加密中继" : net.rawValue
        }
        return res
    }

    func request(route: String, body: JSON = [:], endpoint: String? = nil, fastConnect: Bool = false) async throws -> JSON {
        guard let creds = store.credentials() else { throw PocketError("尚未加入设备组") }
        let target = endpoint ?? store.address
        guard !target.isEmpty else { throw PocketError("尚未加入设备组") }
        return try await client.post(
            endpoint: target, fingerprint: creds.fingerprint, bearer: creds.bearer,
            route: route, body: body, fastConnect: fastConnect)
    }

    func desktopHandlesCare(characterID: String, version: String) async -> Bool {
        guard automaticReady, store.scopes.contains("messages") else { return false }
        let scope: JSON = ["kind": "messages", "characterId": characterID, "version": version]
        let resp = try? await request(route: "messages", body: ["op": "care", "scope": scope], fastConnect: true)
        return resp?.flag("handled") == true
    }

    /// Streaming + resumable bidirectional package sync (`characters` / `collections`), respecting uninstall tombstones.
    /// Uses iOS background `URLSession` binary streaming (`GET/PUT /desket/v1/resources/file`) with HTTP Range
    /// & `X-Upload-Offset` resume, and falls back seamlessly to legacy JSON chunk transfer for older desktops.
    func syncResources(
        categories: [String],
        library: PackageLibrary,
        manual: Bool,
        supportsObjects: Bool = false,
        resumeCacheDirectory: URL? = nil,
        onProgress: (@Sendable (String, Double) -> Void)? = nil
    ) async throws -> (downloaded: Int, uploaded: Int) {
        let sortedCats = categories.sorted()
        guard !sortedCats.isEmpty else { return (0, 0) }
        guard let creds = store.credentials(), !store.address.isEmpty else {
            throw PocketError("尚未加入设备组")
        }
        let endpoint = store.address
        let baselineKey = "packages." + sortedCats.joined(separator: ".")
        let installed = try library.installed()
        let matchingInstalled = installed.filter {
            ($0.isCollection && sortedCats.contains("collections"))
                || (!$0.isCollection && sortedCats.contains("characters"))
        }
        let localHash = Data(matchingInstalled.map(\.id).sorted().joined(separator: ", ").utf8).digest
        let knownRev = (!manual && store.baseline(for: baselineKey) == localHash)
            ? store.remoteRevision(for: baselineKey) : nil

        var listBody: JSON = ["categories": sortedCats, "op": "list", "offset": 0]
        if let knownRev { listBody["knownRevision"] = knownRev }
        let first = try await request(route: "resources", body: listBody)
        let remoteRevision = first.string("revision")
        if first.flag("unchanged") { return (0, 0) }

        struct RemoteItem {
            let type: String
            let id: String
            let version: String
            let hash: String
            var key: String { "\(type):\(id):\(version)" }
        }
        var remoteItems: [RemoteItem] = []
        var page = first
        while true {
            if let item = page["item"] as? JSON, !item.string("hash").isEmpty {
                guard item.string("hash").range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                    throw PocketError("资源摘要无效")
                }
                remoteItems.append(
                    RemoteItem(
                        type: item.string("type"), id: item.string("id"),
                        version: item.string("version"), hash: item.string("hash")))
            }
            guard let next = page["next"] as? Int, next <= 2048 else { break }
            page = try await request(route: "resources", body: ["categories": sortedCats, "op": "list", "offset": next])
        }

        let localKeys = Set(matchingInstalled.map(\.installation))
        let remoteKeys = Set(remoteItems.map(\.key))
        let fm = FileManager.default
        let cacheDir: URL
        if let resumeCacheDirectory {
            cacheDir = resumeCacheDirectory
        } else {
            let cachesBase = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            cacheDir = cachesBase.appendingPathComponent("desket-resource-sync", isDirectory: true).appendingPathComponent(creds.fingerprint, isDirectory: true)
        }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        // Prune stale resumable partial files older than 24h
        let staleCutoff = Date().addingTimeInterval(-24 * 3600)
        if let items = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            for url in items {
                if let mod = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                    mod < staleCutoff
                {
                    try? fm.removeItem(at: url)
                }
            }
        }

        if supportsObjects {
            let remoteKeys = Set(remoteItems.map(\.key))
            var localBlobs: [String: URL] = [:]
            for pack in matchingInstalled {
                let idxURL = pack.folder.appendingPathComponent("files.json")
                guard let data = try? Data(contentsOf: idxURL),
                      let rows = try? JSONSerialization.jsonObject(with: data) as? [JSON] else { continue }
                for row in rows {
                    let sha = row.string("sha256")
                    let rel = row.string("path")
                    if sha.count == 64, rel.hasPrefix("payload/"), localBlobs[sha] == nil {
                        let url = pack.folder.appendingPathComponent(rel)
                        if fm.fileExists(atPath: url.path) { localBlobs[sha] = url }
                    }
                }
            }
            var downloadedCount = 0
            for item in remoteItems.sorted(by: { $0.type < $1.type }) {
                try Task.checkCancellation()
                if localKeys.contains(item.key) {
                    if let existing = matchingInstalled.first(where: { $0.installation == item.key }), try existing.contentHash() != item.hash {
                        throw PocketError("同版本资源内容不同，请核对 " + item.id)
                    }
                    continue
                }
                if library.isRemoved(type: item.type, packageID: item.id, version: item.version) { continue }
                let plan = try await request(route: "resources", body: ["categories": sortedCats, "op": "plan", "hash": item.hash])
                guard let manifestData = Data(base64Encoded: plan.string("manifest")),
                      let filesData = Data(base64Encoded: plan.string("files")) else { throw PocketError("资源清单无效") }
                let rows = try PackageArchive.objectIndex(manifest: manifestData, files: filesData, type: item.type, hash: item.hash)
                let stage = library.root.appendingPathComponent(".sync-obj-\(item.hash)-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: stage, withIntermediateDirectories: true)
                do {
                    try manifestData.write(to: stage.appendingPathComponent("manifest.json"))
                    try filesData.write(to: stage.appendingPathComponent("files.json"))
                    if let sigData = Data(base64Encoded: plan.string("signature")), !sigData.isEmpty {
                        try sigData.write(to: stage.appendingPathComponent("signature.json"))
                    }
                    var pathsBySha: [String: [String]] = [:]
                    var bytesBySha: [String: Int64] = [:]
                    for row in rows {
                        let rel = try PackageArchive.path(row.string("path"))
                        let sha = row.string("sha256")
                        pathsBySha[sha, default: []].append(rel)
                        bytesBySha[sha] = Int64(row.number("bytes"))
                    }
                    var missing: [String] = []
                    for (sha, rels) in pathsBySha {
                        if let existingURL = localBlobs[sha] {
                            for rel in rels {
                                let dst = stage.appendingPathComponent(rel)
                                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try fm.copyItem(at: existingURL, to: dst)
                            }
                        } else {
                            missing.append(sha)
                        }
                    }
                    if !missing.isEmpty {
                        let clientRef = client
                        let fp = creds.fingerprint
                        let tok = creds.bearer
                        let pkgHash = item.hash
                        let total = max(1, missing.count)
                        let allPaths = pathsBySha
                        let allBytes = bytesBySha
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            var iter = missing.makeIterator()
                            var completed = 0
                            for _ in 0..<min(4, missing.count) {
                                if let sha = iter.next() {
                                    let rels = allPaths[sha] ?? []
                                    let size = allBytes[sha] ?? 0
                                    group.addTask {
                                        let firstDest = stage.appendingPathComponent(rels[0])
                                        try await clientRef.downloadObject(endpoint: endpoint, fingerprint: fp, bearer: tok, packageHash: pkgHash, sha256: sha, expectedBytes: size, target: firstDest)
                                        for rel in rels.dropFirst() {
                                            let dup = stage.appendingPathComponent(rel)
                                            try FileManager.default.createDirectory(at: dup.deletingLastPathComponent(), withIntermediateDirectories: true)
                                            try FileManager.default.copyItem(at: firstDest, to: dup)
                                        }
                                    }
                                }
                            }
                            while try await group.next() != nil {
                                completed += 1
                                onProgress?("下载资源：\(item.id)", Double(completed) / Double(total))
                                if let sha = iter.next() {
                                    let rels = allPaths[sha] ?? []
                                    let size = allBytes[sha] ?? 0
                                    group.addTask {
                                        let firstDest = stage.appendingPathComponent(rels[0])
                                        try await clientRef.downloadObject(endpoint: endpoint, fingerprint: fp, bearer: tok, packageHash: pkgHash, sha256: sha, expectedBytes: size, target: firstDest)
                                        for rel in rels.dropFirst() {
                                            let dup = stage.appendingPathComponent(rel)
                                            try FileManager.default.createDirectory(at: dup.deletingLastPathComponent(), withIntermediateDirectories: true)
                                            try FileManager.default.copyItem(at: firstDest, to: dup)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    _ = try library.installStagedObjects(stage: stage, expectedType: item.type, expectedContentHash: item.hash)
                    downloadedCount += 1
                } catch {
                    try? fm.removeItem(at: stage)
                    throw error
                }
            }
            var uploadedCount = 0
            for pack in matchingInstalled.sorted(by: { $0.packageType < $1.packageType }) where !remoteKeys.contains(pack.installation) {
                try Task.checkCancellation()
                let manifestData = try Data(contentsOf: pack.folder.appendingPathComponent("manifest.json"))
                let filesData = try Data(contentsOf: pack.folder.appendingPathComponent("files.json"))
                let sigData = try? Data(contentsOf: pack.folder.appendingPathComponent("signature.json"))
                let contentHash = try pack.contentHash()
                var prepBody: JSON = [
                    "categories": sortedCats, "op": "missing", "type": pack.packageType, "hash": contentHash,
                    "manifest": manifestData.base64EncodedString(), "files": filesData.base64EncodedString(),
                ]
                if let sigData { prepBody["signature"] = sigData.base64EncodedString() }
                let prep = try await request(route: "resources", body: prepBody)
                let tid = prep.string("id")
                let missing = prep["missing"] as? [String] ?? []
                if !missing.isEmpty {
                    let rows = try JSONSerialization.jsonObject(with: filesData) as? [JSON] ?? []
                    var fileBySha: [String: (URL, Int64)] = [:]
                    for row in rows {
                        let sha = row.string("sha256")
                        if fileBySha[sha] == nil {
                            fileBySha[sha] = (pack.folder.appendingPathComponent(try PackageArchive.path(row.string("path"))), Int64(row.number("bytes")))
                        }
                    }
                    let clientRef = client
                    let fp = creds.fingerprint
                    let tok = creds.bearer
                    let map = fileBySha
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        var iter = missing.makeIterator()
                        for _ in 0..<min(4, missing.count) {
                            if let sha = iter.next(), let (url, size) = map[sha] {
                                group.addTask {
                                    try await clientRef.uploadObject(endpoint: endpoint, fingerprint: fp, bearer: tok, transferID: tid, sha256: sha, source: url, expectedBytes: size)
                                }
                            }
                        }
                        while try await group.next() != nil {
                            if let sha = iter.next(), let (url, size) = map[sha] {
                                group.addTask {
                                    try await clientRef.uploadObject(endpoint: endpoint, fingerprint: fp, bearer: tok, transferID: tid, sha256: sha, source: url, expectedBytes: size)
                                }
                            }
                        }
                    }
                }
                let commit = try await request(route: "resources", body: ["categories": sortedCats, "op": "commit-objects", "id": tid])
                uploadedCount += Int(commit.number("added"))
            }
            if downloadedCount == 0 && uploadedCount == 0 && !remoteRevision.isEmpty {
                store.setBaseline(localHash, for: baselineKey)
                store.setRemoteRevision(remoteRevision, for: baselineKey)
            }
            return (downloadedCount, uploadedCount)
        }

        // 1. Download missing packages from desktop (skip tombstoned ones) with HTTP Range resume
        var staged: [PackageLibrary.Preview] = []
        var stagedArchives: [String: URL] = [:]
        do {
            for item in remoteItems {
                try Task.checkCancellation()
                if localKeys.contains(item.key) {
                    if let existing = matchingInstalled.first(where: { $0.installation == item.key }), try existing.contentHash() != item.hash {
                        throw PocketError("同版本资源内容不同，请核对 " + item.id)
                    }
                    continue
                }
                if library.isRemoved(type: item.type, packageID: item.id, version: item.version) { continue }
                if staged.count >= SyncProtocol.maxBatchItems { break }

                let dl = try await request(route: "resources", body: [
                    "categories": sortedCats, "op": "download", "hash": item.hash,
                ])
                let dlID = dl.string("id")
                let totalSize = Int64(dl.number("size"))
                let archiveSha = dl.string("archiveSha256")
                let supportsStream = dl.flag("stream")
                guard !dlID.isEmpty, (22...Int64(SyncProtocol.maxArchiveBytes)).contains(totalSize) else {
                    throw PocketError("电脑资源包大小无效")
                }

                let partURL = cacheDir.appendingPathComponent("dl-\(item.hash).petpkg.part")
                let metaURL = cacheDir.appendingPathComponent("dl-\(item.hash).meta")
                let resumeURL = cacheDir.appendingPathComponent("dl-\(item.hash).resume")
                let expectedMeta = "\(archiveSha):\(totalSize)"
                var resumeOffset: Int64 = 0

                if fm.fileExists(atPath: partURL.path),
                    let savedMeta = try? String(contentsOf: metaURL, encoding: .utf8),
                    savedMeta == expectedMeta
                {
                    let existing = (try? partURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                    if existing > 0 && existing <= totalSize {
                        resumeOffset = existing
                    }
                }
                if resumeOffset == 0 {
                    try? fm.removeItem(at: partURL)
                    if !fm.fileExists(atPath: resumeURL.path) {
                        try? expectedMeta.write(to: metaURL, atomically: true, encoding: .utf8)
                    } else if (try? String(contentsOf: metaURL, encoding: .utf8)) != expectedMeta {
                        try? fm.removeItem(at: resumeURL)
                        try? expectedMeta.write(to: metaURL, atomically: true, encoding: .utf8)
                    }
                }

                if supportsStream {
                    var alreadyDone = false
                    if resumeOffset == totalSize {
                        if archiveSha.isEmpty || (try? PocketPeerClient.sha256File(partURL)) == archiveSha {
                            alreadyDone = true
                        } else {
                            try? fm.removeItem(at: partURL)
                            resumeOffset = 0
                        }
                    }
                    if !alreadyDone {
                        onProgress?("下载资源包：\(item.id)", Double(resumeOffset) / Double(max(1, totalSize)))
                        let finalBytes = try await client.downloadFile(
                            endpoint: endpoint,
                            fingerprint: creds.fingerprint,
                            bearer: creds.bearer,
                            id: dlID,
                            target: partURL,
                            offset: resumeOffset,
                            expectedEtag: archiveSha.isEmpty ? nil : archiveSha,
                            totalSize: totalSize,
                            resumeDataURL: resumeURL
                        ) { received in
                            onProgress?("下载资源包：\(item.id)", Double(received) / Double(max(1, totalSize)))
                        }
                        guard finalBytes == totalSize else {
                            throw PocketError("资源包下载未完成，稍后将继续续传")
                        }
                    }
                    if !archiveSha.isEmpty {
                        let actualSha = try PocketPeerClient.sha256File(partURL)
                        guard actualSha == archiveSha else {
                            try? fm.removeItem(at: partURL)
                            try? fm.removeItem(at: metaURL)
                            try? fm.removeItem(at: resumeURL)
                            throw PocketError("下载的资源包校验不匹配，请重试")
                        }
                    }
                } else {
                    // Legacy JSON Base64 chunked download with block-aligned resume
                    let chunk = Int64(SyncProtocol.chunkSize)
                    let aligned = (resumeOffset / chunk) * chunk
                    if !fm.fileExists(atPath: partURL.path) {
                        fm.createFile(atPath: partURL.path, contents: nil)
                    }
                    let fh = try FileHandle(forUpdating: partURL)
                    defer { try? fh.close() }
                    try fh.truncate(atOffset: UInt64(aligned))
                    try fh.seekToEnd()
                    var offset = aligned
                    onProgress?("下载资源包：\(item.id)", Double(offset) / Double(max(1, totalSize)))
                    while offset < totalSize {
                        try Task.checkCancellation()
                        let chunkResp = try await request(route: "resources", body: [
                            "categories": sortedCats, "op": "read", "id": dlID, "offset": Int(offset),
                        ])
                        guard let data = Data(base64Encoded: chunkResp.string("data")), !data.isEmpty else {
                            throw PocketError("资源包分块数据无效")
                        }
                        try fh.write(contentsOf: data)
                        offset += Int64(data.count)
                        onProgress?("下载资源包：\(item.id)", Double(offset) / Double(max(1, totalSize)))
                    }
                }

                let preview = try library.preview(partURL)
                guard try preview.pack.contentHash() == item.hash else {
                    preview.discard()
                    try? fm.removeItem(at: partURL)
                    try? fm.removeItem(at: metaURL)
                    try? fm.removeItem(at: resumeURL)
                    throw PocketError("同步资源包摘要不匹配")
                }
                staged.append(preview)
                stagedArchives[preview.pack.id] = partURL
                try? fm.removeItem(at: metaURL)
                try? fm.removeItem(at: resumeURL)
                _ = try? await request(route: "resources", body: [
                    "categories": sortedCats, "op": "release", "id": dlID,
                ])
            }
            if !staged.isEmpty {
                try library.validateDependencies(staged: staged.map(\.pack))
                for item in staged.sorted(by: { $0.pack.packageType < $1.pack.packageType }) {
                    guard let archive = stagedArchives[item.pack.id] else { throw packageError("待确认资源包缺失") }
                    _ = try library.install(item, trustedSync: true)
                    try? fm.removeItem(at: archive)
                }
            }
        } catch {
            for item in staged { item.discard() }
            // Keep partial `.part`/`.resume` files on disk and active download on desktop for seamless resume
            throw error
        }

        // 2. Upload local packages missing on desktop with binary PUT + X-Upload-Offset resume
        var uploadedCount = 0
        let toUpload = matchingInstalled.filter { !remoteKeys.contains($0.installation) }.prefix(SyncProtocol.maxBatchItems)
        if !toUpload.isEmpty {
            for pack in toUpload {
                try Task.checkCancellation()
                let zipURL = cacheDir.appendingPathComponent("up-\(pack.id).petpkg")
                let shaURL = cacheDir.appendingPathComponent("up-\(pack.id).sha256")
                if !fm.fileExists(atPath: zipURL.path) || !fm.fileExists(atPath: shaURL.path) {
                    let tmpZip = cacheDir.appendingPathComponent("up-\(pack.id).tmp")
                    try PackageArchive.pack(folder: pack.folder, to: tmpZip)
                    if fm.fileExists(atPath: zipURL.path) { try? fm.removeItem(at: zipURL) }
                    try fm.moveItem(at: tmpZip, to: zipURL)
                    let digest = try PocketPeerClient.sha256File(zipURL)
                    try digest.write(to: shaURL, atomically: true, encoding: .utf8)
                }
                let size = (try zipURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                guard (22...Int64(SyncProtocol.maxArchiveBytes)).contains(size) else { continue }
                let archiveSha = (try String(contentsOf: shaURL, encoding: .utf8))
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let begin = try await request(route: "resources", body: [
                    "categories": sortedCats, "op": "begin", "type": pack.packageType,
                    "size": Int(size), "sha256": archiveSha,
                ])
                let upID = begin.string("id")
                guard !upID.isEmpty else { throw PocketError("电脑拒绝资源包上传") }
                var serverWritten = min(size, max(0, Int64(begin.number("written"))))
                let supportsStream = begin.flag("stream")

                if serverWritten < size {
                    if supportsStream {
                        var attempts = 0
                        while serverWritten < size {
                            try Task.checkCancellation()
                            attempts += 1
                            do {
                                onProgress?("上传资源包：\(pack.identity)", Double(serverWritten) / Double(max(1, size)))
                                serverWritten = try await client.uploadFile(
                                    endpoint: endpoint,
                                    fingerprint: creds.fingerprint,
                                    bearer: creds.bearer,
                                    id: upID,
                                    source: zipURL,
                                    offset: serverWritten,
                                    totalSize: size,
                                    scratchDir: cacheDir
                                ) { sent in
                                    onProgress?("上传资源包：\(pack.identity)", Double(sent) / Double(max(1, size)))
                                }
                            } catch let mismatch as UploadOffsetMismatchError {
                                if attempts >= 2 { throw PocketError("上传偏移不一致，请重试") }
                                serverWritten = min(size, max(0, mismatch.serverWritten))
                            }
                        }
                    } else {
                        // Legacy JSON Base64 chunked upload from serverWritten
                        let fh = try FileHandle(forReadingFrom: zipURL)
                        defer { try? fh.close() }
                        try fh.seek(toOffset: UInt64(serverWritten))
                        var offset = serverWritten
                        onProgress?("上传资源包：\(pack.identity)", Double(offset) / Double(max(1, size)))
                        while offset < size {
                            try Task.checkCancellation()
                            guard let chunk = try fh.read(upToCount: SyncProtocol.chunkSize), !chunk.isEmpty else { break }
                            _ = try await request(route: "resources", body: [
                                "categories": sortedCats, "op": "write", "id": upID, "offset": Int(offset),
                                "data": chunk.base64EncodedString(),
                            ])
                            offset += Int64(chunk.count)
                            onProgress?("上传资源包：\(pack.identity)", Double(offset) / Double(max(1, size)))
                        }
                    }
                }
                _ = try await request(route: "resources", body: [
                    "categories": sortedCats, "op": "finish", "id": upID,
                ])
                try? fm.removeItem(at: zipURL)
                try? fm.removeItem(at: shaURL)
            }
            let committed = try await request(route: "resources", body: [
                "categories": sortedCats, "op": "commit",
            ])
            uploadedCount = Int(committed.number("added"))
        }

        if uploadedCount == 0 && staged.isEmpty && !remoteRevision.isEmpty {
            let refreshed = try library.installed().filter {
                ($0.isCollection && sortedCats.contains("collections"))
                    || (!$0.isCollection && sortedCats.contains("characters"))
            }
            let newHash = Data(refreshed.map(\.id).sorted().joined(separator: ", ").utf8).digest
            store.setBaseline(newHash, for: baselineKey)
            store.setRemoteRevision(remoteRevision, for: baselineKey)
        }
        return (staged.count, uploadedCount)
    }
}
