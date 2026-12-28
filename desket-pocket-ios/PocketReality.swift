import SwiftUI
#if os(iOS)
    import CoreLocation
    import EventKit
    import MapKit
#endif

private func realityLocalized(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

@MainActor final class PocketReality {
    enum Option: String, CaseIterable {
        case time
        #if os(iOS)
            case city, weather, calendar
        #endif
        case important, care
    }

    private(set) var revision = 0
    private let defaults = UserDefaults.standard
    #if os(iOS)
        private let location = CityLocation()
        private var cached: (role: String, date: Date, weather: Bool, data: JSON)?
        private let cacheSeconds: TimeInterval = 15 * 60
    #endif

    func options(_ role: String) -> Set<Option> {
        var selected = Set(Option.allCases.filter { defaults.bool(forKey: "reality.\(role).\($0.rawValue)") })
        #if os(iOS)
            if selected.contains(.city) && !location.allowed { selected.remove(.city) }
            if selected.contains(.calendar) && EKEventStore.authorizationStatus(for: .event) != .fullAccess {
                selected.remove(.calendar)
            }
        #endif
        return selected
    }

    func update(_ option: Option, role: String, enabled: Bool) async {
        var granted = enabled
        #if os(iOS)
            if enabled && option == .city { granted = await location.authorize() }
            if enabled && option == .calendar {
                granted = (try? await EKEventStore().requestFullAccessToEvents()) == true
            }
            if cached?.role == role { cached = nil }
        #endif
        revision += 1
        defaults.set(granted, forKey: "reality.\(role).\(option.rawValue)")
    }

    func snapshot(role: String, session: String, foreground: Bool, care: Bool) async -> JSON? {
        let flags = options(role)
        guard !session.isEmpty, flags.contains(.time), !care || flags.contains(.care) else { return nil }
        let version = revision
        let zone = TimeZone.current
        var data: JSON = ["characterId": role, "sessionId": session, "care": care,
                          "important": flags.contains(.important), "timezone": zone.identifier]
        #if os(iOS)
            if flags.contains(.city) {
                let weather = flags.contains(.weather)
                if let cached, cached.role == role, cached.weather == weather,
                   (0..<cacheSeconds).contains(Date().timeIntervalSince(cached.date)) {
                    data.merge(cached.data) { _, new in new }
                } else if foreground, let point = await location.current(), version == revision, location.allowed {
                    var local: JSON = [:]
                    let place: MKMapItem?
                    if let request = MKReverseGeocodingRequest(location: point) {
                        let deadline = Task {
                            try await Task.sleep(for: .seconds(2))
                            request.cancel()
                        }
                        place = try? await request.mapItems.first
                        deadline.cancel()
                    } else {
                        place = nil
                    }
                    local["city"] = place?.addressRepresentations?.cityName
                    if weather && version == revision && location.allowed {
                        local["weather"] = try? await forecast(point.coordinate)
                    }
                    guard version == revision, location.allowed else { return nil }
                    cached = (role, Date(), weather, local)
                    data.merge(local) { _, new in new }
                }
            }
            if flags.contains(.calendar), version == revision, EKEventStore.authorizationStatus(for: .event) == .fullAccess {
                if let event = await Task.detached(priority: .utility, operation: { Self.nextEvent() }).value {
                    data["calendar"] = ["title": event.title, "start": event.start, "allDay": event.allDay] as JSON
                }
            }
        #endif
        guard !Task.isCancelled, version == revision, flags == options(role), zone == .current else { return nil }
        let now = Date()
        data["generatedAt"] = Int(now.timeIntervalSince1970 * 1000)
        data["offsetMinutes"] = zone.secondsFromGMT(for: now) / 60
        return data
    }

    #if os(iOS)
        nonisolated private static func nextEvent() -> (title: String, start: Int, allDay: Bool)? {
            let store = EKEventStore()
            let now = Date()
            let end = now.addingTimeInterval(7 * 86400)
            let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
            let upcoming = store.events(matching: predicate).filter {
                $0.status != .canceled && $0.startDate >= now && $0.startDate <= end &&
                    !($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard let event = upcoming.min(by: { $0.startDate < $1.startDate }) else { return nil }
            return (String(event.title.prefix(100)), Int(event.startDate.timeIntervalSince1970 * 1000), event.isAllDay)
        }

        private func forecast(_ point: CLLocationCoordinate2D) async throws -> JSON? {
            var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
            url?.queryItems = [
                URLQueryItem(name: "latitude", value: String((point.latitude * 10).rounded() / 10)),
                URLQueryItem(name: "longitude", value: String((point.longitude * 10).rounded() / 10)),
                URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
                URLQueryItem(name: "timeformat", value: "unixtime"),
            ]
            guard let endpoint = url?.url else { return nil }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForResource = 3
            let client = URLSession(configuration: configuration)
            defer { client.invalidateAndCancel() }
            let (bytes, response) = try await client.data(from: endpoint)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let result = try JSONSerialization.jsonObject(with: bytes) as? JSON,
                  let current = result["current"] as? JSON, let seconds = current["time"] as? Int,
                  let code = current["weather_code"] as? Int, let temp = current["temperature_2m"] as? Double,
                  (0...Int.max / 1000).contains(seconds) else { return nil }
            return ["observedAt": seconds * 1000, "temperatureC": temp, "code": code]
        }
    #endif
}

#if os(iOS)
    @MainActor private final class CityLocation: NSObject, @preconcurrency CLLocationManagerDelegate {
        private lazy var manager: CLLocationManager = {
            let manager = CLLocationManager()
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyReduced
            return manager
        }()
        private var authorization: CheckedContinuation<Bool, Never>?
        private var pending: CheckedContinuation<CLLocation?, Never>?
        private var timeout: Task<Void, Never>?

        var allowed: Bool {
            manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        }

        func authorize() async -> Bool {
            guard manager.authorizationStatus == .notDetermined, authorization == nil else { return allowed }
            return await withCheckedContinuation { continuation in
                authorization = continuation
                manager.requestWhenInUseAuthorization()
            }
        }

        func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
            guard manager.authorizationStatus != .notDetermined else { return }
            authorization?.resume(returning: allowed)
            authorization = nil
            if !allowed { finish(nil) }
        }

        func current() async -> CLLocation? {
            guard allowed, pending == nil else { return nil }
            return await withCheckedContinuation { continuation in
                pending = continuation
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { self?.finish(nil) }
                }
                manager.requestLocation()
            }
        }

        private func finish(_ point: CLLocation?) {
            timeout?.cancel()
            manager.stopUpdatingLocation()
            pending?.resume(returning: point)
            pending = nil
        }

        func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
            finish(locations.last { $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) < 900 })
        }

        func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish(nil) }
    }
