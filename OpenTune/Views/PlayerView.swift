import SwiftUI
import UIKit

struct PlayerView: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var preview: Double?
    @State private var showQueue = false
    @State private var showLyrics = false

    private var song: Song? { player.current }
    private var totalDuration: Double {
        if player.duration > 0 { return player.duration }
        return Double(song?.duration ?? 0)
    }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                topBar

                if let song {
                    Spacer(minLength: 10)
                    artwork(song)
                    Spacer(minLength: 14)
                    titles(song)
                    if let error = player.errorMessage {
                        errorHint(error)
                    }
                    Spacer(minLength: 10)
                    scrubber
                    controls
                    Spacer(minLength: 10)
                    bottomBar(song)
                } else {
                    EmptyState(symbol: "music.note",
                               title: "Nada en reproducción",
                               message: "Elige una canción desde Inicio, Buscar o tu Biblioteca.")
                    Spacer()
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .frame(maxWidth: 560)
        }
        .sheet(isPresented: $showQueue) {
            QueueView()
        }
        .sheet(isPresented: $showLyrics) {
            if let song {
                LyricsView(song: song)
            }
        }
    }

    // MARK: - Background

    private var background: some View {
        LinearGradient(colors: [
            app.settings.accent.opacity(0.55),
            Color(hex: "#120C1E"),
            Color.black,
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
        .ignoresSafeArea()
        .overlay(Color.black.opacity(0.15).ignoresSafeArea())
    }

    // MARK: - Chrome

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .accessibilityLabel("Cerrar reproductor")

            Spacer()

            VStack(spacing: 1) {
                Text("REPRODUCIENDO DESDE")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.55))
                Text(player.repeatMode == .one ? "Repetir una" : "Tu cola")
                    .font(.caption.weight(.semibold))
            }

            Spacer()

            Menu {
                if let song { SongActions(song: song) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
        }
        .foregroundStyle(.white)
        .padding(.top, 4)
    }

    private func artwork(_ song: Song) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay(
                ArtworkView(url: song.artwork, cornerRadius: 18)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.55), radius: 26, y: 16)
            .frame(maxWidth: 340)
            .padding(.horizontal, 6)
    }

    private func titles(_ song: Song) -> some View {
        VStack(spacing: 6) {
            Text(song.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            Text(song.artistLine)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
    }

    private func errorHint(_ message: String) -> some View {
        VStack(spacing: 6) {
            Text("No se puede reproducir")
                .font(.caption.weight(.bold))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineLimit(10)
                .textSelection(.enabled)
            HStack(spacing: 14) {
                Button("Copiar error") {
                    UIPasteboard.general.string = message
                }
                Button("Abrir ajustes de reproducción") {
                    dismiss()
                    app.showSettings = true
                }
            }
            .font(.caption2.weight(.semibold))
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .padding(.top, 8)
    }

    // MARK: - Progress

    private var scrubber: some View {
        VStack(spacing: 2) {
            SeekBar(
                value: preview ?? player.position,
                total: max(totalDuration, 1),
                isEnabled: player.current != nil && totalDuration > 1,
                onScrub: { seconds in
                    // Only redraw the label when the second changes; the thumb
                    // is drawn by UIKit and does not need a SwiftUI update.
                    if let preview, abs(preview - seconds) < 0.5 { return }
                    preview = seconds
                },
                onCommit: { seconds in
                    preview = nil
                    player.seek(to: seconds)
                }
            )
            .frame(height: 30)

            HStack {
                Text(Song.format(Int(preview ?? player.position)))
                Spacer()
                Text(Song.format(Int(totalDuration)))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    // MARK: - Controls

    private var controls: some View {
        HStack(spacing: 26) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.isShuffleOn ? Color.white : Color.white.opacity(0.45))
            }
            .accessibilityLabel("Aleatorio")

            Button {
                player.previous()
            } label: {
                Image(systemName: "backward.fill").font(.system(size: 26))
            }
            .accessibilityLabel("Anterior")

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle().fill(Color.white).frame(width: 68, height: 68)
                    if player.isBuffering || player.isStalled {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: player.isPlaying ? 0 : 2)
                    }
                }
            }
            .accessibilityLabel(player.isPlaying ? "Pausar" : "Reproducir")

            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill").font(.system(size: 26))
            }
            .accessibilityLabel("Siguiente")

            Button {
                player.cycleRepeat()
            } label: {
                Image(systemName: player.repeatMode.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(player.repeatMode.isActive ? Color.white : Color.white.opacity(0.45))
            }
            .accessibilityLabel("Repetir")
        }
        .foregroundStyle(.white)
        .padding(.top, 6)
    }

    private func bottomBar(_ song: Song) -> some View {
        HStack {
            Button {
                library.toggleLike(song)
            } label: {
                Image(systemName: library.isLiked(song) ? "heart.fill" : "heart")
                    .font(.system(size: 19))
                    .foregroundStyle(library.isLiked(song) ? app.settings.accent : .white.opacity(0.7))
            }
            .accessibilityLabel("Me gusta")

            Spacer()

            Button {
                showQueue = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet")
                    Text("Cola")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white.opacity(0.8))
            }

            Spacer()

            Button {
                showLyrics = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "quote.bubble")
                    Text("Letras")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white.opacity(0.8))
            }
            .accessibilityLabel("Letras")
        }
        .padding(.bottom, 8)
    }
}

