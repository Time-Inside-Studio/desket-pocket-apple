import Foundation
import CoreText
import ImageIO
import UniformTypeIdentifiers

nonisolated struct ChatFiles: Sendable {
    let file: URL
    let owner: String
    let session: String
    let name: String
    let user: String
    var avatar: URL? = nil

    // desket.chat v1 limits, kept in sync with dev-specs/dialogue-context.md.
    private static let maxBytes = 8 * 1024 * 1024
    private static let maxBackupBytes = 16 * 1024 * 1024
    private static let maxMessages = 50_000
    private static let maxTextUnits = 65_536
    private let failure = PocketError("无法处理聊天记录")

    func preview(_ url: URL, backup: Bool = false) throws -> (String, Int) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let limit = backup ? Self.maxBackupBytes : Self.maxBytes
        guard let data = try input.read(upToCount: limit + 1), data.count <= limit,
              let text = String(data: data, encoding: .utf8) else { throw failure }
        let value = try data.object()
        guard value.string("format") == (backup ? "desket.role" : "desket.chat"), value.number("version") == 1, value.string("characterId") == owner,
              let sessions = value["sessions"] as? [JSON], !sessions.isEmpty else { throw failure }
        return (text, sessions.count)
    }

    private func archive(_ store: TranscriptStore, sessionIDs: Set<String>? = nil) throws -> Data {
        if let sessionIDs, sessionIDs.isEmpty { throw failure }
        var sessions: [JSON] = [], rows: [JSON] = []
        var last = "", title = "", size = 0, count = 0
        try store.export(sessionIDs) { id, label, row in
            if last != id {
                if !rows.isEmpty { sessions.append(["title": title, "messages": rows]) }
                last = id
                title = label
                rows = []
            }
            size += try JSONSerialization.data(withJSONObject: row).count
            count += 1
            guard size <= Self.maxBytes, count <= Self.maxMessages, row.string("text").utf16.count <= Self.maxTextUnits else { throw failure }
            rows.append(row)
        }
        guard !rows.isEmpty else { throw failure }
        sessions.append(["title": title, "messages": rows])
        let file: JSON = ["format": "desket.chat", "version": 1, "characterId": owner, "sessions": sessions]
        let data = try JSONSerialization.data(withJSONObject: file)
        guard data.count <= Self.maxBytes else { throw failure }
        return data
    }

    func plainText() throws -> String {
        let store = TranscriptStore(file: file, owner: owner)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var chunks: [String] = []
        try store.export(session) { _, _, row in
            let time = date.string(from: Date(timeIntervalSince1970: row.number("time") / 1000))
            let speaker = row.string("role") == "user" ? user : name
            let body = row.string("text").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            chunks.append("[\(time)] \(speaker)\n\(body)")
        }
        guard !chunks.isEmpty else { throw failure }
        return chunks.joined(separator: "\n\n")
    }

    enum Format: String, Sendable { case txt, png, json, backup }
    func prepare(_ format: Format, sessionIDs: Set<String>? = nil) throws -> [URL] {
        let store = TranscriptStore(file: file, owner: owner)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            let url = root.appendingPathComponent("desket-chat." + format.rawValue)
            if format == .json {
                try archive(store, sessionIDs: sessionIDs).write(to: url)
                return [url]
            }
            let pages = format == .png ? ChatPages(root, name: name, avatar: avatar) : nil
            var output: FileHandle?
            if format == .txt {
                try Data().write(to: url)
                output = try FileHandle(forWritingTo: url)
            }
            defer { try? output?.close() }
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "yyyy-MM-dd HH:mm:ss"
            var found = false
            try store.export(session) { _, _, row in
                let time = date.string(from: Date(timeIntervalSince1970: row.number("time") / 1000))
                let speaker = row.string("role") == "user" ? user : name
                let label = "[\(time)] \(speaker)"
                let body = row.string("text").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                try output?.write(contentsOf: Data("\(label)\n\(body)\n\n".utf8))
                try pages?.append(speaker, time, body, mine: row.string("role") == "user")
                found = true
            }
            guard found else { throw failure }
            if let pages { return try pages.finish() }
            return [url]
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
}