#endif

struct RealitySettings: View {
    @Environment(Pocket.self) private var app
    @Environment(\.scenePhase) private var phase
    let role: String
    @State private var selected: Set<PocketReality.Option> = []
    @State private var requesting = false
    @State private var denied = false

    private func available(_ option: PocketReality.Option) -> Bool {
        #if os(iOS)
            if option == .weather && !selected.contains(.city) { return false }
        #endif
        return option == .time || selected.contains(.time)
    }

    var body: some View {
        Section {
            Text(realityLocalized("reality_intro"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(PocketReality.Option.allCases, id: \.self) { option in
                Toggle(realityLocalized("reality_\(option.rawValue)"), isOn: Binding(
                    get: { selected.contains(option) },
                    set: { enabled in
                        requesting = true
                        Task {
                            await app.reality.update(option, role: role, enabled: enabled)
                            selected = app.reality.options(role)
                            denied = enabled && !selected.contains(option)
                            requesting = false
                        }
                    }
                ))
                .disabled(requesting || app.busy || !available(option))
            }
            if denied { Text(realityLocalized("reality_denied")).foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text(realityLocalized("reality_heading"))
                InfoTip(title: realityLocalized("reality_heading"), detail: realityLocalized("reality_tip"))
            }
        } footer: {
            Text(realityLocalized("reality_summary"))
        }
        .task(id: role) { selected = app.reality.options(role) }
        .onChange(of: phase) { _, value in
            if value == .active { selected = app.reality.options(role) }
        }
    }
}
