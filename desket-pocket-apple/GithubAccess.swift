import Foundation

enum GithubAccessMode: String, CaseIterable {
    case auto
    case official
    case proxy
}

final class GithubAccess {
    static let shared = GithubAccess()
    private let defaults = ["https://ghproxy.net/", "https://gh-proxy.com/", "https://gh-proxy.org/", "https://ghfile.geekertao.top/"]
    private let store = UserDefaults.standard
    private let ttl: TimeInterval = 7 * 86_400
    var mode: GithubAccessMode { GithubAccessMode(rawValue: store.string(forKey: "github.access.mode") ?? "auto") ?? .auto }
    var proxies: [String] { store.stringArray(forKey: "github.access.proxies") ?? defaults }
    func configure(mode: GithubAccessMode, proxies: [String]) {
        let valid = proxies.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" }
            .filter { URL(string: $0)?.scheme == "https" && URL(string: $0)?.host != nil }
        store.set(mode.rawValue, forKey: "github.access.mode")
        store.set(valid.isEmpty ? defaults : Array(Set(valid)), forKey: "github.access.proxies")
    }
    func sources(for url: URL) -> [URL] {
        let direct = [url]
        let proxy = proxies.compactMap { URL(string: $0 + url.absoluteString) }
        let ordered = mode == .official ? direct : mode == .proxy ? proxy : direct + proxy
        let key = "github.route.\(url.absoluteString)"
        if let cached = store.string(forKey: key), let time = store.object(forKey: key + ".time") as? Date,
           Date().timeIntervalSince(time) < ttl, let cachedURL = URL(string: cached), ordered.contains(cachedURL) {
            return [cachedURL] + ordered.filter { $0 != cachedURL }
        }
        return ordered
    }
    func data(from url: URL) async throws -> Data {
        var last: Error?
        for source in sources(for: url) {
            do {
                var request = URLRequest(url: source)
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                store.set(source.absoluteString, forKey: "github.route.\(url.absoluteString)")
                store.set(Date(), forKey: "github.route.\(url.absoluteString).time")
                return data
            } catch { last = error }
        }
        throw last ?? URLError(.cannotLoadFromNetwork)
    }
}
