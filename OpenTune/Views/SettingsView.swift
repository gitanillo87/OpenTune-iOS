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
        if header.isEmpty { return "sin configurar" }
        return header.contains("SAPISID=") ? "sesión" : "sin SAPISID"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Calidad", selection: $settings.settings.quality) {
                        ForEach(AudioQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    Toggle("Reproducir radio al terminar la cola",
                           isOn: $settings.settings.autoplayRadio)
                } header: {
                    Text("Reproducción")
                } footer: {
                    Text("Las pistas llegan directamente de YouTube Music, de forma anónima. Las cookies y un resolvedor propio solo hacen falta si YouTube rechaza una canción.")
                }

                Section {
                    TextField("Plantilla del resolvedor", text: $settings.settings.streamProxy)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    NavigationLink {
                        CookiesView()
                    } label: {
                        LabeledContent("Cookies de YouTube", value: cookiesStatus)
                    }
                } header: {
                    Text("Streams")
                } footer: {
                    Text("Ejemplo de resolvedor: https://mi-host/audio/{id}, donde {id} se sustituye por el id del vídeo.\n\nSi YouTube responde \"Sign in to confirm you're not a bot\", abre Cookies de YouTube y pega una exportación cookies.txt de youtube.com. Solo se envían a YouTube, y únicamente al resolver una pista.")
                }

                Section {
                    Toggle("Probar una instancia si YouTube se niega", isOn: $settings.settings.relayEnabled)
                    TextField("Instancias extra, separadas por comas", text: $settings.settings.relayInstances)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Relay")
                } footer: {
                    Text("\"Sign in to confirm you're not a bot\" se pide a la dirección que solicita la pista, y puede seguirte al cambiar de red. Con esto activado, la app pregunta a una instancia pública de Invidious: la instancia obtiene la URL de audio desde su propia dirección y este dispositivo sigue haciendo streaming de los bytes. Nunca descarga la canción antes. La instancia puede ver qué vídeo se reproduce, así que desactívalo si prefieres no usarlo; arriba puedes añadir tu propia instancia.")
                }

                Section {
                    Picker("Idioma", selection: catalogueSelection) {
                        ForEach(Self.catalogues) { catalogue in
                            Text(catalogue.name).tag(catalogue.id)
                        }
                        Text("Códigos personalizados").tag("custom")
                    }
                    HStack {
                        Text("Códigos")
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
                    Text("Catálogo")
                } footer: {
                    Text("Cambia el idioma de los títulos y las secciones, y la región de las listas que muestra YouTube Music, por ejemplo es / MX para español y México. Cualquier otro par de dos letras se puede escribir en Códigos.")
                }

                Section("Apariencia") {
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
                            Text(check.running ? "Comprobando…" : "Probar streaming")
                            Spacer()
                            if check.running { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(check.running)

                    if !check.lines.isEmpty {
                        Button {
                            UIPasteboard.general.string = check.lines.joined(separator: "\n")
                        } label: {
                            Label("Copiar informe", systemImage: "doc.on.doc")
                        }
                    }

                    ForEach(check.lines.indices, id: \.self) { index in
                        Text(check.lines[index])
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Diagnóstico")
                } footer: {
                    Text("Pide una pista a YouTube, descarga los primeros kilobytes y deja que AVFoundation abra el mismo archivo; después muestra lo que respondió cada paso. Si una canción no suena, copia estas líneas.")
                }

                Section {
                    HStack {
                        Text("Canciones que te gustan")
                        Spacer()
                        Text("\(library.likedSongs.count)").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Listas")
                        Spacer()
                        Text("\(library.playlists.count)").foregroundStyle(.secondary)
                    }
                    Button("Borrar URLs de streaming guardadas") {
                        StreamResolver.shared.clearCache()
                    }
                    Button("Detener la reproducción", role: .destructive) {
                        player.stop()
                    }
                } header: {
                    Text("Datos")
                }

                Section("Acerca de") {
                    HStack {
                        Text("Versión")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")
                            .foregroundStyle(.secondary)
                    }
                    Link("Autor de OpenTune (proyecto original) en GitHub",
                         destination: URL(string: "https://github.com/Arturo254")!)
                    Link("Licencia (GPL-3.0)",
                         destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Este es un port independiente a Swift inspirado en OpenTune para Android, que a su vez deriva de InnerTune. No está afiliado a YouTube ni a Google.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Listo") { dismiss() }
                }
            }
        }
    }
}
