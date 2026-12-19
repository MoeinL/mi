import SwiftUI

@main
struct YueTuneApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = AudioPlayerService()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
        }
    }
}
