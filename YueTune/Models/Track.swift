import Foundation

/// A single playable song. Works for online search results and locally imported files.
struct Track: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var artworkURL: String?
    var streamURL: String?
    var duration: Double?
    var isLocal: Bool
    /// Optional LX-style platform key (`wy` / `tx` / `kg` / `kw` / `mg`) when known.
    var sourcePlatform: String?
    /// Optional platform-specific track id (songmid / hash / id) when known.
    var sourceID: String?
    /// Id of the installed `.codaplugin` that provided this track.
    var sourcePluginID: String?
    /// Raw JSON of the plugin's own song object, used for playback/lyrics calls.
    var sourceItemJSON: String?

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        artworkURL: String? = nil,
        streamURL: String? = nil,
        duration: Double? = nil,
        isLocal: Bool = false,
        sourcePlatform: String? = nil,
        sourceID: String? = nil,
        sourcePluginID: String? = nil,
        sourceItemJSON: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.streamURL = streamURL
        self.duration = duration
        self.isLocal = isLocal
        self.sourcePlatform = sourcePlatform
        self.sourceID = sourceID
        self.sourcePluginID = sourcePluginID
        self.sourceItemJSON = sourceItemJSON
    }

    var durationText: String {
        guard let duration, duration > 0 else { return "--:--" }
        return TimeFormatter.string(from: duration)
    }
}

extension Track {
    /// Lowercased, whitespace-normalized identity used to collapse duplicate songs.
    var dedupKey: String {
        let normalizedTitle = Track.normalizedText(title)
        let normalizedArtist = Track.normalizedText(artist)
        return "\(normalizedTitle)|\(normalizedArtist)"
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}

extension Array where Element == Track {
    /// Removes duplicate songs (same normalized title + artist, or a repeated id),
    /// keeping the first entry. Duration is never considered, so long mixes stay intact.
    func deduplicated() -> [Track] {
        var seenKeys = Set<String>()
        var seenIDs = Set<String>()
        var result: [Track] = []
        result.reserveCapacity(count)
        for track in self {
            let key = track.dedupKey
            guard !seenKeys.contains(key), !seenIDs.contains(track.id) else { continue }
            seenKeys.insert(key)
            seenIDs.insert(track.id)
            result.append(track)
        }
        return result
    }
}

/// A user-created playlist that stores its tracks directly for simple local persistence.
struct Playlist: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var tracks: [Track]

    init(id: UUID = UUID(), name: String, tracks: [Track] = []) {
        self.id = id
        self.name = name
        self.tracks = tracks
    }
}

/// Playback repeat behaviour.
enum RepeatMode: String, Codable, CaseIterable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var symbolName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var isActive: Bool {
        self != .off
    }
}
