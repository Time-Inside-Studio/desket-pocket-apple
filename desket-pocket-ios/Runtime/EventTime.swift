import Foundation

/// Host dates encode a Gregorian wall time at UTC+8 regardless of device locale.
nonisolated enum EventTime {
    static let zone = TimeZone(secondsFromGMT: 8 * 3600)!
    private static let format: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return formatter
    }()
    static func read(_ text: String) -> Date? {
        guard let date = format.date(from: text), write(date) == text else { return nil }
        return date
    }
    static func write(_ date: Date) -> String { format.string(from: date) }
}
