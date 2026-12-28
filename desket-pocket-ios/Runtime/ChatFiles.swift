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

    // desket.chat v1 limits, kept in sync with dev-specs/dialogue-context.md.
    private static let maxBytes = 8 * 1024 * 1024
    private static let maxMessages = 50_000
    private static let maxTextUnits = 65_536
    private let failure = PocketError("无法处理聊天记录")

    func preview(_ url: URL) throws -> (String, Int) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let data = try input.read(upToCount: Self.maxBytes + 1), data.count <= Self.maxBytes,
              let text = String(data: data, encoding: .utf8) else { throw failure }
        let value = try data.object()
        guard value.string("format") == "desket.chat", value.number("version") == 1, value.string("characterId") == owner,
              let sessions = value["sessions"] as? [JSON], !sessions.isEmpty else { throw failure }
        return (text, sessions.count)
    }

    private func archive(_ store: TranscriptStore) throws -> Data {
        var sessions: [JSON] = [], rows: [JSON] = []
        var last = "", title = "", size = 0, count = 0
        try store.export(nil) { id, label, row in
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

    enum Format: String, Sendable { case txt, png, json }
    func prepare(_ format: Format) throws -> [URL] {
        let store = TranscriptStore(file: file, owner: owner)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            let url = root.appendingPathComponent("desket-chat." + format.rawValue)
            if format == .json {
                try archive(store).write(to: url)
                return [url]
            }
            let pages = format == .png ? try ChatPages(root) : nil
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
                try pages?.append(label, body)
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

// Core Text returns the exact UTF-16 range laid out on each page, including composed characters.
private nonisolated final class ChatPages {
    private let root: URL
    private var files: [URL] = []
    private let canvas: CGContext
    private var top: CGFloat = 1856
    private let failure = PocketError("无法保存图片")
    init(_ root: URL) throws {
        self.root = root
        guard let context = CGContext(data: nil, width: 1080, height: 1920, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw failure }
        canvas = context
        clear()
    }
    private func clear() {
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: 1080, height: 1920))
        top = 1856
    }
    private func flush() throws {
        try Task.checkCancellation()
        let url = root.appendingPathComponent(String(format: "chat-%04d.png", files.count + 1))
        guard let image = canvas.makeImage(), let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw failure }
        files.append(url)
        clear()
    }
    func append(_ label: String, _ text: String) throws {
        if top < 200 { try flush() }
        func styled(_ value: String, _ size: CGFloat, _ color: CGColor) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
        }
        let content = NSMutableAttributedString(attributedString: styled(label + "\n", 28, CGColor(red: 0.14, green: 0.4, blue: 0.38, alpha: 1)))
        content.append(styled(text, 36, CGColor(gray: 0.14, alpha: 1)))
        let setter = CTFramesetterCreateWithAttributedString(content)
        var offset = 0
        while offset < content.length {
            let path = CGPath(rect: CGRect(x: 64, y: 64, width: 952, height: top - 64), transform: nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { throw failure }
            CTFrameDraw(frame, canvas)
            offset += visible.length
            if offset < content.length { try flush() }
            else {
                var origin = CGPoint.zero
                CTFrameGetLineOrigins(frame, CFRange(location: CFArrayGetCount(CTFrameGetLines(frame)) - 1, length: 1), &origin)
                top = 64 + origin.y - 46
            }
        }
    }
    func finish() throws -> [URL] { try flush(); return files }
}
