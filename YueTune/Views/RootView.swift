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

                if player.currentTrack != nil && !showNowPlaying {
                    MiniPlayerBar(onTap: { showNowPlaying = true })
                        .padding(.horizontal, 12)
                        .padding(.bottom, proxy.safeAreaInsets.bottom + 52)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.currentTrack?.id)
        }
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
}
