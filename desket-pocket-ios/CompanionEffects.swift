import AVFAudio
import Foundation
import UserNotifications

final class CompanionEffects {
    private var audio: AVAudioPlayer?
    private var playback: Task<Void, Never>?
    private var scheduling: Task<Void, Never>?
    private var lastReminders: Data?
    private let notificationPrefix = "desket.event."

    func prepare(_ pack: ResourcePack?) {
        stopVoice()
        audio = nil
        if let pack, let file = try? pack.resource(pack.manifest.object("presentation").string("voice")) {
            audio = try? AVAudioPlayer(contentsOf: file)
            audio?.enableRate = true
            audio?.prepareToPlay()
        }
    }

    func stopVoice() {
        playback?.cancel()
        audio?.stop()
    }

    func speak(_ text: String, expression: JSON) {
        stopVoice()
        guard let audio, !expression.flag("silent"), !text.isEmpty else { return }
        let duration = min(5000, max(650, text.utf16.count * 105))
        let segments = expression.rows("segments")
        playback = Task {
            var offset = 0
            var next = 0
            var previous = 0
            for character in text {
                defer { offset += character.utf16.count }
                let at = offset * duration / text.utf16.count
                guard at >= next, character.isLetter || character.isNumber else { continue }
                do { try await Task.sleep(for: .milliseconds(at - previous)) } catch { return }
                guard !Task.isCancelled, !UserDefaults.standard.bool(forKey: "muteVoice") else { return }
                let emotion =
                    segments.first { $0.number("end") > Double(offset) }?.string("emotion")
                    ?? expression.string("enter")
                let (rate, gain): (Float, Float) =
                    switch emotion {
                    case "amused": (1.07, 1)
                    case "comic": (1.1, 0.9)
                    case "surprised": (1.13, 1)
                    case "puzzled": (1.02, 0.9)
                    case "shy", "flushed": (0.96, 0.8)
                    case "concern": (0.96, 0.85)
                    case "tired": (0.92, 0.75)
                    case "displeased": (0.94, 0.9)
                    case "angry": (0.96, 1)
                    case "crying": (0.94, 0.75)
                    case "comicCry": (1.03, 0.8)
                    default: (1, 1)
                    }
                audio.currentTime = 0
                audio.volume = (UserDefaults.standard.object(forKey: "voiceVolume") as? NSNumber)?.floatValue ?? 0.45
                audio.volume *= gain
                audio.rate = rate
                audio.play()
                next = at + max(370, Int(332 / rate) + 35)
                previous = at
            }
        }
    }

    // Keep only the current character's next occurrences. Core already applied
    // the event's time zone, annual recurrence, and lead time.
    func schedule(_ view: JSON, force: Bool = false, report: @escaping (String) -> Void) {
        let enabled = UserDefaults.standard.bool(forKey: "eventReminders")
        let rows = enabled ? view.rows("reminders") : []
        let state = try? JSONSerialization.data(withJSONObject: [view.string("name"), rows], options: .sortedKeys)
        guard force || lastReminders != state else { return }
        lastReminders = state
        scheduling?.cancel()
        scheduling = Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let prefix = notificationPrefix
            let ids = pending.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: ids)
            let upcoming = rows.filter { $0.number("time") > Date().timeIntervalSince1970 * 1000 }
                .sorted { $0.number("time") < $1.number("time") }
            for entry in upcoming.prefix(60) {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = view.string("name") + " · 重要事件"
                content.body = entry.string("title")
                content.sound = .default
                let date = Date(timeIntervalSince1970: entry.number("time") / 1000)
                let components = Calendar(identifier: .gregorian).dateComponents(
                    in: TimeZone(secondsFromGMT: 0)!, from: date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let request = UNNotificationRequest(
                    identifier: prefix + entry.string("id"), content: content, trigger: trigger)
                do { try await center.add(request) } catch {
                    if !Task.isCancelled {
                        lastReminders = nil
                        report(error.localizedDescription)
                    }
                    return
                }
            }
        }
    }
}
