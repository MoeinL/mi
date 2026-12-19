import SwiftUI

/// Synced LRC lyrics view: auto-scrolls with playback, highlights the active line
/// and seeks when a line is tapped.
struct LyricsView: View {
    let lines: [LyricLine]
    let isLoading: Bool
    let currentTime: TimeInterval
    let onSeek: (TimeInterval) -> Void

    private var activeIndex: Int? {
        LRCParser.activeIndex(in: lines, at: currentTime)
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在加载歌词…")
                        .font(.footnote)
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Text("暂无同步歌词")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.8))
                    Text("轻点右上角「封面」返回")
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.5))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 18) {
                            ForEach(lines.indices, id: \.self) { index in
                                let line = lines[index]
                                Button {
                                    onSeek(line.time)
                                } label: {
                                    Text(line.text)
                                        .font(.system(size: index == activeIndex ? 21 : 17, weight: index == activeIndex ? .bold : .medium))
                                        .foregroundStyle(index == activeIndex ? Color.white : Color.white.opacity(0.55))
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(line.id)
                            }
                        }
                        .padding(.vertical, 150)
                    }
                    .onChange(of: activeIndex) { newValue in
                        guard let newValue, lines.indices.contains(newValue) else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            proxy.scrollTo(lines[newValue].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }
}
