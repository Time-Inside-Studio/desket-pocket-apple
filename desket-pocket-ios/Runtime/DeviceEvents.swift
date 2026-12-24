import Foundation
import CoreFoundation

// Authenticated, direct links. The same peer may have a LAN and a nearby link.
@MainActor final class DeviceEvents {
    static let changeWindowMs = 50
    static let ready: JSON = ["type": "events.ready", "v": 1]
    private static let maxEventBytes = 2048
    private static let maxLifetimeMs = 10_000
    private static let replayWindow = 256
    private let stream = UUID().uuidString.lowercased()
    private var sequence = 0
    private struct Link {
        let peer: String
        let nearby: Bool
        let active: () -> Bool
        let write: (JSON) -> Void
    }
    private var links: [ObjectIdentifier: Link] = [:]
    private var seen: [String: [String]] = [:]
    var onEvent: ((String, String, String) -> Void)?

    func attach(_ key: AnyObject, peer: String, nearby: Bool = false, active: @escaping () -> Bool, write: @escaping (JSON) -> Void) {
        guard !peer.isEmpty, active() else { return }
        links[ObjectIdentifier(key)] = Link(peer: peer, nearby: nearby, active: active, write: write)
    }

    func detach(_ key: AnyObject) {
        guard let link = links.removeValue(forKey: ObjectIdentifier(key)) else { return }
        if !links.values.contains(where: { $0.peer == link.peer }) { seen[link.peer] = nil }
    }

    func send(peer: String, topic: String, body: String, ttlMs: Int) -> Bool {
        let available = links.values.filter { $0.peer == peer && $0.active() }
        guard let link = available.first(where: { !$0.nearby }) ?? available.first else { return false }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        sequence += 1
        let frame: JSON = ["type": "event", "v": 1, "stream": stream, "seq": sequence,
                           "topic": topic, "body": body, "sentAt": now, "ttlMs": ttlMs]
        guard valid(frame, now: now) else { return false }
        link.write(frame)
        return true
    }

    func receive(_ key: AnyObject, frame: JSON) {
        guard let link = links[ObjectIdentifier(key)], let onEvent, link.active(),
              valid(frame, now: Int(Date().timeIntervalSince1970 * 1000)) else { return }
        let id = frame.string("stream") + ":" + String(frame["seq"] as? Int ?? 0)
        guard seen[link.peer]?.contains(id) != true else { return }
        seen[link.peer, default: []].append(id)
        if (seen[link.peer]?.count ?? 0) > Self.replayWindow { seen[link.peer]?.removeFirst() }
        onEvent(link.peer, frame.string("topic"), frame.string("body"))
    }

    private func valid(_ frame: JSON, now: Int) -> Bool {
        func integer(_ key: String) -> Int? {
            guard let value = frame[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
            return value as? Int
        }
        guard frame.string("type") == "event", integer("v") == 1,
              let seq = integer("seq"), (1...9_007_199_254_740_991).contains(seq),
              let sent = integer("sentAt"), let ttl = integer("ttlMs"),
              (1...Self.maxLifetimeMs).contains(ttl), sent > now - ttl, sent <= now + Self.maxLifetimeMs,
              let uuid = UUID(uuidString: frame.string("stream")), uuid.uuidString.lowercased() == frame.string("stream"),
              frame.string("topic").wholeMatch(of: #/[a-z][a-z0-9.]{0,63}/#) != nil,
              frame["body"] is String, let data = try? JSONSerialization.data(withJSONObject: frame, options: .withoutEscapingSlashes) else { return false }
        return data.count <= Self.maxEventBytes
    }
}
