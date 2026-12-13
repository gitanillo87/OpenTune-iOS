import SwiftUI
import UIKit

// MARK: - Artwork

private enum ImageStore {
    static let cache = NSCache<NSString, UIImage>()

    static func image(for urlString: String) async -> UIImage? {
        let key = urlString as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

struct ArtworkView: View {
    let url: String?
    var cornerRadius: CGFloat = 10
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.04)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                )

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = await ImageStore.image(for: url)
        }
    }
}

// MARK: - Small pieces

struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.white.opacity(0.85))
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title3.weight(.bold))
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let action {
                Button("Ver todo", action: action)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, 16)
    }
}

struct ErrorBanner: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
                if let retry {
                    Button("Reintentar", action: retry)
                        .font(.footnote.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    var message: String?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 24)
    }
}

// MARK: - Rows

struct SongRow: View {
    let song: Song
    var context: [Song] = []
    var showsArtwork = true

    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        HStack(spacing: 12) {
            if showsArtwork {
                ArtworkView(url: song.artwork, cornerRadius: 8)
                    .frame(width: 52, height: 52)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if song.isExplicit { ExplicitBadge() }
                    Text(song.artistLine)
                        .lineLimit(1)
                    Text("•")
                    Text(song.durationText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Menu {
                SongActions(song: song)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { play() }
    }

    private func play() {
        let queue = context.isEmpty ? [song] : context
        player.playSong(song, context: queue)
        app.isPlayerPresented = true
    }
}

struct MediaRow: View {
    let ref: MediaRef

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: ref.artwork, cornerRadius: ref.kind == .artist ? 26 : 8)
                .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 3) {
                Text(ref.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = ref.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

struct MediaCard: View {
    let ref: MediaRef
    var width: CGFloat = 148

    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        Group {
            if ref.kind == .song, let song = ref.song {
                Button {
                    player.playSong(song)
                    app.isPlayerPresented = true
                } label: { card }
                .buttonStyle(.plain)
            } else {
                NavigationLink(value: ref) { card }
                    .buttonStyle(.plain)
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: ref.artwork, cornerRadius: ref.kind == .artist ? 74 : 10)
                .frame(width: width, height: width)
            Text(ref.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let subtitle = ref.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

// MARK: - Shelves

struct ShelfView: View {
    let shelf: Shelf
    var songContext: [Song] = []
    var tapSongPlays: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(shelf.title)
                .font(.title3.weight(.bold))
                .padding(.horizontal, shelf.style == .carousel ? 16 : 0)

            switch shelf.style {
            case .carousel:
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(shelf.items, id: \.identity) { ref in
                            MediaCard(ref: ref)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            case .list:
                LazyVStack(spacing: 0) {
                    ForEach(shelf.items, id: \.identity) { ref in
                        if tapSongPlays, let song = ref.song {
                            SongRow(song: song, context: songContext.isEmpty ? [song] : songContext)
                        } else {
                            NavigationLink(value: ref) { MediaRow(ref: ref) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Song actions

struct SongActions: View {
    let song: Song

    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var library: LibraryStore

    var body: some View {
        Button {
            player.enqueueNext(song)
        } label: {
            Label("Reproducir a continuación", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            player.enqueueLast([song])
        } label: {
            Label("Añadir a la cola", systemImage: "text.badge.plus")
        }

        Button {
            library.toggleLike(song)
        } label: {
            Label(library.isLiked(song) ? "Quitar de me gusta" : "Me gusta",
                  systemImage: library.isLiked(song) ? "heart.slash" : "heart")
        }

        Menu {
            ForEach(library.playlists) { playlist in
                Button(playlist.name) { library.add([song], to: playlist) }
            }
            Button("Nueva lista") {
                let playlist = library.createPlaylist(named: song.title)
                library.add([song], to: playlist)
            }
        } label: {
            Label("Añadir a una lista", systemImage: "text.badge.plus")
        }

        ShareLink(item: URL(string: "https://music.youtube.com/watch?v=\(song.id)")!) {
            Label("Compartir", systemImage: "square.and.arrow.up")
        }
        .disabled(song.localPath != nil)

        if song.localPath != nil {
            Button(role: .destructive) {
                library.removeLocal(song)
            } label: {
                Label("Eliminar archivo", systemImage: "trash")
            }
        }
    }
}

// MARK: - Mini player

struct MiniPlayer: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine

    // Split into small pieces on purpose: one large body makes the type checker
    // give up ("unable to type-check this expression in reasonable time").
    var body: some View {
        if let song = player.current {
            card(for: song)
        }
    }

    private func card(for song: Song) -> some View {
        VStack(spacing: 0) {
            progressBar

            HStack(spacing: 12) {
                ArtworkView(url: song.artwork, cornerRadius: 7)
                    .frame(width: 42, height: 42)

                details(for: song)

                Spacer(minLength: 0)

                controls
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08))
        )
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .onTapGesture { app.isPlayerPresented = true }
    }

    private var progressBar: some View {
        ProgressView(value: player.progress)
            .progressViewStyle(.linear)
            .tint(app.settings.accent)
            .scaleEffect(x: 1, y: 0.6, anchor: .center)
    }

    private func details(for song: Song) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(subtitle(for: song))
                .font(.caption2)
                .foregroundStyle(subtitleColor)
                .lineLimit(1)
        }
    }

    private func subtitle(for song: Song) -> String {
        guard let message = player.errorMessage else { return song.artistLine }
        return "No se puede reproducir: \(message)"
    }

    private var subtitleColor: Color {
        player.errorMessage == nil ? Color.secondary : Color.orange
    }

    @ViewBuilder
    private var controls: some View {
        if player.isBuffering || player.isStalled {
            ProgressView()
                .controlSize(.small)
                .frame(width: 34, height: 34)
        } else {
            playPauseButton
        }

        nextButton
    }

    private var playPauseButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
    }

    private var nextButton: some View {
        Button {
            player.next()
        } label: {
            Image(systemName: "forward.fill")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 34, height: 34)
        }
        .buttonStyle(.plain)
    }
}
