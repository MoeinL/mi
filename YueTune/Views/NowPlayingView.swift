import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var palette: Palette = .fallback
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showAddToPlaylist = false
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        ZStack {
            background
            if let track = player.currentTrack {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 8)
                    if showLyrics {
                        LyricsView(
                            lines: player.lyrics,
                            isLoading: player.lyricsLoading,
                            currentTime: effectiveTime,
                            onSeek: { time in
                                player.seek(to: time)
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: 340)
                        .padding(.horizontal, 28)
                        .transition(.opacity)
                    } else {
                        artworkSection(track)
                    }
                    Spacer(minLength: 8)
                    titleSection(track)
                    statusBanner
                    progressSection
                    controlsSection
                    secondaryControls(track)
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 12)
            } else {
                VStack(spacing: 16) {
                    Text("暂无播放中的歌曲")
                        .font(.headline)
                        .foregroundStyle(Color.white)
                    Button("返回") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: player.currentTrack?.artworkURL) {
            if let artwork = player.currentTrack?.artworkURL, let loaded = await ArtworkLoader.shared.palette(for: artwork) {
                withAnimation(.easeInOut(duration: 0.6)) {
                    palette = loaded
                }
            } else {
                palette = .fallback
            }
        }
        .onAppear {
            player.refreshLyricsIfNeeded()
        }
        .sheet(isPresented: $showQueue) {
            QueueSheet()
                .environmentObject(player)
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
                    .environmentObject(library)
            }
        }
    }

    private var effectiveTime: TimeInterval {
        isScrubbing ? scrubValue : player.currentTime
    }

    private var background: some View {
        ZStack {
            LinearGradient(colors: [palette.top, palette.bottom], startPoint: .top, endPoint: .bottom)
            RadialGradient(
                colors: [palette.accent.opacity(0.35), Color.clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 420
            )
            LinearGradient(
                colors: [Color.black.opacity(0.05), Color.black.opacity(0.35)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: palette)
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            VStack(spacing: 2) {
                Text("正在播放")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.65))
                if let album = player.currentTrack?.album, !album.isEmpty {
                    Text(album)
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.45))
                        .lineLimit(1)
                }
            }

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showLyrics.toggle()
                }
            } label: {
                Text(showLyrics ? "封面" : "歌词")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func artworkSection(_ track: Track) -> some View {
        GeometryReader { geo in
            let side = max(120, min(geo.size.width, geo.size.height))
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: side, height: side)
                ArtworkImage(urlString: track.artworkURL, size: side, cornerRadius: 22)
                    .scaleEffect(player.isPlaying ? 1.0 : 0.93)
                    .shadow(color: Color.black.opacity(0.35), radius: 24, x: 0, y: 16)
                    .animation(.spring(response: 0.5, dampingFraction: 0.75), value: player.isPlaying)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            showLyrics = true
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxHeight: 360)
        .padding(.vertical, 4)
    }

    private func titleSection(_ track: Track) -> some View {
        VStack(spacing: 4) {
            Text(track.title)
                .font(.title3.bold())
                .foregroundStyle(Color.white)
                .lineLimit(1)
                .multilineTextAlignment(.center)
            Text(track.artist)
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.7))
                .lineLimit(1)
        }
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let error = player.playbackError {
            HStack(spacing: 10) {
                Text(error)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.white)
                Button("重试") {
                    player.retry()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.18), in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.red.opacity(0.35), in: Capsule())
            .padding(.bottom, 10)
        } else if player.isSlowBuffering {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
                Text("网络较慢，正在缓冲…")
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.12), in: Capsule())
            .padding(.bottom, 10)
        }
    }

    private var progressSection: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubValue : min(player.currentTime, max(player.duration, 0.01)) },
                    set: { newValue in scrubValue = newValue }
                ),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = player.currentTime
                        isScrubbing = true
                    } else {
                        isScrubbing = false
                        player.seek(to: scrubValue)
                    }
                }
            )
            .tint(.white)

            HStack {
                Text(TimeFormatter.string(from: effectiveTime))
                Spacer()
                Text("-" + TimeFormatter.string(from: max(0, player.duration - effectiveTime)))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.65))
        }
        .padding(.bottom, 8)
    }

    private var controlsSection: some View {
        HStack(spacing: 0) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.shuffleEnabled ? Color.white : Color.white.opacity(0.5))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.white)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isBuffering {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(Color(red: 0.08, green: 0.08, blue: 0.12))
                            .scaleEffect(1.15)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(Color(red: 0.08, green: 0.08, blue: 0.12))
                    }
                }
                .frame(width: 68, height: 68)
                .background(Color.white, in: Circle())
                .shadow(color: Color.black.opacity(0.25), radius: 12, x: 0, y: 6)
            }
            .buttonStyle(.plain)
            .scaleEffect(player.isPlaying ? 1.0 : 1.04)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: player.isPlaying)

            Spacer()

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.white)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode.symbolName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.repeatMode.isActive ? Color.white : Color.white.opacity(0.5))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 6)
    }

    private func secondaryControls(_ track: Track) -> some View {
        HStack {
            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .font(.system(size: 19))
                    .foregroundStyle(library.isFavorite(track) ? Color.pink : Color.white.opacity(0.8))
                    .frame(width: 44, height: 40)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showAddToPlaylist = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 44, height: 40)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .frame(width: 44, height: 40)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
    }
}

struct QueueSheet: View {
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(player.queue.indices, id: \.self) { index in
                    let track = player.queue[index]
                    Button {
                        player.playTrack(at: index)
                    } label: {
                        HStack(spacing: 12) {
                            if index == player.currentIndex {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 14)
                            }
                            ArtworkImage(urlString: track.artworkURL, size: 44, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(index == player.currentIndex ? .semibold : .regular))
                                    .foregroundStyle(index == player.currentIndex ? Color.accentColor : Color.primary)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(track.durationText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct AddToPlaylistSheet: View {
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    let track: Track
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("新建播放列表") {
                    HStack {
                        TextField("歌单名称", text: $newName)
                        Button("创建并添加") {
                            let playlist = library.createPlaylist(name: newName)
                            library.add(track, to: playlist.id)
                            newName = ""
                            dismiss()
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("添加到已有歌单") {
                    if library.playlists.isEmpty {
                        Text("还没有播放列表")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.playlists) { playlist in
                            Button {
                                if contains(playlist) {
                                    library.remove(track, from: playlist.id)
                                } else {
                                    library.add(track, to: playlist.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImage(urlString: playlist.tracks.first?.artworkURL, size: 40, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(playlist.name)
                                            .foregroundStyle(Color.primary)
                                        Text("\(playlist.tracks.count) 首")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if contains(playlist) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("添加到歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func contains(_ playlist: Playlist) -> Bool {
        playlist.tracks.contains { $0.id == track.id }
    }
}