// MARK: - Seek bar

/// A `UISlider` instead of SwiftUI's `Slider`: the SwiftUI one is rebuilt by
/// the 0.5 s clock updates, which interrupts a drag and loses the value the
/// finger was on. UIKit keeps its own tracking state, and a tap on the track
/// jumps to that point instead of doing nothing.
private struct SeekBar: UIViewRepresentable {
    var value: Double
    var total: Double
    var isEnabled: Bool
    var onScrub: (Double) -> Void
    var onCommit: (Double) -> Void

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.28)
        slider.isContinuous = true
        slider.addTarget(context.coordinator,
                         action: #selector(Coordinator.changed(_:)),
                         for: .valueChanged)
        slider.addTarget(context.coordinator,
                         action: #selector(Coordinator.ended(_:)),
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        slider.addGestureRecognizer(tap)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = 0
        slider.maximumValue = Float(max(total, 1))
        slider.isEnabled = isEnabled
        // While the finger is down the slider owns its value; overwriting it
        // here is what made dragging fight the clock.
        if !slider.isTracking {
            slider.value = Float(min(max(value, 0), max(total, 1)))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        var parent: SeekBar

        init(parent: SeekBar) { self.parent = parent }

        @objc func changed(_ sender: UISlider) {
            parent.onScrub(Double(sender.value))
        }

        @objc func ended(_ sender: UISlider) {
            parent.onCommit(Double(sender.value))
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let slider = gesture.view as? UISlider, slider.isEnabled else { return }
            let width = slider.bounds.width
            guard width > 1 else { return }
            let track = slider.trackRect(forBounds: slider.bounds)
            let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value)
            let inset = thumb.width / 2
            let usable = max(width - inset * 2, 1)
            let fraction = min(max((gesture.location(in: slider).x - inset) / usable, 0), 1)
            let target = Double(slider.minimumValue)
                + Double(fraction) * (Double(slider.maximumValue) - Double(slider.minimumValue))
            slider.setValue(Float(target), animated: false)
            parent.onScrub(target)
            parent.onCommit(target)
        }
    }
}

// MARK: - Queue

struct QueueView: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if player.queue.isEmpty {
                    Text("La cola está vacía.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { index, song in
                        Button {
                            player.jump(to: index)
                        } label: {
                            HStack(spacing: 10) {
                                if index == player.index {
                                    Image(systemName: "waveform")
                                        .foregroundStyle(app.settings.accent)
                                        .frame(width: 18)
                                } else {
                                    Text("\(index + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.subheadline.weight(index == player.index ? .semibold : .regular))
                                        .lineLimit(1)
                                    Text(song.artistLine)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(song.durationText)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        player.remove(at: offsets)
                    }
                    .onMove { source, destination in
                        player.move(from: source, to: destination)
                    }
                }
            }
            .navigationTitle("Cola")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Listo") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
        }
    }
}
