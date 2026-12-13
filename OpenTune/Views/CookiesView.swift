import SwiftUI
import UIKit

/// Where the cookies are pasted when YouTube asks to confirm the person is not
/// a bot.
///
/// A `SecureField` holds one line; a `cookies.txt` export is dozens, so it needs
/// a real editor. The export is also easy to get wrong (signed out, wrong site),
/// and the app cannot tell a valid session from an invalid one until a track is
/// resolved, so what is checked here is what can be checked locally: whether the
/// export carries `SAPISID`, which is the cookie YouTube looks at.
struct CookiesView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var text = ""

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 200)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Cookies")
            } footer: {
                Text("Pega una exportación cookies.txt de youtube.com, o el valor de la cabecera Cookie de las herramientas de desarrollo del navegador. Solo se conservan las cookies de youtube.com y google.com. Se quedan en este dispositivo y se envían a YouTube junto con la petición del reproductor.")
            }

            Section {
                LabeledContent("Líneas", value: "\(lineCount)")
                LabeledContent("SAPISID", value: hasSapisid ? "encontrado" : "no aparece")
                LabeledContent("Cabecera", value: "\(preview.cookieHeader.count) caracteres")
            } footer: {
                if lineCount > 0 && !hasSapisid {
                    Text("Sin SAPISID YouTube no puede saber que es una sesión. Exporta desde un navegador con la sesión iniciada en youtube.com y comprueba que la exportación no sea solo de google.com.")
                } else if hasSapisid {
                    Text("Parece una sesión válida. Guarda y reproduce una canción; si YouTube sigue negándose, el informe de Diagnóstico muestra lo que respondió.")
                }
            }

            Section {
                Button {
                    if let clipboard = UIPasteboard.general.string, !clipboard.isEmpty {
                        text = clipboard
                    }
                } label: {
                    Label("Pegar del portapapeles", systemImage: "doc.on.clipboard")
                }
                Button(role: .destructive) {
                    text = ""
                    settings.settings.cookies = ""
                } label: {
                    Label("Quitar cookies", systemImage: "trash")
                }
            }
        }
        .navigationTitle("Cookies de YouTube")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Guardar") {
                    settings.settings.cookies = text
                    dismiss()
                }
            }
        }
        .onAppear { text = settings.settings.cookies }
    }

    private var lineCount: Int {
        text.split(whereSeparator: { $0.isNewline }).count
    }

    private var hasSapisid: Bool {
        preview.cookieHeader.contains("SAPISID=")
    }

    /// The settings as they would be with the text in the editor, so the parser
    /// and the check are the same code that the app will use.
    private var preview: AppSettings {
        var copy = settings.settings
        copy.cookies = text
        return copy
    }
}
