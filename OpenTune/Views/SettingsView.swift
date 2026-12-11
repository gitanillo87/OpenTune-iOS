import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.dismiss) private var dismiss
    @StateObject private var check = PlaybackCheck()

    private static let accents = [
        "#7C4DFF", "#FF4081", "#1DB954", "#00B0FF", "#FFB300", "#FF5252", "#00E5FF",
    ]

    /// A language YouTube Music has a catalogue in, plus the region its shelf
    /// is shown for. `hl` changes the language of titles and sections, `gl`
    /// changes what is popular and what is recommended.
    private struct Catalogue: Identifiable, Hashable {
        let name: String
        let hl: String
        let gl: String
        var id: String { "\(hl)-\(gl)" }
    }

    private static let catalogues: [Catalogue] = [
        Catalogue(name: "English (United States)", hl: "en", gl: "US"),
        Catalogue(name: "English (United Kingdom)", hl: "en", gl: "GB"),
        Catalogue(name: "Español (España)", hl: "es", gl: "ES"),
        Catalogue(name: "Español (Latinoamérica)", hl: "es", gl: "MX"),
        Catalogue(name: "Português (Brasil)", hl: "pt", gl: "BR"),
        Catalogue(name: "Français", hl: "fr", gl: "FR"),
        Catalogue(name: "Deutsch", hl: "de", gl: "DE"),
        Catalogue(name: "Italiano", hl: "it", gl: "IT"),
        Catalogue(name: "Nederlands", hl: "nl", gl: "NL"),
        Catalogue(name: "Polski", hl: "pl", gl: "PL"),
        Catalogue(name: "Русский", hl: "ru", gl: "RU"),
        Catalogue(name: "Türkçe", hl: "tr", gl: "TR"),
        Catalogue(name: "日本語", hl: "ja", gl: "JP"),
        Catalogue(name: "한국어", hl: "ko", gl: "KR"),
        Catalogue(name: "हिन्दी", hl: "hi", gl: "IN"),
        Catalogue(name: "中文（简体）", hl: "zh", gl: "CN"),
        Catalogue(name: "中文（繁體）", hl: "zh", gl: "TW"),
        Catalogue(name: "Bahasa Indonesia", hl: "id", gl: "ID"),
    ]

    private var catalogueSelection: Binding<String> {
        Binding(
            get: {
                Self.catalogues.first {
                    $0.hl == settings.settings.hl && $0.gl == settings.settings.gl
                }?.id ?? "custom"
            },
            set: { id in
                guard let option = Self.catalogues.first(where: { $0.id == id }) else { return }
                settings.settings.hl = option.hl
                settings.settings.gl = option.gl
            }
        )
    }

    private var cookiesStatus: String {
        let header = settings.settings.cookieHeader
        if header.isEmpty { return "not set" }
        return header.contains("SAPISID=") ? "session" : "no SAPISID"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Quality", selection: $settings.settings.quality) {
                        ForEach(AudioQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    Toggle("Autoplay radio when the queue ends",
                           isOn: $settings.settings.autoplayRadio)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Streams come straight from YouTube Music, anonymously. Cookies and a personal resolver are only needed if a track is refused.")
                }

                Section {
                    TextField("Stream resolver template", text: $settings.settings.streamProxy)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    NavigationLink {
                        CookiesView()
                    } label: {
                        LabeledContent("YouTube cookies", value: cookiesStatus)
                    }
                } header: {
                    Text("Streams")
                } footer: {
                    Text("Ejemplo de resolvedor: https://mi-host/audio/{id} ? {id} se sustituye por el id del v?deo.\n\nSi YouTube responde \"Sign in to confirm you're not a bot\", abre Cookies de YouTube y pega una exportaci?n cookies.txt para youtube.com. Solo se env?an a YouTube, y ?nicamente al resolver una pista.")
                }

                Section {
                    Toggle("Try an instance when YouTube refuses", isOn: $settings.settings.relayEnabled)
                    TextField("Extra instances, comma separated", text: $settings.settings.relayInstances)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Relay")
                } footer: {
                    Text("\"Confirm you're not a bot\" se pide a la direcci?n que solicita la pista, y puede seguirte al cambiar de red. Con esto activado, la app pregunta a una instancia p?blica de Invidious: la instancia obtiene la URL de audio desde su propia direcci?n y este dispositivo sigue haciendo streaming de los bytes. Nunca descarga la canci?n antes. La instancia puede ver qu? v?deo se reproduce, as? que desact?valo si prefieres no usarlo; arriba puedes a?adir tu propia instancia.")
                }

                Section {
                    Picker("Language", selection: catalogueSelection) {
                        ForEach(Self.catalogues) { catalogue in
                            Text(catalogue.name).tag(catalogue.id)
                        }
                        Text("Custom codes").tag("custom")
                    }
                    HStack {
                        Text("Codes")
                        Spacer()
                        TextField("hl", text: $settings.settings.hl)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("/").foregroundStyle(.secondary)
                        TextField("gl", text: $settings.settings.gl)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 60)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    }
                } header: {
                    Text("Catalogue")
                } footer: {
                    Text("Changes the language of titles and sections and the region whose charts YouTube Music shows, e.g. es / MX for Spanish and Mexico. Any other two-letter pair can be typed in Codes.")
                }

                Section("Appearance") {
                    HStack(spacing: 12) {
                        ForEach(Self.accents, id: \.self) { hex in
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: settings.settings.accentHex == hex ? 2 : 0)
                                )
                                .onTapGesture { settings.settings.accentHex = hex }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button {
                        Task { await check.run(song: player.current, settings: settings.settings) }
                    } label: {
                        HStack {
                            Text(check.running ? "Testing…" : "Test streaming")
                            Spacer()
                            if check.running { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(check.running)

                    if !check.lines.isEmpty {
                        Button {
                            UIPasteboard.general.string = check.lines.joined(separator: "\n")
                        } label: {
                            Label("Copy report", systemImage: "doc.on.doc")
                        }
                    }

                    ForEach(check.lines.indices, id: \.self) { index in
                        Text(check.lines[index])
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("Asks YouTube for a stream, downloads the first kilobytes and has AVFoundation open the same file, then prints what each step answered. If a track will not play, copy these lines.")
                }

                Section {
                    HStack {
                        Text("Liked songs")
                        Spacer()
                        Text("\(library.likedSongs.count)").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Playlists")
                        Spacer()
                        Text("\(library.playlists.count)").foregroundStyle(.secondary)
                    }
                    Button("Clear cached stream URLs") {
                        StreamResolver.shared.clearCache()
                    }
                    Button("Stop playback", role: .destructive) {
                        player.stop()
                    }
                } header: {
                    Text("Data")
                }

                Section("About") {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")
                            .foregroundStyle(.secondary)
                    }
                    Link("OpenTune's author on GitHub",
                         destination: URL(string: "https://github.com/Arturo254")!)
                    Link("Licence (GPL-3.0)",
                         destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("This is an independent Swift port inspired by OpenTune for Android, which derives from InnerTune. It is not affiliated with YouTube or Google.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
