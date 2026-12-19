import Foundation

/// Local persistence for favorites, playlists, recents, imported audio and settings.
final class LibraryStore: ObservableObject {
    @Published var favorites: [Track] = [] { didSet { save() } }
    @Published var playlists: [Playlist] = [] { didSet { save() } }
    @Published var recents: [Track] = [] { didSet { save() } }
    @Published var localTracks: [Track] = [] { didSet { save() } }
    @Published var customSources: [CustomMusicSource] = [] {
        didSet {
            guard !isLoading else { return }
            persistCustomSources()
            save()
        }
    }
    @Published var activeCustomSourceID: UUID? {
        didSet {
            guard !isLoading else { return }
            persistCustomSources()
            save()
        }
    }
    @Published var jsSources: [JSSourceScript] = [] {
        didSet {
            guard !isLoading else { return }
            persistJSSources()
        }
    }
    @Published var activeJSSourceID: UUID? {
        didSet {
            guard !isLoading else { return }
            persistJSSourceSelection()
            syncActiveJSSourceToEngine()
        }
    }
    @Published var jsSourceStatuses: [UUID: JSSourceStatus] = [:]
    /// Selected search source mode. Defaults to `.plugin`; the optional Audius
    /// source is off unless the user explicitly enables `audiusEnabled`.
    @Published var sourceOption: MusicSourceOption = .plugin { didSet { save() } }
    /// Optional built-in Audius free source. OFF by default so the app stays a
    /// pure plugin shell until the user turns it on in Settings.
    @Published var audiusEnabled: Bool = false { didSet { save() } }
    /// Installed `.codaplugin` chosen as the search source (overrides `sourceOption`).
    @Published var activePluginID: String? {
        didSet {
            guard !isLoading else { return }
            persistActivePluginID()
        }
    }
    @Published var lyricsEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
            save()
        }
    }

    static let lyricsDefaultsKey = "yuetune.lyrics.enabled"
    static let customSourcesDefaultsKey = "yuetune.custom.sources"
    static let activeCustomSourceDefaultsKey = "yuetune.custom.activeSourceID"
    static let legacyCustomAPIURLDefaultsKey = "yuetune.custom.apiURL"
    static let jsSourcesDefaultsKey = "yuetune.js.sources"
    static let activeJSSourceDefaultsKey = "yuetune.js.activeSourceID"
    static let activePluginDefaultsKey = "yuetune.plugins.activeSourceID"
    static let jsSourcesFolderName = "js-sources"

    private var isLoading = false
    private let fileURL: URL
    private let audioDirectory: URL
    private let jsSourcesDirectory: URL
    private let maxRecents = 50

    private struct Snapshot: Codable {
        var favorites: [Track]
        var playlists: [Playlist]
        var recents: [Track]
        var localTracks: [Track]
        /// Legacy single custom API URL, kept only so older library.json files migrate.
        var customAPIURL: String? = nil
        var sourceOption: MusicSourceOption?
        var lyricsEnabled: Bool
        /// Optional built-in Audius toggle, absent in older library files.
        var audiusEnabled: Bool? = nil
    }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("YueTune", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("library.json")
        audioDirectory = folder.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        jsSourcesDirectory = documents.appendingPathComponent(LibraryStore.jsSourcesFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: jsSourcesDirectory, withIntermediateDirectories: true)
        load()
        syncActiveJSSourceToEngine()
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        loadCustomSources()
        loadJSSources()
        var legacySnapshotURL: String?
        if let data = try? Data(contentsOf: fileURL),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            favorites = snapshot.favorites
            playlists = snapshot.playlists
            recents = snapshot.recents.deduplicated()
            localTracks = snapshot.localTracks
            sourceOption = snapshot.sourceOption ?? .plugin
            lyricsEnabled = snapshot.lyricsEnabled
            audiusEnabled = snapshot.audiusEnabled ?? false
            UserDefaults.standard.set(snapshot.lyricsEnabled, forKey: LibraryStore.lyricsDefaultsKey)
            legacySnapshotURL = snapshot.customAPIURL
        }
        let legacyDefaultsURL = UserDefaults.standard.string(forKey: LibraryStore.legacyCustomAPIURLDefaultsKey)
        migrateLegacyCustomSourceIfNeeded(from: [legacySnapshotURL, legacyDefaultsURL])
        if let savedPluginID = UserDefaults.standard.string(forKey: LibraryStore.activePluginDefaultsKey), !savedPluginID.isEmpty {
            let installed = PluginService.shared.loadInstalledPlugins()
            if installed.contains(where: { $0.id == savedPluginID && $0.isEnabled }) {
                activePluginID = savedPluginID
            } else {
                UserDefaults.standard.removeObject(forKey: LibraryStore.activePluginDefaultsKey)
            }
        }
        // Never stay on a source that is no longer available.
        if sourceOption == .custom && activeCustomSource == nil {
            sourceOption = .plugin
        }
        if sourceOption == .audius && !audiusEnabled {
            sourceOption = .plugin
        }
    }

    private func persistActivePluginID() {
        if let id = activePluginID, !id.isEmpty {
            UserDefaults.standard.set(id, forKey: LibraryStore.activePluginDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: LibraryStore.activePluginDefaultsKey)
        }
    }

    func selectPluginSource(_ id: String) {
        activePluginID = id
        sourceOption = .plugin
    }

    func clearPluginSource() {
        activePluginID = nil
    }

    /// Selects the optional built-in Audius source (only when enabled).
    func selectAudiusSource() {
        guard audiusEnabled else { return }
        sourceOption = .audius
    }

    /// Explicitly toggles the optional built-in Audius source. Turning it off
    /// always returns search routing to `.plugin`.
    func setAudiusEnabled(_ enabled: Bool) {
        audiusEnabled = enabled
        if !enabled && sourceOption == .audius {
            sourceOption = .plugin
        }
    }

    private func loadCustomSources() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: LibraryStore.customSourcesDefaultsKey),
           let decoded = try? JSONDecoder().decode([CustomMusicSource].self, from: data) {
            customSources = decoded
        }
        if let rawID = defaults.string(forKey: LibraryStore.activeCustomSourceDefaultsKey),
           let id = UUID(uuidString: rawID),
           customSources.contains(where: { $0.id == id }) {
            activeCustomSourceID = id
        } else if activeCustomSourceID == nil {
            activeCustomSourceID = customSources.first?.id
        }
    }

    /// Moves a previously saved single custom API URL into the new source list.
    private func migrateLegacyCustomSourceIfNeeded(from legacyURLs: [String?]) {
        guard customSources.isEmpty else { return }
        let url = legacyURLs
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        guard let url else { return }
        let migrated = CustomMusicSource(
            name: CustomMusicSource.defaultName(for: url),
            urlTemplate: url
        )
        customSources = [migrated]
        activeCustomSourceID = migrated.id
        UserDefaults.standard.removeObject(forKey: LibraryStore.legacyCustomAPIURLDefaultsKey)
        persistCustomSources()
    }

    private func persistCustomSources() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(customSources) {
            defaults.set(data, forKey: LibraryStore.customSourcesDefaultsKey)
        }
        if let id = activeCustomSourceID {
            defaults.set(id.uuidString, forKey: LibraryStore.activeCustomSourceDefaultsKey)
        } else {
            defaults.removeObject(forKey: LibraryStore.activeCustomSourceDefaultsKey)
        }
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = Snapshot(
            favorites: favorites,
            playlists: playlists,
            recents: recents,
            localTracks: localTracks,
            sourceOption: sourceOption,
            lyricsEnabled: lyricsEnabled,
            audiusEnabled: audiusEnabled
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Currently active custom source (falls back to the first saved source).
    var activeCustomSource: CustomMusicSource? {
        if let id = activeCustomSourceID,
           let source = customSources.first(where: { $0.id == id }) {
            return source
        }
        return customSources.first
    }

    /// URL template of the active custom source; empty when none is configured.
    var activeCustomAPIURL: String {
        activeCustomSource?.trimmedURL ?? ""
    }

    var hasCustomSource: Bool {
        !activeCustomAPIURL.isEmpty
    }

    // MARK: - JS source scripts

    private func loadJSSources() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: LibraryStore.jsSourcesDefaultsKey),
           let decoded = try? JSONDecoder().decode([JSSourceScript].self, from: data) {
            jsSources = decoded.map { item in
                var copy = item
                let bodyURL = jsScriptFileURL(for: item.id)
                if let body = try? String(contentsOf: bodyURL, encoding: .utf8) {
                    copy.code = body
                }
                return copy
            }
        }
        if let rawID = defaults.string(forKey: LibraryStore.activeJSSourceDefaultsKey),
           let id = UUID(uuidString: rawID),
           jsSources.contains(where: { $0.id == id }) {
            activeJSSourceID = id
        } else if activeJSSourceID == nil {
            activeJSSourceID = jsSources.first(where: { $0.isEnabled })?.id ?? jsSources.first?.id
        }
    }

    private func jsScriptFileURL(for id: UUID) -> URL {
        jsSourcesDirectory.appendingPathComponent("\(id.uuidString).js")
    }

    private func writeJSScriptBody(_ script: JSSourceScript) {
        try? FileManager.default.createDirectory(at: jsSourcesDirectory, withIntermediateDirectories: true)
        try? script.code.write(to: jsScriptFileURL(for: script.id), atomically: true, encoding: .utf8)
    }

    private func removeJSScriptBody(for id: UUID) {
        try? FileManager.default.removeItem(at: jsScriptFileURL(for: id))
    }

    /// Saves script metadata in UserDefaults while the script body lives in
    /// `Documents/js-sources/{id}.js`, so large scripts never bloat UserDefaults.
    private func persistJSSources() {
        let metadataOnly = jsSources.map { script -> JSSourceScript in
            var copy = script
            copy.code = ""
            return copy
        }
        if let data = try? JSONEncoder().encode(metadataOnly) {
            UserDefaults.standard.set(data, forKey: LibraryStore.jsSourcesDefaultsKey)
        }
        persistJSSourceSelection()
    }

    private func persistJSSourceSelection() {
        let defaults = UserDefaults.standard
        if let id = activeJSSourceID {
            defaults.set(id.uuidString, forKey: LibraryStore.activeJSSourceDefaultsKey)
        } else {
            defaults.removeObject(forKey: LibraryStore.activeJSSourceDefaultsKey)
        }
    }

    /// Currently active JS source script (only when enabled).
    var activeJSSource: JSSourceScript? {
        guard let id = activeJSSourceID,
              let script = jsSources.first(where: { $0.id == id }),
              script.isEnabled else {
            return nil
        }
        return script
    }

    var hasActiveJSSource: Bool {
        activeJSSource != nil
    }

    func jsSourceStatus(for id: UUID) -> JSSourceStatus {
        jsSourceStatuses[id] ?? .notChecked
    }

    func jsSourceLogs(for id: UUID) -> [String] {
        JSSourceEngine.shared.logs(for: id)
    }

    /// Imports a `.js` script body from a file, URL download or pasted code.
    @discardableResult
    func importJSSource(code: String, sourceURL: String? = nil) -> JSSourceScript? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var script = JSSourceScript(sourceURL: sourceURL, code: trimmed, isEnabled: true)
        if let index = jsSources.firstIndex(where: {
            $0.name == script.name && $0.version == script.version &&
                $0.author == script.author && $0.sourceURL == script.sourceURL
        }) {
            let existing = jsSources[index]
            script.id = existing.id
            script.addedAt = existing.addedAt
            script.isEnabled = true
            jsSources[index] = script
        } else {
            jsSources.append(script)
        }
        writeJSScriptBody(script)
        persistJSSources()
        jsSourceStatuses[script.id] = .notChecked
        JSSourceEngine.shared.invalidate(scriptID: script.id)
        activeJSSourceID = script.id
        syncActiveJSSourceToEngine()
        let importedID = script.id
        Task { [weak self] in
            await self?.verifyJSSource(importedID)
        }
        return script
    }

    /// Re-runs a script in a fresh JavaScriptCore context and updates its status.
    func verifyJSSource(_ id: UUID) async {
        guard let script = jsSources.first(where: { $0.id == id }) else { return }
        await MainActor.run {
            self.jsSourceStatuses[id] = .initializing
        }
        let status = await JSSourceEngine.shared.verify(script)
        await MainActor.run {
            guard self.jsSources.contains(where: { $0.id == id }) else { return }
            self.jsSourceStatuses[id] = status
            if case .ready(let sources) = status, !sources.isEmpty,
               let index = self.jsSources.firstIndex(where: { $0.id == id }),
               self.jsSources[index].supportedSources != sources {
                self.jsSources[index].supportedSources = sources
            }
        }
    }

    func activateJSSource(_ script: JSSourceScript) {
        if let index = jsSources.firstIndex(where: { $0.id == script.id }) {
            jsSources[index].isEnabled = true
        }
        activeJSSourceID = script.id
        syncActiveJSSourceToEngine()
        if jsSourceStatus(for: script.id) == .notChecked {
            Task { [weak self] in
                await self?.verifyJSSource(script.id)
            }
        }
    }

    func deactivateJSSource() {
        activeJSSourceID = nil
        syncActiveJSSourceToEngine()
    }

    func toggleJSSourceActive(_ script: JSSourceScript) {
        if activeJSSourceID == script.id && script.isEnabled {
            deactivateJSSource()
        } else {
            activateJSSource(script)
        }
    }

    func setJSSourceEnabled(_ script: JSSourceScript, enabled: Bool) {
        guard let index = jsSources.firstIndex(where: { $0.id == script.id }) else { return }
        jsSources[index].isEnabled = enabled
        if !enabled, activeJSSourceID == script.id {
            activeJSSourceID = jsSources.first(where: { $0.isEnabled && $0.id != script.id })?.id
        } else if enabled, activeJSSourceID == nil {
            activeJSSourceID = script.id
        }
        syncActiveJSSourceToEngine()
    }

    func deleteJSSource(_ script: JSSourceScript) {
        jsSources.removeAll { $0.id == script.id }
        jsSourceStatuses.removeValue(forKey: script.id)
        removeJSScriptBody(for: script.id)
        JSSourceEngine.shared.invalidate(scriptID: script.id)
        if activeJSSourceID == script.id {
            activeJSSourceID = jsSources.first(where: { $0.isEnabled })?.id ?? jsSources.first?.id
        }
        syncActiveJSSourceToEngine()
    }

    func updateJSSource(_ script: JSSourceScript) {
        guard let index = jsSources.firstIndex(where: { $0.id == script.id }) else { return }
        jsSources[index] = script
        writeJSScriptBody(script)
        jsSourceStatuses[script.id] = .notChecked
        JSSourceEngine.shared.invalidate(scriptID: script.id)
        syncActiveJSSourceToEngine()
        let id = script.id
        Task { [weak self] in
            await self?.verifyJSSource(id)
        }
    }

    private func syncActiveJSSourceToEngine() {
        JSSourceEngine.shared.setActiveScript(activeJSSource)
    }

    // MARK: - Custom music sources

    @discardableResult
    func addCustomSource(name: String, urlTemplate: String) -> CustomMusicSource? {
        let url = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = CustomMusicSource(
            name: trimmedName.isEmpty ? CustomMusicSource.defaultName(for: url) : trimmedName,
            urlTemplate: url
        )
        customSources.append(source)
        activeCustomSourceID = source.id
        sourceOption = .custom
        return source
    }

    func updateCustomSource(_ source: CustomMusicSource) {
        guard let index = customSources.firstIndex(where: { $0.id == source.id }) else { return }
        var updated = source
        updated.urlTemplate = updated.urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.name = trimmedName.isEmpty ? CustomMusicSource.defaultName(for: updated.urlTemplate) : trimmedName
        guard !updated.urlTemplate.isEmpty else { return }
        customSources[index] = updated
    }

    func deleteCustomSource(_ source: CustomMusicSource) {
        customSources.removeAll { $0.id == source.id }
        if activeCustomSourceID == source.id {
            activeCustomSourceID = customSources.first?.id
        }
        if customSources.isEmpty && sourceOption == .custom {
            sourceOption = .plugin
        }
    }

    func selectCustomSource(_ source: CustomMusicSource) {
        activeCustomSourceID = source.id
        sourceOption = .custom
    }

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.id == track.id }
    }

    func toggleFavorite(_ track: Track) {
        if let index = favorites.firstIndex(where: { $0.id == track.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(track, at: 0)
        }
    }

    func addRecent(_ track: Track) {
        recordRecent(track)
    }

    /// Records a played song once: any earlier entry with the same normalized
    /// title + artist (even from another source id) is replaced, never duplicated.
    func recordRecent(_ track: Track) {
        recents.removeAll { $0.id == track.id || $0.dedupKey == track.dedupKey }
        recents.insert(track, at: 0)
        if recents.count > maxRecents {
            recents = Array(recents.prefix(maxRecents))
        }
    }

    @discardableResult
    func createPlaylist(name: String) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = Playlist(name: trimmed.isEmpty ? "新歌单" : trimmed)
        playlists.insert(playlist, at: 0)
        return playlist
    }

    func renamePlaylist(_ playlist: Playlist, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].name = trimmed
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
    }

    func add(_ track: Track, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[index].tracks.contains(where: { $0.id == track.id || $0.dedupKey == track.dedupKey }) {
            playlists[index].tracks.append(track)
        }
    }

    func remove(_ track: Track, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.removeAll { $0.id == track.id }
    }

    func importLocalFiles(_ urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
            let destination = audioDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                continue
            }
            let rawName = url.deletingPathExtension().lastPathComponent
            let parts = rawName.components(separatedBy: " - ")
            let artist: String
            let title: String
            if parts.count >= 2 {
                artist = parts[0].trimmingCharacters(in: .whitespaces)
                title = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces)
            } else {
                artist = "未知歌手"
                title = rawName
            }
            let track = Track(
                id: "local-" + UUID().uuidString,
                title: title.isEmpty ? rawName : title,
                artist: artist.isEmpty ? "未知歌手" : artist,
                album: "本地导入",
                artworkURL: nil,
                streamURL: destination.absoluteString,
                duration: nil,
                isLocal: true
            )
            localTracks.insert(track, at: 0)
        }
    }

    func deleteLocalTrack(_ track: Track) {
        if let urlString = track.streamURL, let url = URL(string: urlString), url.isFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        localTracks.removeAll { $0.id == track.id }
        favorites.removeAll { $0.id == track.id }
        recents.removeAll { $0.id == track.id }
        for index in playlists.indices {
            playlists[index].tracks.removeAll { $0.id == track.id }
        }
    }

    func clearRecentsAndCache() {
        recents = []
        URLCache.shared.removeAllCachedResponses()
        ArtworkLoader.shared.clearCache()
    }
}
