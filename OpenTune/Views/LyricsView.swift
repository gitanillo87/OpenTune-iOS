import SwiftUI

/// Letras de la pista actual: primero YouTube Music, y si no hay, LRCLIB.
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
                        Text(message ?? "No hay letras disponibles para esta canción.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Letras")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Listo") { dismiss() }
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
            if let lyrics = try await InnerTube.shared.lyrics(videoId: song.id), !lyrics.isEmpty {
                text = lyrics
            } else if let fallback = try await InnerTube.shared.lyricsFromLRCLIB(
                title: song.title,
                artist: song.artistLine,
                duration: song.duration
            ), !fallback.isEmpty {
                text = fallback
            } else {
                message = "No hay letras disponibles para esta canción."
            }
        } catch {
            if Task.isCancelled { return }
            // Last chance: LRCLIB may still work even if YouTube lookup failed.
            if let fallback = try? await InnerTube.shared.lyricsFromLRCLIB(
                title: song.title,
                artist: song.artistLine,
                duration: song.duration
            ), !fallback.isEmpty {
                text = fallback
            } else {
                message = "No se pudieron cargar las letras."
            }
        }
        loading = false
    }
}
