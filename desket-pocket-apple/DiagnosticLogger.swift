import Foundation
import os

/// Structured diagnostic logger aligned with desket PC `desket-diagnostics` schema v2.
/// Persists redacted JSONL records under `Application Support/platform-diagnostics/<runId>-<bootId>/0.jsonl`
/// with size-based rotation and a thread-safe in-memory tail for UI preview.
final class DiagnosticLogger: @unchecked Sendable {
    static let shared = DiagnosticLogger()
    static let format = "desket-diagnostics"
    static let schemaVersion = 2

    private static let maxFileBytes = 5 * 1024 * 1024
    private static let maxFiles = 4
    private static let maxMemoryEvents = 200

    enum Level: String, CaseIterable {
        case trace, debug, info, warn, error, fatal
    }

    enum Category: String {
        case action, business, state, system, error, performance, recovery
    }

    enum Status: String {
        case started, succeeded, rejected, failed, cancelled, stopped, partial
    }

    struct Entry: Identifiable, Sendable {
        let id: String
        let sequence: Int64
        let utcTime: String
        let level: Level
        let category: Category
        let status: Status
        let module: String
        let code: String
        let redactedJSON: String
        let rawJSON: String
        let errorCode: String?
    }

    private let runID = UUID().uuidString.lowercased()
    private let processBootID = UUID().uuidString.lowercased()
    private let startUptime = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "desket.diagnostics.logger", qos: .utility)
    private let osLog = os.Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.desket.pocket", category: "diagnostics")

    private var seq: Int64 = 0
    private var entries: [Entry] = []
    private var activeFileIndex = 0
    private var writeFailure: String?
    private var rootDir: URL { URL.applicationSupportDirectory.appendingPathComponent("platform-diagnostics", isDirectory: true) }
    private lazy var logDir: URL = {
        URL.applicationSupportDirectory
            .appendingPathComponent("platform-diagnostics", isDirectory: true)
            .appendingPathComponent("\(runID)-\(processBootID)", isDirectory: true)
    }()

    private let sensitiveKeys = [
        "token", "secret", "key", "password", "authorization",
        "cookie", "bearer", "prompt", "message", "content",
        "url", "address", "peer", "path", "email", "phone",
    ]

    private init() {
        info(
            module: "app.lifecycle",
            code: "app.started",
            category: .system,
            status: .succeeded,
            details: [
                "version": AppVersionInfo.shortVersion,
                "build": AppVersionInfo.buildNumber,
                "os": ProcessInfo.processInfo.operatingSystemVersionString,
            ]
        )
    }

    func info(
        module: String,
        code: String,
        category: Category = .state,
        status: Status = .succeeded,
        details: [String: Any] = [:],
        scope: [String: String] = [:]
    ) {
        log(level: .info, category: category, status: status, module: module, code: code, details: details, scope: scope, error: nil)
    }

    func trace(module: String, code: String, details: [String: Any] = [:], scope: [String: String] = [:]) {
        log(level: .trace, category: .state, status: .succeeded, module: module, code: code, details: details, scope: scope, error: nil)
    }

    func debug(module: String, code: String, details: [String: Any] = [:], scope: [String: String] = [:]) {
        log(level: .debug, category: .state, status: .succeeded, module: module, code: code, details: details, scope: scope, error: nil)
    }

    func warn(
        module: String,
        code: String,
        category: Category = .system,
        status: Status = .partial,
        details: [String: Any] = [:],
        scope: [String: String] = [:],
        error: Error? = nil
    ) {
        log(level: .warn, category: category, status: status, module: module, code: code, details: details, scope: scope, error: error)
    }

    func error(
        module: String,
        code: String,
        error: Error?,
        category: Category = .error,
        status: Status = .failed,
        details: [String: Any] = [:],
        scope: [String: String] = [:]
    ) {
        log(level: .error, category: category, status: status, module: module, code: code, details: details, scope: scope, error: error)
    }

    func fatal(module: String, code: String, error: Error? = nil, details: [String: Any] = [:], scope: [String: String] = [:]) {
        log(level: .fatal, category: .error, status: .failed, module: module, code: code, details: details, scope: scope, error: error)
    }

    func log(
        level: Level,
        category: Category,
        status: Status,
        module: String,
        code: String,
        details: [String: Any] = [:],
        scope: [String: String] = [:],
        error: Error? = nil
    ) {
        let eventID = UUID().uuidString.lowercased()
        let normalizedCode = normalizeCode(code)
        let utc = ISO8601DateFormatter.diagnostics.string(from: Date())
        let monotonicMs = Int64(max(0, (ProcessInfo.processInfo.systemUptime - startUptime) * 1000))

        var redactedFields: [String] = []
        var safeDetails: [String: Any] = [:]
        var rawDetails: [String: Any] = [:]
        for (k, v) in details {
            let strVal = String(describing: v)
            rawDetails[k] = String(strVal.prefix(240))
            let lowerKey = k.lowercased()
            if sensitiveKeys.contains(where: { lowerKey.contains($0) }) {
                safeDetails[k] = "[redacted]"
                redactedFields.append("details.\(k)")
            } else {
                let sanitized = redactText(strVal)
                if sanitized != strVal { redactedFields.append("details.\(k)") }
                if v is Bool || v is Int || v is Double {
                    safeDetails[k] = v
                } else {
                    safeDetails[k] = String(sanitized.prefix(240))
                }
            }
        }

        let allowedScope: Set<String> = [
            "traceId", "spanId", "parentSpanId", "instanceId", "profileId",
            "worldId", "characterId", "packageId", "packageVersion", "incidentId", "buildId",
        ]
        let safeScope = scope.filter { allowedScope.contains($0.key) && !$0.value.isEmpty }
            .mapValues { String($0.prefix(96)) }

        let errCode: String? = error.map { err in
            let desc = err.localizedDescription
            if let range = desc.range(of: "HTTP [1-5][0-9]{2}", options: .regularExpression) {
                return String(desc[range]).lowercased().replacingOccurrences(of: " ", with: ".")
            }
            return String(describing: type(of: err))
        }

        lock.lock()
        seq += 1
        let currentSeq = seq
        lock.unlock()

        func encode(redact: Bool) -> String {
            var obj: [String: Any] = [
                "format": Self.format,
                "schemaVersion": Self.schemaVersion,
                "eventId": eventID,
                "runId": runID,
                "processBootId": processBootID,
                "utcTime": utc,
                "monotonicMs": monotonicMs,
                "sequence": currentSeq,
                "level": level.rawValue,
                "category": category.rawValue,
                "status": status.rawValue,
                "process": "host",
                "module": module,
                "code": normalizedCode,
                "details": redact ? safeDetails : rawDetails,
            ]
            if !safeScope.isEmpty { obj["scope"] = safeScope }
            if redact && !redactedFields.isEmpty { obj["redactedFields"] = Array(Set(redactedFields)).sorted() }
            if let err = error {
                var errObj: [String: Any] = [
                    "type": String(describing: type(of: err)),
                    "code": errCode ?? "unknown",
                ]
                let desc = err.localizedDescription
                if !desc.isEmpty {
                    errObj["message"] = redact ? String(redactText(desc).prefix(160)) : String(desc.prefix(240))
                }
                obj["error"] = errObj
            }
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }

        let entry = Entry(
            id: eventID,
            sequence: currentSeq,
            utcTime: utc,
            level: level,
            category: category,
            status: status,
            module: module,
            code: normalizedCode,
            redactedJSON: encode(redact: true),
            rawJSON: encode(redact: false),
            errorCode: errCode
        )

        lock.lock()
        entries.append(entry)
        if entries.count > Self.maxMemoryEvents {
            entries.removeFirst(entries.count - Self.maxMemoryEvents)
        }
        lock.unlock()

        switch level {
        case .error, .fatal:
            osLog.error("\(module, privacy: .public) \(normalizedCode, privacy: .public) seq=\(currentSeq)")
        case .warn:
            osLog.warning("\(module, privacy: .public) \(normalizedCode, privacy: .public) seq=\(currentSeq)")
        default:
            osLog.info("\(module, privacy: .public) \(normalizedCode, privacy: .public) seq=\(currentSeq)")
        }

        let line = entry.redactedJSON
        queue.async { [weak self] in
            self?.persist(line)
        }
    }

    private func persist(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        var target = logDir.appendingPathComponent("\(activeFileIndex).jsonl")
        let lineData = Data((line + "\n").utf8)
        if let attrs = try? fm.attributesOfItem(atPath: target.path),
           let size = attrs[.size] as? Int,
           size + lineData.count > Self.maxFileBytes {
            activeFileIndex = (activeFileIndex + 1) % Self.maxFiles
            target = logDir.appendingPathComponent("\(activeFileIndex).jsonl")
            try? Data().write(to: target, options: .atomic)
        }
        do {
            if let handle = try? FileHandle(forWritingTo: target) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: lineData)
            } else { try lineData.write(to: target, options: .atomic) }
            writeFailure = nil
        } catch { writeFailure = String(describing: type(of: error)) }
    }

    func snapshot() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.reversed()
    }

    var totalCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    var errorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { $0.level == .error || $0.level == .fatal }.count
    }

    var warnCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.filter { $0.level == .warn }.count
    }

    func diskUsageBytes() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: logDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return urls.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    func exportJSONL(redact: Bool) -> String {
        var lines: [String: String] = [:]
        func add(_ line: String) {
            guard let data = line.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = object["eventId"] as? String else { return }
            lines[id] = line
        }
        if let runs = try? FileManager.default.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil) {
            for run in runs where run.hasDirectoryPath {
                if let files = try? FileManager.default.contentsOfDirectory(at: run, includingPropertiesForKeys: nil) {
                    for file in files.filter({ $0.pathExtension == "jsonl" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        if let text = try? String(contentsOf: file, encoding: .utf8) { text.split(whereSeparator: { $0.isNewline }).forEach { add(String($0)) } }
                    }
                }
            }
        }
        lock.lock(); entries.forEach { add(redact ? $0.redactedJSON : $0.rawJSON) }; lock.unlock()
        return lines.values.joined(separator: "\n")
    }

    var historyRuns: Int { (try? FileManager.default.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil).filter { $0.hasDirectoryPath }.count) ?? 0 }
    var lastWriteFailure: String? { writeFailure }
    var latestErrorSummary: String? {
        lock.lock()
        defer { lock.unlock() }
        return entries.reversed().first(where: { $0.level == .error || $0.level == .fatal }).map { "\($0.code)（\($0.status.rawValue)）" }
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            if let urls = try? fm.contentsOfDirectory(at: self.rootDir, includingPropertiesForKeys: nil) {
                for url in urls { try? fm.removeItem(at: url) }
            }
            self.activeFileIndex = 0
            self.writeFailure = nil
        }
    }

    private func normalizeCode(_ raw: String) -> String {
        let lower = raw.lowercased()
            .replacingOccurrences(of: "[^a-z0-9.-]", with: ".", options: .regularExpression)
            .replacingOccurrences(of: "\\.{2,}", with: ".", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if lower.range(of: "^[a-z][a-z0-9]*(?:[.-][a-z0-9]+)+$", options: .regularExpression) != nil {
            return lower
        }
        return String("app.event.\(lower)".prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private func redactText(_ input: String) -> String {
        var out = input.replacingOccurrences(of: "https?://\\S+", with: "https://[redacted]", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: "(Bearer\\s+)\\S+", with: "$1[redacted]", options: [.regularExpression, .caseInsensitive])
        return out
    }
}

typealias RuntimeLogger = DiagnosticLogger

private extension ISO8601DateFormatter {
    static let diagnostics: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
