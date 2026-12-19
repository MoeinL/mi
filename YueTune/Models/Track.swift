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

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        artworkURL: String? = nil,
        streamURL: String? = nil,
        duration: Double? = nil,
        isLocal: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.streamURL = streamURL
        self.duration = duration
        self.isLocal = isLocal
    }

    var durationText: String {
        guard let duration, duration > 0 else { return "--:--" }
        return TimeFormatter.string(from: duration)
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
