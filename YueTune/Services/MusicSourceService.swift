import Foundation

/// User-selectable music source shown in Settings.
enum MusicSourceOption: String, Codable, CaseIterable, Identifiable {
    case automatic
    case itunes
    case custom

    /// Built-in sources listed above the custom music source manager.
    static let builtInOptions: [MusicSourceOption] = [.automatic, .itunes]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "默认完整曲源 · Audius"
        case .itunes: return "iTunes 试听"
        case .custom: return "自定义源"
        }
    }

    var subtitle: String {
        switch self {
        case .automatic: return "Audius 完整曲库，不可用时自动回退 iTunes 试听"
        case .itunes: return "30 秒试听片段，速度快、覆盖全"
        case .custom: return "使用已选中的自定义音乐源"
        }
    }

    var symbolName: String {
        switch self {
        case .automatic: return "waveform"
        case .itunes: return "music.note"
        case .custom: return "curlybraces"
        }
    }
}

/// Routes searches to the selected source while keeping the default full-length
/// source resilient: Audius first, falling back to iTunes previews when it fails or is empty.
enum MusicSourceService {
    static func search(
        term: String,
        limit: Int,
        option: MusicSourceOption,
        customSource: CustomMusicSource?,
        pluginID: String? = nil
    ) async throws -> [Track] {
        if let pluginID, !pluginID.isEmpty {
            return try await PluginService.shared.search(pluginID: pluginID, query: term, limit: limit).deduplicated()
        }
        let tracks: [Track]
        switch option {
        case .itunes:
            tracks = try await ITunesService.shared.search(term: term, limit: limit)
        case .custom:
            let url = customSource?.trimmedURL ?? ""
            if url.isEmpty {
                tracks = try await automaticSearch(term: term, limit: limit)
            } else {
                tracks = try await CustomSourceService.shared.search(term: term, apiURL: url, limit: limit)
            }
        case .automatic:
            tracks = try await automaticSearch(term: term, limit: limit)
        }
        return tracks.deduplicated()
    }

    /// Discover shelves always use the clean official iTunes catalog with deduplicated
    /// songs, so the home page never shows duplicate re-uploads or random user avatars.
    static func discover(term: String, limit: Int) async throws -> [Track] {
        let tracks = try await ITunesService.shared.search(term: term, limit: limit)
        return tracks.deduplicated()
    }

    /// Full-length Audius tracks first (all durations kept); falls back to iTunes
    /// previews on error or empty results. Duplicate songs are collapsed by title + artist.
    static func automaticSearch(term: String, limit: Int) async throws -> [Track] {
        do {
            let found = try await AudiusService.shared.search(term: term, limit: limit)
            let tracks = found.deduplicated()
            if !tracks.isEmpty {
                return tracks
            }
        } catch {
            // Audius unavailable for this query: fall through to iTunes previews.
        }
        let previews = try await ITunesService.shared.search(term: term, limit: limit)
        return previews.deduplicated()
    }
}
