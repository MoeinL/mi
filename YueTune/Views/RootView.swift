import SwiftUI

struct RootView: View {
    @EnvironmentObject private var player: AudioPlayerService
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedTab = 0
    @State private var showNowPlaying = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                TabView(selection: $selectedTab) {
                    DiscoverView()
                        .tabItem { Label("发现", systemImage: "sparkles") }
                        .tag(0)
                    SearchView()
                        .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                        .tag(1)
                    LibraryView()
                        .tabItem { Label("音乐库", systemImage: "music.note.list") }
                        .tag(2)
                }
                .tint(Color.accentColor)

                miniPlayerOverlay(bottomInset: proxy.safeAreaInsets.bottom)
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.currentTrack?.id)
        }
        // Keep the floating mini player docked to the bottom edge (behind the keyboard):
        // without this, the keyboard safe area shrinks the GeometryReader and pushes the
        // mini player up over the 搜索 title and search field while typing.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .fullScreenCover(isPresented: $showNowPlaying) {
            NowPlayingView()
                .environmentObject(player)
                .environmentObject(library)
        }
        .onChange(of: player.currentTrack?.id) { _ in
            if let track = player.currentTrack {
                library.recordRecent(track)
            }
        }
    }

    /// Floating mini player pinned to the screen bottom, ignoring the keyboard safe area.
    @ViewBuilder
    private func miniPlayerOverlay(bottomInset: CGFloat) -> some View {
        if player.currentTrack != nil && !showNowPlaying {
            MiniPlayerBar(onTap: { showNowPlaying = true })
                .padding(.horizontal, 12)
                .padding(.bottom, bottomInset + 52)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
