import Foundation
import SQLite3

/// A short-lived connection. Never keep a transaction open during a model or bridge call.
private nonisolated final class TranscriptDatabase {
    private var db: OpaquePointer?
    private let failure = PocketError("聊天记录读写失败，请检查可用空间后重试")

    init(_ root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("pocket-history.db")
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw failure
        }
        sqlite3_busy_timeout(db, 1500)
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func run(_ sql: String, _ args: [String] = [], position: ((Int64) -> Void)? = nil) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
        defer { sqlite3_finalize(statement) }
        for (index, arg) in args.enumerated() {
            guard !arg.utf8.contains(0),
                sqlite3_bind_text(statement, Int32(index + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw failure }
        }
        var result: [String] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let value = sqlite3_column_text(statement, 0) else { throw failure }
                position?(sqlite3_column_int64(statement, 1))
                result.append(String(cString: value))
            case SQLITE_DONE: return result
            default: throw failure
            }
        }
    }

    func transaction<T>(_ action: (TranscriptDatabase) throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            switch try run("PRAGMA user_version").first {
            case "0":
                try run("CREATE TABLE profiles(owner TEXT PRIMARY KEY, revision INTEGER NOT NULL, header TEXT NOT NULL)")
                try run("""
                    CREATE TABLE messages(position INTEGER PRIMARY KEY, owner TEXT NOT NULL, session TEXT NOT NULL,
                        mid TEXT NOT NULL, event INTEGER NOT NULL, payload TEXT NOT NULL, UNIQUE(owner, session, mid))
                    """)
                try run("CREATE INDEX transcript ON messages(owner, session, position)")
                try run("CREATE INDEX recent ON messages(owner, session, event, position)")
                try run("PRAGMA user_version=1")
            case "1": break
            default: throw PocketError("不支持的聊天记录版本")
            }
            let result = try action(self)
            try run("COMMIT")
            return result
        } catch {
            _ = try? run("ROLLBACK")
            throw error
        }
    }
}

