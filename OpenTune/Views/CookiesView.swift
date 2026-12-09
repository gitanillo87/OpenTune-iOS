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
                Text("Paste a cookies.txt export for youtube.com, or the value of the Cookie header from your browser's developer tools. Only the cookies of youtube.com and google.com are kept. They stay on this device and are sent to YouTube with the player request.")
            }

            Section {
                LabeledContent("Lines", value: "\(lineCount)")
                LabeledContent("SAPISID", value: hasSapisid ? "found" : "missing")
                LabeledContent("Header", value: "\(preview.cookieHeader.count) characters")
            } footer: {
                if lineCount > 0 && !hasSapisid {
                    Text("Without SAPISID YouTube cannot tell this is a session. Export from a browser where you are signed in to youtube.com, and make sure the export is not the one for google.com only.")
                } else if hasSapisid {
                    Text("Looks like a session. Save, then play a track; if YouTube still refuses, the report in Diagnostics shows what it answered.")
                }
            }

            Section {
                Button {
                    if let clipboard = UIPasteboard.general.string, !clipboard.isEmpty {
                        text = clipboard
                    }
                } label: {
                    Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                }
                Button(role: .destructive) {
                    text = ""
                    settings.settings.cookies = ""
                } label: {
                    Label("Remove cookies", systemImage: "trash")
                }
            }
        }
        .navigationTitle("YouTube cookies")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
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
