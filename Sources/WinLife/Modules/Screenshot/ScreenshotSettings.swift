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
    static let fromTopKey = "screenshot.scrollFromTop"
    static let autoSaveKey = "screenshot.autoSave"
    static let autoCopyKey = "screenshot.autoCopy"
    static let downscaleKey = "screenshot.downscaleRetina"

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
    static var scrollFromTop: Bool { UserDefaults.standard.object(forKey: fromTopKey) as? Bool ?? true }
    /// Every capture is written to the folder right away, and edits update the same file.
    static var autoSave: Bool { UserDefaults.standard.object(forKey: autoSaveKey) as? Bool ?? true }
    /// Every capture (and the edited image, when the editor closes) goes to the clipboard too.
    static var autoCopy: Bool { UserDefaults.standard.object(forKey: autoCopyKey) as? Bool ?? true }
    /// Save / copy Retina captures at 1x (half the pixels).
    static var downscaleRetina: Bool { UserDefaults.standard.object(forKey: downscaleKey) as? Bool ?? false }
}

/// Capture actions, with Shottr's default shortcuts.
enum ShotAction: String, CaseIterable, Identifiable {
    case fullscreen, area, repeatArea, anyWindow, activeWindow, scrolling, clipboard, ocr
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullscreen: L("Screenshot a schermo intero")
        case .area: L("Screenshot di un'area")
        case .repeatArea: L("Ripeti l'ultima area")
        case .anyWindow: L("Screenshot di una finestra")
        case .activeWindow: L("Screenshot della finestra attiva")
        case .scrolling: L("Screenshot con scorrimento")
        case .clipboard: L("Apri dagli appunti")
        case .ocr: L("Riconoscimento istantaneo testo/QR")
        }
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .fullscreen: KeyCombo(kVK_ANSI_1, [.shift, .command], "1")
        case .area: KeyCombo(kVK_ANSI_4, [.shift, .command], "4")
        case .anyWindow: KeyCombo(kVK_ANSI_3, [.shift, .command], "3")
        case .activeWindow: KeyCombo(kVK_ANSI_2, [.shift, .command], "2")
        case .scrolling: KeyCombo(kVK_ANSI_7, [.shift, .command], "7")
        case .ocr: KeyCombo(kVK_ANSI_O, [.control, .option, .command], "O")
        case .repeatArea, .clipboard: nil
        }
    }

    var hotkeyID: String { "screenshot.\(rawValue)" }
    var defaultsKey: String { "screenshot.hotkey.\(rawValue)" }
}

/// Per-action shortcuts in UserDefaults: missing key = Shottr default, empty data = none, else a JSON KeyCombo.
enum ShotHotkeys {
    static func combo(for a: ShotAction, defaults: UserDefaults = .standard) -> KeyCombo? {
        guard let data = defaults.data(forKey: a.defaultsKey) else { return a.defaultCombo }
        if data.isEmpty { return nil }
        return (try? JSONDecoder().decode(KeyCombo.self, from: data)) ?? a.defaultCombo
    }

    static func set(_ c: KeyCombo?, for a: ShotAction, defaults: UserDefaults = .standard) {
        let data = c.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        defaults.set(data, forKey: a.defaultsKey)
    }
}

