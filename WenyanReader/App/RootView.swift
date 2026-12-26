import SwiftUI

struct RootView: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var player: SpeechPlayer
    @State private var tab = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $tab) {
                BookshelfView().tabItem { Label("书架", systemImage: "books.vertical") }.tag(0)
                SourcesView().tabItem { Label("书源", systemImage: "network") }.tag(1)
                SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag(2)
            }
            if player.isPlaying || !player.currentLabel.isEmpty { speechBar }
        }
        .onAppear { store.bootstrapSourcesIfNeeded() }
    }

    private var speechBar: some View {
        HStack(spacing: 12) {
            Image(systemName: player.isPlaying ? "waveform.circle.fill" : "pause.circle")
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentLabel.isEmpty ? "文言阅 · 朗读" : player.currentLabel)
                    .font(.subheadline).lineLimit(1)
                Text(player.status).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            Button(action: { player.isPlaying ? player.pause() : player.resume() }) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
            }
            Button(action: { player.stop() }) { Image(systemName: "stop.fill") }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 6).padding(.horizontal, 12).padding(.bottom, 58)
    }
}
