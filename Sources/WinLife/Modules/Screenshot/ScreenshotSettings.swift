import AppKit
import Carbon
import SwiftUI

/// What happens right after a capture.
enum AfterCapture: Int, CaseIterable, Identifiable {
    case openEditor = 0, copyOnly = 1, saveOnly = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .openEditor: L("Apri l'editor")
        case .copyOnly: L("Copia negli appunti")
        case .saveOnly: L("Salva nella cartella")
        }
    }
}

/// Screenshot preferences (UserDefaults keys shared with the settings page's @AppStorage).
enum ShotPrefs {
    static let folderKey = "screenshot.folder"
    static let afterKey = "screenshot.afterCapture"
    static let shadowKey = "screenshot.windowShadow"
    static let soundKey = "screenshot.sound"

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/WinLife Screenshots", isDirectory: true)
    }

    static var folder: URL {
        let s = UserDefaults.standard.string(forKey: folderKey) ?? ""
        return s.isEmpty ? defaultFolder : URL(fileURLWithPath: s, isDirectory: true)
    }

    static var afterCapture: AfterCapture {
        AfterCapture(rawValue: UserDefaults.standard.integer(forKey: afterKey)) ?? .openEditor
    }

    static var includeShadow: Bool { UserDefaults.standard.object(forKey: shadowKey) as? Bool ?? true }
    static var playSound: Bool { UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true }
}

/// Capture modes and their default global shortcuts (⌃⇧1…5).
enum CaptureMode: String, CaseIterable, Identifiable {
    case area, window, fullScreen, scrolling, ocr
    var id: String { rawValue }

    var title: String {
        switch self {
        case .area: L("Cattura area")
        case .window: L("Cattura finestra")
        case .fullScreen: L("Cattura schermo intero")
        case .scrolling: L("Cattura con scorrimento")
        case .ocr: L("Riconosci testo (OCR)")
        }
    }

    var combo: KeyCombo {
        switch self {
        case .area: KeyCombo(kVK_ANSI_1, [.control, .shift], "1")
        case .window: KeyCombo(kVK_ANSI_2, [.control, .shift], "2")
        case .fullScreen: KeyCombo(kVK_ANSI_3, [.control, .shift], "3")
        case .scrolling: KeyCombo(kVK_ANSI_4, [.control, .shift], "4")
        case .ocr: KeyCombo(kVK_ANSI_5, [.control, .shift], "5")
        }
    }

    var hotkeyID: String { "screenshot.\(rawValue)" }
}

/// Live state shown in Settings (hot key conflicts).
@Observable final class ShotStatus {
    static let shared = ShotStatus()
    /// Mode → conflict message, for shortcuts that couldn't be registered.
    var conflicts: [CaptureMode: String] = [:]
}

// MARK: - Settings page

struct ScreenshotSettingsView: View {
    @AppStorage(ShotPrefs.folderKey) private var folder = ""
    @AppStorage(ShotPrefs.afterKey) private var after = AfterCapture.openEditor.rawValue
    @AppStorage(ShotPrefs.shadowKey) private var shadow = true
    @AppStorage(ShotPrefs.soundKey) private var sound = true
    var status = ShotStatus.shared

    var body: some View {
        Section(L("Dopo la cattura")) {
            Picker(L("Azione"), selection: $after) {
                ForEach(AfterCapture.allCases) { a in Text(a.title).tag(a.rawValue) }
            }
            HStack {
                Text(L("Cartella"))
                Spacer()
                Text(folder.isEmpty ? ShotPrefs.defaultFolder.path : folder)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button(L("Scegli…")) {
                    let p = NSOpenPanel()
                    p.canChooseFiles = false
                    p.canChooseDirectories = true
                    p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { folder = u.path }
                }
                if !folder.isEmpty {
                    Button(L("Predefinita")) { folder = "" }
                }
            }
            Toggle(L("Includi l'ombra nelle catture di finestre"), isOn: $shadow)
            Toggle(L("Suono di scatto"), isOn: $sound)
        }
        Section(L("Scorciatoie")) {
            ForEach(CaptureMode.allCases) { m in
                HStack {
                    Text(m.title)
                    if m == .scrolling {
                        Text(L("sperimentale")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let c = status.conflicts[m] {
                        Label(c, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                    }
                    Text(m.combo.display).font(.system(.body, design: .rounded).weight(.semibold))
                }
            }
            Text(L("La cattura con scorrimento è sperimentale: seleziona l'area, scorri lentamente il contenuto, poi premi Fine o Invio. Intestazioni fisse e animazioni possono confondere l'unione."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section(L("Selezione area")) {
            Text(L("Trascina per selezionare · Spazio durante il trascinamento sposta la selezione · Invio cattura lo schermo intero · Esc annulla"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
