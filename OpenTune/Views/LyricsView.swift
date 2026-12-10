import SwiftUI

/// The lyrics YouTube Music shows for the current track, fetched when the
/// sheet opens so nothing is asked for until someone wants to read them.
struct LyricsView: View {
    let song: Song
    @Environment(\.dismiss) private var dismiss

    @State private var text: String?
    @State private var message: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(song.title)
                        .font(.headline)
                    Text(song.artistLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 6)

                    if loading {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                        .padding(.top, 30)
                    } else if let text {
                        Text(text)
                            .font(.body)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(message ?? "YouTube Music has no lyrics for this track.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: song.id) {
            await load()
        }
    }

    private func load() async {
        loading = true
        text = nil
        message = nil
        do {
            let lyrics = try await InnerTube.shared.lyrics(videoId: song.id)
            text = lyrics
            if lyrics == nil {
                message = "YouTube Music has no lyrics for this track."
            }
        } catch {
            message = error.localizedDescription
        }
        loading = false
    }
}
