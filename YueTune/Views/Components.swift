import SwiftUI

/// Section title used above shelves and lists.
struct SectionHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.semibold))
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 20)
    }
}

/// Simple centered placeholder for empty lists.
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// A compact "play all · count" bar above track lists.
struct PlayAllBar: View {
    let title: String
    let count: Int
    let action: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text("· \(count) 首")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: action) {
                Label("播放", systemImage: "play.fill")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 4)
    }
}

/// Album card used in horizontal shelves.
struct SongCard: View {
    @EnvironmentObject private var player: AudioPlayerService
    let track: Track
    let queue: [Track]
    var width: CGFloat = 142

    var body: some View {
        Button {
            player.play(track, in: queue.isEmpty ? [track] : queue)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkImage(urlString: track.artworkURL, size: width, cornerRadius: 14)
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.92))
                            .frame(width: 34, height: 34)
                        Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.black)
                            .offset(x: isCurrent && player.isPlaying ? 0 : 1)
                    }
                    .padding(8)
                }
                Text(track.title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
                Text(track.artist)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: width, alignment: .leading)
            }
            .frame(width: width, alignment: .leading)
            .clipped()
        }
        .buttonStyle(.plain)
    }

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }
}

/// Standard song row with artwork, title, duration, favorite and actions menu.
struct SongRow: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore
    let track: Track
    var queue: [Track] = []
    var showAlbum: Bool = false
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button {
                player.play(track, in: queue.isEmpty ? [track] : queue)
            } label: {
                HStack(spacing: 12) {
                    ArtworkImage(urlString: track.artworkURL, size: 52, cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                            .lineLimit(2)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isCurrent && player.isPlaying {
                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
            }

            Text(track.durationText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .font(.subheadline)
                    .foregroundStyle(library.isFavorite(track) ? Color.pink : Color.secondary)
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    library.toggleFavorite(track)
                } label: {
                    Label(library.isFavorite(track) ? "取消喜欢" : "喜欢", systemImage: library.isFavorite(track) ? "heart.slash" : "heart")
                }
                if !player.queue.isEmpty {
                    Button {
                        player.playNext(track)
                    } label: {
                        Label("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward")
                    }
                }
                if !library.playlists.isEmpty {
                    Menu {
                        ForEach(library.playlists) { playlist in
                            Button(playlist.name) {
                                library.add(track, to: playlist.id)
                            }
                        }
                    } label: {
                        Label("添加到歌单", systemImage: "text.badge.plus")
                    }
                }
                Button {
                    let playlist = library.createPlaylist(name: "新歌单")
                    library.add(track, to: playlist.id)
                } label: {
                    Label("新建歌单并添加", systemImage: "plus.circle")
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("删除", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 32)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var isCurrent: Bool {
        player.currentTrack?.id == track.id
    }

    private var subtitle: String {
        if showAlbum, !track.album.isEmpty {
            return "\(track.artist) · \(track.album)"
        }
        return track.artist
    }
}

/// A vertical list of song rows sharing one playback queue.
struct TrackListView: View {
    let tracks: [Track]
    var showAlbum: Bool = false
    var onDelete: ((Track) -> Void)? = nil

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(tracks) { track in
                SongRow(
                    track: track,
                    queue: tracks,
                    showAlbum: showAlbum,
                    onDelete: deleteAction(for: track)
                )
            }
        }
    }

    private func deleteAction(for track: Track) -> (() -> Void)? {
        guard let onDelete else { return nil }
        return { onDelete(track) }
    }
}
