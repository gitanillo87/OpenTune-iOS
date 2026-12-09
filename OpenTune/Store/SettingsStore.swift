import Foundation
import SwiftUI

enum AudioQuality: String, Codable, CaseIterable, Identifiable {
    case normal
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .normal: return "Normal (≈128 kbps)"
        case .high: return "High (≈256 kbps)"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var hl: String = "en"
    var gl: String = "US"
    var accentHex: String = "#7C4DFF"
    var quality: AudioQuality = .high
    /// Cookie header used for signed-in player requests (`SAPISID=...`).
    var cookies: String = ""
    /// Optional personal resolver. `{id}` is replaced with the video id, e.g.
    /// `https://my-host/audio/{id}`. Leave empty to ask YouTube directly.
    var streamProxy: String = ""
    var autoplayRadio: Bool = true
    var crossfade: Bool = false
    /// Ask an Invidious instance for the track when YouTube refuses this network.
    var relayEnabled: Bool = true
    /// Extra instances for the relay, comma or newline separated.
    var relayInstances: String = ""

    init() {}

    private enum CodingKeys: String, CodingKey {
        case hl, gl, accentHex, quality, cookies, streamProxy, autoplayRadio, crossfade
        case relayEnabled, relayInstances
    }

    /// Decoded by hand so that adding a setting does not reset the saved ones.
    /// The synthesised decoder throws on a missing key, the store then falls back
    /// to `AppSettings()` and pasted cookies would be lost on every update.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        hl = try container.decodeIfPresent(String.self, forKey: .hl) ?? defaults.hl
        gl = try container.decodeIfPresent(String.self, forKey: .gl) ?? defaults.gl
        accentHex = try container.decodeIfPresent(String.self, forKey: .accentHex) ?? defaults.accentHex
        quality = try container.decodeIfPresent(AudioQuality.self, forKey: .quality) ?? defaults.quality
        cookies = try container.decodeIfPresent(String.self, forKey: .cookies) ?? ""
        streamProxy = try container.decodeIfPresent(String.self, forKey: .streamProxy) ?? ""
        autoplayRadio = try container.decodeIfPresent(Bool.self, forKey: .autoplayRadio) ?? defaults.autoplayRadio
        crossfade = try container.decodeIfPresent(Bool.self, forKey: .crossfade) ?? defaults.crossfade
        relayEnabled = try container.decodeIfPresent(Bool.self, forKey: .relayEnabled) ?? true
        relayInstances = try container.decodeIfPresent(String.self, forKey: .relayInstances) ?? ""
    }

    /// The `Cookie` header value, from either a header or a `cookies.txt` export.
    ///
    /// Browser extensions export the Netscape format, one tab-separated line per
    /// cookie. Sent as a header that whole file is invalid, so the lines that
    /// belong to Google are turned into `name=value` pairs and the rest dropped.
    ///
    /// `#HttpOnly_.youtube.com` lines are the session cookies that matter
    /// (`SAPISID`, `__Secure-3PSID`) and must be kept: dropping every line that
    /// starts with `#` throws away exactly what makes YouTube stop asking.
    var cookieHeader: String {
        let raw = cookies.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        guard raw.contains("\t") else { return raw }

        var pairs: [String] = []
        for line in raw.split(whereSeparator: { $0.isNewline }) {
            var text = String(line).replacingOccurrences(of: "\r", with: "")
            if text.hasPrefix("#HttpOnly_") {
                text.removeFirst("#HttpOnly_".count)
            } else if text.hasPrefix("#") {
                continue
            }
            if text.isEmpty { continue }
            let fields = text.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 7 else { continue }
            let domain = fields[0].lowercased()
            guard domain.contains("youtube.com") || domain.contains("google.com") else { continue }
            let name = fields[5].trimmingCharacters(in: .whitespaces)
            let value = fields[6].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            pairs.append("\(name)=\(value)")
        }
        return pairs.joined(separator: "; ")
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            persist()
            apply()
        }
    }

    private static let key = "opentune.settings.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = decoded
        } else {
            settings = AppSettings()
        }
        apply()
    }

    var accent: Color { Color(hex: settings.accentHex) }

    private func persist() {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    private func apply() {
        InnerTube.shared.config = InnerTubeConfig(hl: settings.hl,
                                                  gl: settings.gl,
                                                  cookies: settings.cookieHeader)
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        _ = Scanner(string: cleaned).scanHexInt64(&value)
        let red, green, blue, alpha: Double
        switch cleaned.count {
        case 3:
            red = Double((value >> 8) & 0xF) / 15
            green = Double((value >> 4) & 0xF) / 15
            blue = Double(value & 0xF) / 15
            alpha = 1
        case 6, 8:
            red = Double((value >> 16) & 0xFF) / 255
            green = Double((value >> 8) & 0xFF) / 255
            blue = Double(value & 0xFF) / 255
            alpha = cleaned.count == 8 ? Double((value >> 24) & 0xFF) / 255 : 1
        default:
            red = 0.49; green = 0.30; blue = 1; alpha = 1
        }
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
