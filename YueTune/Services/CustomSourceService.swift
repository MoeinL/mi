import Foundation

/// Searches a user-supplied JSON music API endpoint.
///
/// The endpoint URL may contain a `{query}` placeholder; otherwise `term` and `limit`
/// query parameters are appended. Accepted JSON shapes:
/// - `{ "results": [ ... ] }` (also `data` or `tracks`)
/// - a top-level array of items
///
/// Item fields are matched loosely: `title`/`trackName`/`name`, `artist`/`artistName`,
/// `album`/`collectionName`, `artwork_url`/`artworkUrl`/`cover`/`image`,
/// `stream_url`/`streamUrl`/`url`/`preview_url`/`previewUrl`/`audio`, `duration`.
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
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let url = CustomSourceService.buildURL(apiURL: apiURL, term: trimmed, limit: limit) else {
            throw MusicSourceError.badURL
        }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MusicSourceError.server(http.statusCode)
        }
        let json = try JSONSerialization.jsonObject(with: data, options: [])
        let items = CustomSourceService.extractItems(from: json)
        return items.compactMap { CustomSourceService.track(from: $0) }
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

    static func extractItems(from json: Any) -> [[String: Any]] {
        if let array = json as? [[String: Any]] {
            return array
        }
        if let dict = json as? [String: Any] {
            for key in ["results", "data", "tracks", "songs", "items"] {
                if let array = dict[key] as? [[String: Any]] {
                    return array
                }
            }
        }
        return []
    }

    static func track(from item: [String: Any]) -> Track? {
        guard let title = firstString(item, keys: ["title", "trackName", "name", "song"]) else { return nil }
        guard let stream = firstString(item, keys: ["stream_url", "streamUrl", "url", "preview_url", "previewUrl", "audio", "audio_url", "src"]) else {
            return nil
        }
        let artist = firstString(item, keys: ["artist", "artistName", "singer", "author"]) ?? "未知歌手"
        let album = firstString(item, keys: ["album", "collectionName", "albumName"]) ?? ""
        let artwork = firstString(item, keys: ["artwork_url", "artworkUrl", "artwork", "cover", "image", "artworkUrl100", "pic", "cover_url"])
        var duration: Double?
        if let value = item["duration"] as? Double {
            duration = value
        } else if let value = item["duration"] as? Int {
            duration = Double(value)
        } else if let value = item["trackTimeMillis"] as? Int {
            duration = Double(value) / 1000.0
        } else if let value = item["duration"] as? String, let parsed = Double(value) {
            duration = parsed
        }
        let rawID = firstString(item, keys: ["id", "trackId"]) ?? "\(title)-\(artist)"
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
