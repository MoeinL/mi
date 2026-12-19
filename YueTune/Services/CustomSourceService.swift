import Foundation

/// Errors surfaced by custom music source requests, including the real HTTP
/// status or JSON decode message shown by the Settings test button.
enum CustomSourceError: LocalizedError {
    case emptyURL
    case invalidURL
    case network(String)
    case httpStatus(Int)
    case invalidJSON(String)

    var errorDescription: String? {
        switch self {
        case .emptyURL:
            return "请先填写接口地址"
        case .invalidURL:
            return "接口地址无效"
        case .network(let detail):
            return "网络错误：\(detail)"
        case .httpStatus(let code):
            return "HTTP \(code) 错误"
        case .invalidJSON(let detail):
            return "JSON 解析失败：\(detail)"
        }
    }
}

/// Searches a user-supplied JSON music API endpoint.
///
/// The endpoint URL may contain a `{query}` placeholder; otherwise `term` and `limit`
/// query parameters are appended. Accepted JSON shapes:
/// - a top-level array of items
/// - `{ "results": [...] }` (also `data`, `songs`, `list`, `items`, `tracks`)
/// - nested `{ "data": { "songs": [...] } }`, `{ "data": { "list": [...] } }`,
///   `{ "result": { "songs": [...] } }`
///
/// Item fields are matched loosely: `title`/`name`/`songName` (also `trackName`/`song`),
/// `artist`/`singer`/`author`/`artists`, `album`/`albumName`,
/// `artwork_url`/`artworkUrl`/`cover`/`pic`/`picUrl`,
/// `stream_url`/`streamUrl`/`url`/`audio`/`playUrl`/`preview_url`,
/// `duration`/`dt`/`length`.
final class CustomSourceService {
    static let shared = CustomSourceService()

    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        session = URLSession(configuration: configuration)
    }

    func search(term: String, apiURL: String, limit: Int = 25) async throws -> [Track] {
        let items = try await fetchItems(term: term, apiURL: apiURL, limit: limit)
        // Collapse duplicate songs by normalized title + artist; duration is never
        // used for filtering, so long mixes stay searchable.
        return items.compactMap { CustomSourceService.track(from: $0) }.deduplicated()
    }

    /// Calls the endpoint with a test query (`hello`) and returns how many
    /// playable tracks the response contains. Throws the real HTTP/JSON error.
    func testConnection(apiURL: String, term: String = "hello") async throws -> Int {
        let items = try await fetchItems(term: term, apiURL: apiURL, limit: 5)
        return items.compactMap { CustomSourceService.track(from: $0) }.deduplicated().count
    }

    private func fetchItems(term: String, apiURL: String, limit: Int) async throws -> [[String: Any]] {
        let trimmedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawURL = apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawURL.isEmpty else { throw CustomSourceError.emptyURL }
        guard !trimmedTerm.isEmpty else { return [] }
        guard let url = CustomSourceService.buildURL(apiURL: rawURL, term: trimmedTerm, limit: limit) else {
            throw CustomSourceError.invalidURL
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw CustomSourceError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw CustomSourceError.httpStatus(http.statusCode)
        }

        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CustomSourceError.invalidJSON(error.localizedDescription)
        }

        guard CustomSourceService.isSupportedShape(json) else {
            throw CustomSourceError.invalidJSON("未找到 results / data / songs / list / items / tracks 歌曲数组")
        }
        return CustomSourceService.extractItems(from: json)
    }

    static func buildURL(apiURL: String, term: String, limit: Int) -> URL? {
        let raw = apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.contains("{query}") {
            let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? term
            return URL(string: raw.replacingOccurrences(of: "{query}", with: encoded))
        }
        guard var components = URLComponents(string: raw) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "term", value: term))
        items.append(URLQueryItem(name: "limit", value: String(limit)))
        components.queryItems = items
        return components.url
    }

    /// Array keys checked at the top level and inside a `data` / `result` container.
    private static let arrayKeys = ["results", "data", "songs", "list", "items", "tracks"]

    /// Returns whether the JSON contains a supported track-array shape.
    static func isSupportedShape(_ json: Any) -> Bool {
        if json is [[String: Any]] {
            return true
        }
        if let array = json as? [Any] {
            return array.allSatisfy { $0 is [String: Any] }
        }
        guard let dict = json as? [String: Any] else { return false }
        for key in arrayKeys {
            if let array = dict[key] as? [Any], array.allSatisfy({ $0 is [String: Any] }) {
                return true
            }
        }
        for containerKey in ["data", "result", "results"] {
            guard let nested = dict[containerKey] as? [String: Any] else { continue }
            for key in arrayKeys where key != "data" {
                if let array = nested[key] as? [Any], array.allSatisfy({ $0 is [String: Any] }) {
                    return true
                }
            }
        }
        return false
    }

    static func extractItems(from json: Any) -> [[String: Any]] {
        if let array = json as? [[String: Any]] {
            return array
        }
        if let array = json as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        guard let dict = json as? [String: Any] else { return [] }
        for key in arrayKeys {
            if let array = dict[key] as? [[String: Any]] {
                return array
            }
            if let array = dict[key] as? [Any] {
                let dicts = array.compactMap { $0 as? [String: Any] }
                if !dicts.isEmpty || array.isEmpty {
                    return dicts
                }
            }
        }
        // Nested shapes such as { "data": { "songs": [...] } } or { "result": { "songs": [...] } }.
        for containerKey in ["data", "result", "results"] {
            guard let nested = dict[containerKey] as? [String: Any] else { continue }
            for key in arrayKeys where key != "data" {
                if let array = nested[key] as? [[String: Any]] {
                    return array
                }
                if let array = nested[key] as? [Any] {
                    let dicts = array.compactMap { $0 as? [String: Any] }
                    if !dicts.isEmpty || array.isEmpty {
                        return dicts
                    }
                }
            }
        }
        return []
    }

    static func track(from item: [String: Any]) -> Track? {
        guard let title = firstString(item, keys: ["title", "name", "songName", "trackName", "song"]) else {
            return nil
        }
        guard let stream = firstString(item, keys: [
            "stream_url", "streamUrl", "url", "audio", "playUrl",
            "preview_url", "previewUrl", "audio_url", "src", "play_url"
        ]) else {
            return nil
        }
        let artist = artistString(item) ?? "未知歌手"
        let album = firstString(item, keys: ["album", "albumName", "collectionName"]) ?? ""
        let artwork = firstString(item, keys: [
            "artwork_url", "artworkUrl", "cover", "pic", "picUrl",
            "artwork", "image", "artworkUrl100", "cover_url", "coverUrl"
        ])
        let duration = durationValue(item)
        let rawID = firstString(item, keys: ["id", "trackId", "songId", "mid"]) ?? "\(title)-\(artist)"
        return Track(
            id: "custom-\(rawID)",
            title: title,
            artist: artist,
            album: album,
            artworkURL: artwork,
            streamURL: stream,
            duration: duration,
            isLocal: false
        )
    }

    /// Resolves the artist from string fields or `artists` arrays of strings/objects.
    private static func artistString(_ item: [String: Any]) -> String? {
        if let direct = firstString(item, keys: ["artist", "singer", "author", "artistName"]) {
            return direct
        }
        for key in ["artists", "artist", "singers"] {
            if let array = item[key] as? [Any] {
                let names: [String] = array.compactMap { element in
                    if let text = element as? String {
                        return text.nilIfBlank
                    }
                    if let dict = element as? [String: Any] {
                        return firstString(dict, keys: ["name", "artistName", "title"])
                    }
                    return nil
                }
                if !names.isEmpty {
                    return names.joined(separator: " / ")
                }
            }
            if let dict = item[key] as? [String: Any],
               let name = firstString(dict, keys: ["name", "artistName"]) {
                return name
            }
        }
        return nil
    }

    private static func durationValue(_ item: [String: Any]) -> Double? {
        if let value = numericValue(item["duration"]) {
            return value
        }
        if let value = numericValue(item["length"]) {
            return value
        }
        if let value = numericValue(item["trackTimeMillis"]) {
            return value / 1000.0
        }
        if let value = numericValue(item["dt"]) {
            // NetEase-style `dt` is milliseconds; small values are read as seconds.
            return value > 1000 ? value / 1000.0 : value
        }
        return nil
    }

    private static func numericValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double {
            return value
        }
        if let value = raw as? Int {
            return Double(value)
        }
        if let value = raw as? NSNumber {
            return value.doubleValue
        }
        if let value = raw as? String, let parsed = Double(value) {
            return parsed
        }
        return nil
    }

    private static func firstString(_ item: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = item[key] as? String, let trimmed = value.nilIfBlank {
                return trimmed
            }
            if let value = item[key] as? NSNumber {
                return value.stringValue
            }
        }
        return nil
    }
}
