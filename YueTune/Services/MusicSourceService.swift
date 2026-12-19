import Foundation

/// User-selectable music source shown in Settings.
enum MusicSourceOption: String, Codable, CaseIterable, Identifiable {
    case automatic
    case itunes
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "默认完整曲源"
        case .itunes: return "iTunes 试听"
        case .custom: return "自定义源"
        }
    }

    var subtitle: String {
        switch self {
        case .automatic: return "Audius 完整曲库，不可用时自动回退 iTunes 试听"
        case .itunes: return "30 秒试听片段，速度快、覆盖全"
        case .custom: return "使用自定义 JSON 接口"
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
        customAPIURL: String
    ) async throws -> [Track] {
        switch option {
        case .itunes:
            return try await ITunesService.shared.search(term: term, limit: limit)
        case .custom:
            let trimmed = customAPIURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return try await automaticSearch(term: term, limit: limit)
            }
            return try await CustomSourceService.shared.search(term: term, apiURL: trimmed, limit: limit)
        case .automatic:
            return try await automaticSearch(term: term, limit: limit)
        }
    }

    /// Full-length Audius tracks first; falls back to iTunes previews on error or empty results.
    static func automaticSearch(term: String, limit: Int) async throws -> [Track] {
        do {
            let tracks = try await AudiusService.shared.search(term: term, limit: limit)
            if !tracks.isEmpty {
                return tracks
            }
        } catch {
            // Audius unavailable for this query: fall through to iTunes previews.
        }
        return try await ITunesService.shared.search(term: term, limit: limit)
    }
}