// CTLine and the drawing context use the same metrics. Only the current strip is retained.
private nonisolated final class ChatPages {
    private let root: URL
    private let name: String
    private let avatar: CGImage?
    private var files: [URL] = []
    private let failure = PocketError("无法保存图片")
    private let maxHeight = 8192
    private var y = 136
    private struct Bubble {
        let top: Int
        let speaker: String
        let time: String
        let mine: Bool
        let lines: [CTLine]
    }
    private var bubbles: [Bubble] = []
    init(_ root: URL, name: String, avatar: URL?) {
        self.root = root
        self.name = name
        self.avatar = avatar.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 192] as CFDictionary)
        }
    }
    private func styled(_ text: String, _ size: CGFloat, _ color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    }
    private func rgb(_ n: Int) -> CGColor {
        CGColor(red: CGFloat(n >> 16) / 255, green: CGFloat((n >> 8) & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
    }
    private func flush() throws {
        guard !bubbles.isEmpty else { return }
        try Task.checkCancellation()
        let height = y + 16
        guard let canvas = CGContext(data: nil, width: 1080, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure }
        func label(_ value: String, at x: CGFloat, _ baseline: Int, size: CGFloat, tint: Int, align: CGFloat = 0, limit: CGFloat = 820) {
            let source = CTLineCreateWithAttributedString(styled(value, size, rgb(tint)))
            let token = CTLineCreateWithAttributedString(styled("…", size, rgb(tint)))
            let line = CTLineCreateTruncatedLine(source, limit, .end, token) ?? source
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            canvas.textPosition = CGPoint(x: x - align * width, y: CGFloat(height - baseline))
            CTLineDraw(line, canvas)
        }
        canvas.setFillColor(rgb(0xf1f4f7))
        canvas.fill(CGRect(x: 0, y: 0, width: 1080, height: height))
        label(name, at: 44, 78, size: 40, tint: 0x202a35)
        label("#\(files.count + 1)", at: 1036, 76, size: 28, tint: 0x697684, align: 1)
        canvas.setFillColor(rgb(0xdce3e9))
        canvas.fill(CGRect(x: 44, y: height - 114, width: 992, height: 2))
        for item in bubbles {
            let ax: CGFloat = item.mine ? 996 : 84
            let rect = CGRect(x: ax - 42, y: CGFloat(height - item.top - 84), width: 84, height: 84)
            canvas.saveGState()
            canvas.addEllipse(in: rect)
            canvas.clip()
            canvas.setFillColor(rgb(item.mine ? 0x286e67 : 0x586995))
            canvas.fill(rect)
            if !item.mine, let avatar {
                let scale = 84 / CGFloat(min(avatar.width, avatar.height))
                let w = scale * CGFloat(avatar.width), h = scale * CGFloat(avatar.height)
                canvas.draw(avatar, in: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
            } else { label(String(item.speaker.prefix(1)), at: ax, item.top + 55, size: 35, tint: 0xffffff, align: 0.5) }
            canvas.restoreGState()
            label(item.speaker + "   " + item.time, at: item.mine ? 930 : 150, item.top + 29, size: 26, tint: 0x657383, align: item.mine ? 1 : 0, limit: 780)
            let width = 56 + max(36, item.lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max() ?? 0)
            let x = item.mine ? 930 - width : 150
            let h = 36 + 52 * item.lines.count
            let box = CGRect(x: x, y: CGFloat(height - item.top - 48 - h), width: width, height: CGFloat(h))
            canvas.setFillColor(rgb(item.mine ? 0xc8efdf : 0xffffff))
            canvas.addPath(CGPath(roundedRect: box, cornerWidth: 30, cornerHeight: 30, transform: nil))
            canvas.fillPath()
            for (index, line) in item.lines.enumerated() {
                canvas.textPosition = CGPoint(x: x + 28, y: CGFloat(height - item.top - 105 - index * 52))
                CTLineDraw(line, canvas)
            }
        }
        let url = root.appendingPathComponent(String(format: "chat-%04d.png", files.count + 1))
        guard let image = canvas.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failure }
        files.append(url)
        bubbles.removeAll()
        y = 136
    }
    func append(_ speaker: String, _ time: String, _ text: String, mine: Bool) throws {
        let content = styled(text, 36, rgb(0x182832))
        let setter = CTTypesetterCreateWithAttributedString(content)
        var lines: [CTLine] = [], offset = 0
        while offset < content.length {
            let count = CTTypesetterSuggestLineBreak(setter, offset, 720)
            guard count > 0 else { throw failure }
            lines.append(CTTypesetterCreateLine(setter, CFRange(location: offset, length: count)))
            offset += count
        }
        var start = 0
        while start < lines.count {
            if y + 136 + 52 * (lines.count - start) > maxHeight { try flush() }
            let end = min(lines.count, start + (maxHeight - y - 136) / 52)
            bubbles.append(Bubble(top: y, speaker: speaker, time: time, mine: mine, lines: Array(lines[start..<end])))
            y += 120 + 52 * (end - start)
            start = end
        }
    }
    func finish() throws -> [URL] { try flush(); return files }
}
