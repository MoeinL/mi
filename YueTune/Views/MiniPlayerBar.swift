import SwiftUI

/// Shared layout metrics for screens that scroll underneath the mini player.
enum MiniPlayerLayout {
    /// Bottom content padding for scroll views that reach the screen's bottom edge.
    static let listBottomPadding: CGFloat = 176
    /// Extra bottom inset for lists that already respect the tab bar safe area.
    static let listBottomInset: CGFloat = 76
}

/// Floating mini player docked just above the tab bar.
struct MiniPlayerBar: View {
    @EnvironmentObject private var player: AudioPlayerService
    @Environment(\.colorScheme) private var colorScheme
    let onTap: () -> Void

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
    }

    private var backingColor: Color {
        Color(uiColor: .systemBackground).opacity(colorScheme == .dark ? 0.35 : 0.65)
    }

    var body: some View {
        if let track = player.currentTrack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button(action: onTap) {
                        HStack(spacing: 10) {
                            ArtworkImage(urlString: track.artworkURL, size: 42, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(subtitle(for: track))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        player.togglePlayPause()
                    } label: {
                        ZStack {
                            if player.isBuffering {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.primary)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 32, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 2)
                .clipShape(Capsule())
            }
            .frame(maxWidth: .infinity)
            .contentShape(cardShape)
            .clipShape(cardShape)
            .background {
                ZStack {
                    cardShape.fill(backingColor)
                    cardShape.fill(.regularMaterial)
                }
            }
            .overlay(
                cardShape
                    .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12),
                radius: 16,
                x: 0,
                y: 6
            )
        }
    }

    private func subtitle(for track: Track) -> String {
        if player.playbackError != nil { return "播放失败" }
        if player.isSlowBuffering { return "网络较慢，正在缓冲…" }
        return track.artist
    }

    private var progress: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(max(player.currentTime / player.duration, 0), 1))
    }
}