/// One writer per PocketCore. A stale instance cannot overwrite a newer character revision.
nonisolated final class TranscriptStore {
    private let file: URL
    private let owner: String
    private var active = ""
    private var totals: [String: Int] = [:]
    private var pending: JSON?
    private(set) var revision = 0
    private let invalid = PocketError("角色会话资料无效")

    init(file: URL, owner: String) {
        self.file = file
        self.owner = owner
    }

    private func transaction<T>(_ action: (TranscriptDatabase) throws -> T) throws -> T {
        try TranscriptDatabase(file.deletingLastPathComponent()).transaction(action)
    }

    private func version(_ db: TranscriptDatabase) throws -> Int {
        guard let text = try db.run("SELECT revision FROM profiles WHERE owner=?", [owner]).first else { return 0 }
        guard let value = Int(text), value > 0 else { throw invalid }
        return value
    }

    private func decode(_ text: String) throws -> JSON { try Data(text.utf8).object() }
    private func encode(_ row: JSON) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
    }

    func load(preview: Bool = false) throws -> JSON? {
        try transaction { db in
            revision = try version(db)
            if revision == 0 {
                guard FileManager.default.fileExists(atPath: file.path) else { return nil }
                return try Data(contentsOf: file).object()
            }
            guard let header = try db.run("SELECT header FROM profiles WHERE owner=?", [owner]).first else { throw invalid }
            var data = try decode(header)
            guard data.string("characterId") == owner else { throw invalid }
            active = data.string("activeSessionId")
            var directory = data.rows("sessions")
            for i in directory.indices {
                let id = directory[i].object("info").string("id")
                totals[id] = Int(directory[i].number("total"))
                if preview {
                    if id == active { directory[i]["messages"] = try page(db, id, 0, 1) }
                    continue
                }
                let recent = "SELECT position,payload FROM messages WHERE owner=? AND session=? AND event=? ORDER BY position DESC LIMIT ?"
                let sql = "SELECT payload FROM (SELECT * FROM (\(recent)) UNION ALL SELECT * FROM (\(recent))) ORDER BY position"
                directory[i]["messages"] = try db.run(sql, [owner, id, "0", "500", owner, id, "1", "30"]).map(decode)
            }
            data["sessions"] = directory
            return data
        }
    }

    private func page(_ db: TranscriptDatabase, _ session: String, _ offset: Int, _ limit: Int) throws -> [JSON] {
        try db.run("SELECT payload FROM messages WHERE owner=? AND session=? ORDER BY position DESC LIMIT ? OFFSET ?",
                   [owner, session, String(limit), String(offset)]).reversed().map(decode)
    }

    // Release SQLite before layout and file I/O. A concurrent edit invalidates the export.
    func export(_ selected: String?, consume: (String, String, JSON) throws -> Void) throws {
        try export(selected.map { Set([$0]) }, consume: consume)
    }

    func export(_ selected: Set<String>?, consume: (String, String, JSON) throws -> Void) throws {
        let db = try TranscriptDatabase(file.deletingLastPathComponent())
        let (expected, directory) = try db.transaction { db in
            guard let header = try db.run("SELECT header FROM profiles WHERE owner=?", [owner]).first else { throw invalid }
            return (try version(db), try decode(header).rows("sessions"))
        }
        for entry in directory {
            let info = entry.object("info"), id = info.string("id")
            if let selected, !selected.contains(id) { continue }
            var cursor: Int64 = 0
            while true {
                try Task.checkCancellation()
                let batch = try db.transaction { db in
                    guard try version(db) == expected else { throw invalid }
                    return try db.run("SELECT payload,position FROM messages WHERE owner=? AND session=? AND position>? ORDER BY position LIMIT 128",
                                      [owner, id, String(cursor)], position: { cursor = $0 })
                }
                for body in batch {
                    let row = try decode(body)
                    guard ["user", "assistant"].contains(row.string("role")), !row.flag("localMemory"), !row.flag("incomplete"),
                          row.string("kind") != "event", row.string("channel") != "qq",
                          !row.string("text").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    try consume(id, info.string("title"), ["role": row.string("role"), "text": row.string("text"), "time": row.number("time")])
                }
                if batch.count < 128 { break }
            }
        }
    }

    func history(_ offset: Int) throws -> JSON {
        try transaction { db in
            guard offset > 0, offset < totals[active, default: 0], try version(db) == revision else { throw PocketError("消息位置已改变") }
            return ["sessionId": active, "offset": offset, "page": try page(db, active, offset, 24)]
        }
    }

    func decorate(_ view: inout JSON) {
        if let total = totals[view.object("session").string("id")] { view["historyTotal"] = total }
    }

    // Detect conflicting IDs outside the runtime window before changing in-memory state.
    func validateSync(_ method: String, _ params: JSON) throws {
        let session: String, value: JSON
        switch method {
        case "sync.apply" where params.object("scope").string("kind") == "messages":
            session = params.object("scope").string("sessionId")
            value = params.object("value")
        case "sync.peer" where params.string("route") == "messages" && params.object("body").string("op") == "append":
            value = params.object("body")
            session = value.string("id")
        default: return
        }
        let rows = value.rows("rows")
        guard !session.isEmpty, !rows.isEmpty, rows.count <= 500 else { return }
        try transaction { db in
            for row in rows { _ = try checkSyncRow(db, [owner, session, row.string("id")], row) }
        }
    }

    private func checkSyncRow(_ db: TranscriptDatabase, _ key: [String], _ row: JSON) throws -> Bool {
        guard let old = try db.run("SELECT payload FROM messages WHERE owner=? AND session=? AND mid=?", key).first else { return false }
        let existing = try decode(old)
        guard existing.string("role") == row.string("role"), existing.string("text") == row.string("text"),
              existing.number("time") == row.number("time") else { throw PocketError("聊天记录内容冲突") }
        return true
    }

    func backupRecords() throws -> [JSON] {
        try transaction { db in
            guard try version(db) == revision,
                  let header = try db.run("SELECT header FROM profiles WHERE owner=?", [owner]).first else { throw invalid }
            var directory = try decode(header).rows("sessions")
            // Bound bridge input before loading full rows, in addition to Core's 16 MiB archive limit.
            guard let size = try db.run("SELECT coalesce(sum(length(CAST(payload AS BLOB))),0) FROM messages WHERE owner=?", [owner]).first,
                  let bytes = Int(size), bytes <= 32 * 1024 * 1024 else { throw invalid }
            for index in directory.indices {
                let id = directory[index].object("info").string("id")
                directory[index]["messages"] = try db.run("SELECT payload FROM messages WHERE owner=? AND session=? ORDER BY position", [owner,id]).map(decode)
            }
            return directory
        }
    }

    func retry() throws { if let pending { try save(pending) } }

    func save(_ snapshot: JSON) throws {
        guard snapshot.string("storage") == "sqlite-v1", snapshot.string("characterId") == owner,
              snapshot["revision"] as? Int == revision else { throw invalid }
        let replacing = snapshot.flag("replace")
        if !replacing { pending = snapshot }
        let counts: [String: Int] = try transaction { db in
            guard try version(db) == revision else { throw PocketError("角色资料已改变，请重新打开") }
            if replacing { try db.run("DELETE FROM messages WHERE owner=?", [owner]) }
            var counts: [String: Int] = [:]
            var directory: [JSON] = []
            for entry in snapshot.rows("sessions") {
                let id = entry.object("info").string("id")
                guard !id.isEmpty, counts[id] == nil, let additions = entry["additions"] as? [JSON],
                      let history = entry["history"] as? [JSON] else { throw invalid }
                var total = replacing ? 0 : totals[id, default: 0]
                let order = entry["order"] as? [String]
                for row in additions {
                    let key = [owner, id, row.string("id")]
                    if order != nil, try checkSyncRow(db, key, row) { continue }
                    try db.run("INSERT INTO messages(owner,session,mid,event,payload) VALUES(?,?,?,?,?)",
                               key + [row.string("kind") == "event" ? "1" : "0", try encode(row)])
                    total += 1
                }
                for mid in order ?? [] {
                    try db.run("UPDATE messages SET position=(SELECT MAX(position)+1 FROM messages) WHERE owner=? AND session=? AND mid=?",
                               [owner, id, mid])
                }
                counts[id] = total
                directory.append(["info": entry.object("info"), "history": history, "total": total])
            }
            guard counts[snapshot.string("activeSessionId")] != nil else { throw invalid }
            for id in totals.keys where counts[id] == nil {
                try db.run("DELETE FROM messages WHERE owner=? AND session=?", [owner, id])
            }
            var data = snapshot
            data.removeValue(forKey: "replace")
            data.removeValue(forKey: "storage")
            data.removeValue(forKey: "revision")
            data["sessions"] = directory
            try db.run("INSERT OR REPLACE INTO profiles(owner,revision,header) VALUES(?,?,?)", [owner, String(revision + 1), try encode(data)])
            return counts
        }
        active = snapshot.string("activeSessionId")
        totals = counts
        revision += 1
        pending = nil
    }
}