/// macOS's own screenshot shortcuts (System Settings → Keyboard → Keyboard Shortcuts → Screenshots).
/// Read-only: WinLife never writes system preferences.
nonisolated enum SystemScreenshotHotkeys {
    struct Default: Sendable {
        let keyCode: Int
        let mods: NSEvent.ModifierFlags.RawValue
    }

    /// AppleSymbolicHotKeys id → default combination.
    static let defaults: [Int: Default] = [
        28: Default(keyCode: kVK_ANSI_3, mods: NSEvent.ModifierFlags([.shift, .command]).rawValue),           // screen → file
        29: Default(keyCode: kVK_ANSI_3, mods: NSEvent.ModifierFlags([.control, .shift, .command]).rawValue), // screen → clipboard
        30: Default(keyCode: kVK_ANSI_4, mods: NSEvent.ModifierFlags([.shift, .command]).rawValue),           // area → file
        31: Default(keyCode: kVK_ANSI_4, mods: NSEvent.ModifierFlags([.control, .shift, .command]).rawValue), // area → clipboard
        184: Default(keyCode: kVK_ANSI_5, mods: NSEvent.ModifierFlags([.shift, .command]).rawValue),          // options
    ]

    /// Ids that are enabled. An id missing from the dictionary has never been changed, so it is enabled.
    static func enabledIDs(in symbolicHotKeys: [String: Any]?) -> Set<Int> {
        Set(defaults.keys.filter { id in
            guard let entry = symbolicHotKeys?[String(id)] as? [String: Any] else { return true }
            if let b = entry["enabled"] as? Bool { return b }
            if let n = entry["enabled"] as? Int { return n != 0 }
            return true
        })
    }

    /// The enabled system shortcut a combination collides with.
    static func conflict(keyCode: Int, mods: NSEvent.ModifierFlags, enabled: Set<Int>) -> Int? {
        let m = mods.intersection([.command, .control, .option, .shift]).rawValue
        return defaults.first { id, d in enabled.contains(id) && d.keyCode == keyCode && d.mods == m }?.key
    }

    static func currentDictionary() -> [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
}

/// Live state shown in Settings.
@Observable final class ShotStatus {
    static let shared = ShotStatus()
    /// Action → registration error ("already used by…").
    var conflicts: [ShotAction: String] = [:]
    /// Bumped when shortcuts change so the page re-reads them.
    var revision = 0
    var enabledSystemIDs: Set<Int> = []

    func refreshSystem() { enabledSystemIDs = SystemScreenshotHotkeys.enabledIDs(in: SystemScreenshotHotkeys.currentDictionary()) }

    func systemConflict(for a: ShotAction) -> Bool {
        guard let c = ShotHotkeys.combo(for: a) else { return false }
        return SystemScreenshotHotkeys.conflict(keyCode: Int(c.keyCode), mods: c.flags, enabled: enabledSystemIDs) != nil
    }
}

// MARK: - Settings page

struct ScreenshotSettingsView: View {
    @AppStorage(ShotPrefs.folderKey) private var folder = ""
    @AppStorage(ShotPrefs.afterKey) private var after = AfterCapture.openEditor.rawValue
    @AppStorage(ShotPrefs.shadowKey) private var shadow = true
    @AppStorage(ShotPrefs.soundKey) private var sound = true
    @AppStorage(ShotPrefs.fromTopKey) private var fromTop = true
    @AppStorage(ShotPrefs.autoSaveKey) private var autoSave = true
    @AppStorage(ShotPrefs.autoCopyKey) private var autoCopy = true
    @AppStorage(ShotPrefs.downscaleKey) private var downscale = false
    var status = ShotStatus.shared
    /// Applies a shortcut change (stores it and re-registers the hot keys).
    var setCombo: (ShotAction, KeyCombo?) -> Void
    /// Suspends the module's hot keys while a field is recording.
    var recording: (Bool) -> Void

    var body: some View {
        Section(L("Come riassegnare le scorciatoie predefinite")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("1. Vai in Impostazioni di Sistema → Tastiera → Abbreviazioni da tastiera"))
                Button(L("Apri Impostazioni di Sistema")) { Self.openKeyboardSettings() }
                    .padding(.leading, 14)
                Text(L("2. Seleziona «Istantanee schermo» e togli le spunte alle scorciatoie di sistema"))
                Text(L("3. Inserisci ⇧⌘3 in Finestra e ⇧⌘4 in Area qui sotto"))
            }
            .font(.callout)
            if ShotAction.allCases.contains(where: status.systemConflict) {
                Label(L("Le scorciatoie di macOS per le istantanee sono ancora attive: macOS le intercetta prima di WinLife. Disattivale come spiegato sopra."),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            }
        }
        .onAppear { status.refreshSystem() }
        Section(L("Scorciatoie")) {
            ForEach(ShotAction.allCases.filter { $0 != .ocr }) { a in row(a) }
            row(.ocr)
        }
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
            Toggle(L("Salva automaticamente ogni screenshot"), isOn: $autoSave)
            if autoSave {
                Text(L("Ogni cattura viene salvata subito nella cartella; le modifiche nell'editor aggiornano lo stesso file."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(L("Copia anche negli appunti"), isOn: $autoCopy)
            Toggle(L("Salva le catture Retina a 1x"), isOn: $downscale)
            Toggle(L("Includi l'ombra nelle catture di finestre"), isOn: $shadow)
            Toggle(L("Suono di scatto"), isOn: $sound)
        }
        Section(L("Screenshot con scorrimento")) {
            Toggle(L("Parti dall'inizio della pagina"), isOn: $fromTop)
            Text(L("Seleziona un'area o fai clic su una finestra: WinLife scorre il contenuto da solo e unisce le immagini, fermandosi in fondo alla pagina (o con Esc / Fine). Lo scorrimento automatico richiede il permesso Accessibilità; senza, scorri tu manualmente. Intestazioni fisse e animazioni possono confondere l'unione."))
                .font(.caption).foregroundStyle(.secondary)
            if !Permission.accessibility.isGranted {
                HStack {
                    Label(L("Accessibilità non concessa: lo scorrimento sarà manuale"), systemImage: "hand.raised")
                        .foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Button(L("Concedi…")) { Permission.accessibility.request() }.controlSize(.small)
                }
            }
        }
        Section(L("Selezione area")) {
            Text(L("Trascina per selezionare · Spazio durante il trascinamento sposta la selezione · Invio cattura lo schermo intero · Esc annulla"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func row(_ a: ShotAction) -> some View {
        let _ = status.revision
        HStack {
            Text(a.title)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                ShortcutRecorder(combo: ShotHotkeys.combo(for: a), onChange: { setCombo(a, $0) }, onRecordingChange: recording)
                    .frame(width: 150, height: 24)
                if let c = status.conflicts[a] {
                    Text(c).font(.caption).foregroundStyle(.orange)
                } else if status.systemConflict(for: a) {
                    Text(L("Usata anche da macOS")).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    static func openKeyboardSettings() {
        let urls = ["x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
                    "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts"]
        for s in urls {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return }
        }
    }
}
