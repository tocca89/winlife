import AppKit
import Carbon
import SwiftUI

/// Background of window captures (Shottr's "Window Screenshot Background").
nonisolated enum WindowBackground: String, CaseIterable, Identifiable, Sendable {
    /// Window with its shadow on the desktop wallpaper behind it.
    case wallpaper
    /// Shadow on a transparent background.
    case transparent
    /// Shadow on a solid color.
    case solid
    /// No shadow: just the window.
    case trim
    var id: String { rawValue }
    var includesShadow: Bool { self != .trim }
}

/// What the floating thumbnail does when nobody touches it.
nonisolated enum ThumbnailHide: Int, CaseIterable, Identifiable, Sendable {
    case manual = 0, after5 = 5, after10 = 10, after30 = 30
    var id: Int { rawValue }
    /// Seconds before it slides away, nil = only the close button.
    var delay: TimeInterval? { self == .manual ? nil : TimeInterval(rawValue) }
}

/// Auto-hide countdown of the floating thumbnail: hovering pauses it and leaves at least 2 s after the pointer
/// leaves. Pure value, driven by a timer. Unit-tested.
nonisolated struct ThumbnailTimer: Sendable {
    let delay: TimeInterval?
    private(set) var elapsed: TimeInterval = 0
    static let graceAfterHover: TimeInterval = 2

    init(_ hide: ThumbnailHide) { delay = hide.delay }

    /// Advances the countdown; returns true when the thumbnail should hide.
    mutating func tick(_ dt: TimeInterval, hovering: Bool) -> Bool {
        guard let d = delay else { return false }
        if hovering {
            elapsed = min(elapsed, max(0, d - Self.graceAfterHover))
            return false
        }
        elapsed += dt
        return elapsed >= d
    }
}

/// Settings from earlier versions → current ones. Pure, unit-tested.
nonisolated enum ShotSettingsMigration {
    /// Old "after capture" picker (0 editor, 1 copy only, 2 save only) + auto-save / auto-copy toggles
    /// → the three "Mostra · Copia · Salva" checkboxes.
    static func afterFlags(oldAction: Int?, autoSave: Bool?, autoCopy: Bool?) -> (show: Bool, copy: Bool, save: Bool) {
        let action = oldAction ?? 0
        return (action == 0, (autoCopy ?? true) || action == 1, (autoSave ?? true) || action == 2)
    }

    /// Old "include window shadow" toggle → window background.
    static func windowBackground(oldShadow: Bool?) -> WindowBackground { (oldShadow ?? true) ? .transparent : .trim }

    /// Writes the new keys from the old ones (only those not set yet). Old keys are left in place.
    static func migrate(_ d: UserDefaults) {
        if d.object(forKey: ShotPrefs.showKey) == nil || d.object(forKey: ShotPrefs.copyKey) == nil || d.object(forKey: ShotPrefs.saveKey) == nil {
            let f = afterFlags(oldAction: d.object(forKey: ShotPrefs.afterKey) as? Int, autoSave: d.object(forKey: ShotPrefs.autoSaveKey) as? Bool,
                               autoCopy: d.object(forKey: ShotPrefs.autoCopyKey) as? Bool)
            if d.object(forKey: ShotPrefs.showKey) == nil { d.set(f.show, forKey: ShotPrefs.showKey) }
            if d.object(forKey: ShotPrefs.copyKey) == nil { d.set(f.copy, forKey: ShotPrefs.copyKey) }
            if d.object(forKey: ShotPrefs.saveKey) == nil { d.set(f.save, forKey: ShotPrefs.saveKey) }
        }
        if d.string(forKey: ShotPrefs.windowBgKey) == nil {
            d.set(windowBackground(oldShadow: d.object(forKey: ShotPrefs.shadowKey) as? Bool).rawValue, forKey: ShotPrefs.windowBgKey)
        }
    }
}

/// Screenshot preferences (UserDefaults keys shared with the settings page's @AppStorage).
enum ShotPrefs {
    nonisolated static let folderKey = "screenshot.folder"
    nonisolated static let soundKey = "screenshot.sound"
    nonisolated static let fromTopKey = "screenshot.scrollFromTop"
    nonisolated static let downscaleKey = "screenshot.downscaleRetina"
    nonisolated static let windowBgKey = "screenshot.windowBackground"
    nonisolated static let windowBgColorKey = "screenshot.windowBackgroundColor"
    nonisolated static let scrollMaxKey = "screenshot.scrollMaxHeight"
    nonisolated static let scrollSpeedKey = "screenshot.scrollSpeed"
    nonisolated static let classicSelectorKey = "screenshot.classicSelector"
    nonisolated static let magnifierKey = "screenshot.magnifier"
    nonisolated static let showKey = "screenshot.after.show"
    nonisolated static let copyKey = "screenshot.after.copy"
    nonisolated static let saveKey = "screenshot.after.save"
    nonisolated static let areaThumbnailKey = "screenshot.areaThumbnail"
    nonisolated static let thumbnailHideKey = "screenshot.thumbnailHide"
    // Earlier versions (read only by the migration).
    nonisolated static let afterKey = "screenshot.afterCapture"
    nonisolated static let shadowKey = "screenshot.windowShadow"
    nonisolated static let autoSaveKey = "screenshot.autoSave"
    nonisolated static let autoCopyKey = "screenshot.autoCopy"

    private static var d: UserDefaults { .standard }

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/WinLife Screenshots", isDirectory: true)
    }

    static var folder: URL {
        let s = d.string(forKey: folderKey) ?? ""
        return s.isEmpty ? defaultFolder : URL(fileURLWithPath: s, isDirectory: true)
    }

    private static var migratedAfter: (show: Bool, copy: Bool, save: Bool) {
        ShotSettingsMigration.afterFlags(oldAction: d.object(forKey: afterKey) as? Int, autoSave: d.object(forKey: autoSaveKey) as? Bool,
                                         autoCopy: d.object(forKey: autoCopyKey) as? Bool)
    }

    /// "Mostra": open the editor (or the thumbnail) after a capture.
    static var showAfter: Bool { d.object(forKey: showKey) as? Bool ?? migratedAfter.show }
    /// "Copia": every capture (and the edited image when the editor closes) goes to the clipboard.
    static var autoCopy: Bool { d.object(forKey: copyKey) as? Bool ?? migratedAfter.copy }
    /// "Salva": every capture is written to the folder right away, and edits update the same file.
    static var autoSave: Bool { d.object(forKey: saveKey) as? Bool ?? migratedAfter.save }

    static var windowBackground: WindowBackground {
        WindowBackground(rawValue: d.string(forKey: windowBgKey) ?? "")
            ?? ShotSettingsMigration.windowBackground(oldShadow: d.object(forKey: shadowKey) as? Bool)
    }
    static var windowBackgroundColor: ColorValue { ColorValue(hex: d.string(forKey: windowBgColorKey) ?? "") ?? ColorValue(hex: "#2C2C2E")! }

    static var playSound: Bool { d.object(forKey: soundKey) as? Bool ?? true }
    static var scrollFromTop: Bool { d.object(forKey: fromTopKey) as? Bool ?? true }
    /// Scrolling capture stops at this height (pixels).
    static var scrollMaxHeight: Int { max(1000, d.object(forKey: scrollMaxKey) as? Int ?? 20_000) }
    /// 0 (careful) … 1 (fast).
    static var scrollSpeed: Double { min(1, max(0, d.object(forKey: scrollSpeedKey) as? Double ?? 0.6)) }
    /// Classic selector: live screen, no freeze (faster). Advanced: frozen screen + magnifier.
    static var classicSelector: Bool { d.bool(forKey: classicSelectorKey) }
    static var showMagnifier: Bool { d.object(forKey: magnifierKey) as? Bool ?? true }
    /// After an area capture, show the floating thumbnail instead of the editor.
    static var areaThumbnail: Bool { d.bool(forKey: areaThumbnailKey) }
    static var thumbnailHide: ThumbnailHide { ThumbnailHide(rawValue: d.integer(forKey: thumbnailHideKey)) ?? .manual }
    /// Save / copy Retina captures at 1x (half the pixels).
    static var downscaleRetina: Bool { d.object(forKey: downscaleKey) as? Bool ?? false }
}

/// Scrolling speed → automatic-scroll parameters. Pure, unit-tested.
nonisolated enum ScrollSpeed {
    /// Fraction of the region height per step (the stitcher needs ≥ 25 % overlap).
    static func stepFraction(_ speed: Double) -> CGFloat { CGFloat(0.45 + 0.3 * min(1, max(0, speed))) }
    /// Wait before checking that the content settled, in milliseconds.
    static func settleMilliseconds(_ speed: Double) -> Int { Int(280 - 180 * min(1, max(0, speed))) }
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

    /// Shorter label for the settings page's left column.
    var settingsTitle: String { self == .ocr ? L("Testo/QR istantaneo") : title }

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
    @AppStorage(ShotPrefs.soundKey) private var sound = true
    @AppStorage(ShotPrefs.fromTopKey) private var fromTop = true
    @AppStorage(ShotPrefs.downscaleKey) private var downscale = false
    @AppStorage(ShotPrefs.windowBgKey) private var windowBg = ShotPrefs.windowBackground.rawValue
    @AppStorage(ShotPrefs.windowBgColorKey) private var windowBgColor = "#2C2C2E"
    @AppStorage(ShotPrefs.scrollMaxKey) private var scrollMax = 20_000
    @AppStorage(ShotPrefs.scrollSpeedKey) private var scrollSpeed = 0.6
    @AppStorage(ShotPrefs.classicSelectorKey) private var classic = false
    @AppStorage(ShotPrefs.magnifierKey) private var magnifier = true
    @AppStorage(ShotPrefs.showKey) private var show = ShotPrefs.showAfter
    @AppStorage(ShotPrefs.copyKey) private var copy = ShotPrefs.autoCopy
    @AppStorage(ShotPrefs.saveKey) private var save = ShotPrefs.autoSave
    @AppStorage(ShotPrefs.areaThumbnailKey) private var areaThumbnail = false
    @AppStorage(ShotPrefs.thumbnailHideKey) private var thumbnailHide = ThumbnailHide.manual.rawValue
    var status = ShotStatus.shared
    /// Applies a shortcut change (stores it and re-registers the hot keys).
    var setCombo: (ShotAction, KeyCombo?) -> Void
    /// Suspends the module's hot keys while a field is recording.
    var recording: (Bool) -> Void

    var body: some View {
        Section {
            LabeledContent(L("Sfondo finestra")) {
                WindowBackgroundPicker(selection: $windowBg, color: $windowBgColor)
            }
        }
        Section {
            LabeledContent(L("Altezza max scorrimento")) {
                HStack(spacing: 4) {
                    TextField("px", value: $scrollMax, format: .number.grouping(.automatic))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                    Text("px").foregroundStyle(.secondary)
                }
            }
            LabeledContent(L("Velocità scorrimento")) {
                Slider(value: $scrollSpeed, in: 0...1) {
                    EmptyView()
                } minimumValueLabel: {
                    Image(systemName: "tortoise").foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Image(systemName: "hare").foregroundStyle(.secondary)
                }
                .frame(maxWidth: 220)
            }
            LabeledContent(L("Scorrimento")) {
                Toggle(L("Parti dall'inizio della pagina"), isOn: $fromTop)
            }
            if !Permission.accessibility.isGranted {
                LabeledContent(L("Scorrimento automatico")) {
                    Button(L("Concedi Accessibilità…")) { Permission.accessibility.request() }
                }
            }
        } footer: {
            Text(L("Seleziona un'area o fai clic su una finestra: WinLife scorre il contenuto da solo e unisce le immagini, fermandosi in fondo alla pagina (o con Esc / Fine). Lo scorrimento automatico richiede il permesso Accessibilità; senza, scorri tu manualmente. Intestazioni fisse e animazioni possono confondere l'unione."))
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            LabeledContent(L("Selettore area")) {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("", selection: $classic) {
                        Text(L("Avanzato")).tag(false)
                        Text(L("Classico")).tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    Text(classic
                         ? L("Il selettore classico non blocca lo schermo: è più rapido, ma senza lente d'ingrandimento.")
                         : L("Il selettore avanzato blocca lo schermo, mostra la lente d'ingrandimento e permette Spazio per spostare la selezione."))
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent(L("Lente")) {
                Toggle(L("Lente d'ingrandimento mobile"), isOn: $magnifier).disabled(classic)
            }
        }
        Section {
            LabeledContent(L("Dopo lo screenshot")) {
                HStack(spacing: 14) {
                    Toggle(L("Mostra"), isOn: $show)
                    Toggle(L("Copia"), isOn: $copy)
                    Toggle(L("Salva"), isOn: $save)
                }
                .toggleStyle(.checkbox)
            }
            LabeledContent(L("Dopo un'area, mostra")) {
                Picker("", selection: $areaThumbnail) {
                    Text(L("Miniatura")).tag(true)
                    Text(L("Editor")).tag(false)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .disabled(!show)
            }
            LabeledContent(L("Nascondi miniatura")) {
                Picker("", selection: $thumbnailHide) {
                    Text(L("Manualmente (pulsante chiudi)")).tag(ThumbnailHide.manual.rawValue)
                    Text(L("Dopo 5 s")).tag(ThumbnailHide.after5.rawValue)
                    Text(L("Dopo 10 s")).tag(ThumbnailHide.after10.rawValue)
                    Text(L("Dopo 30 s")).tag(ThumbnailHide.after30.rawValue)
                }
                .labelsHidden().fixedSize()
                .disabled(!show || !areaThumbnail)
            }
            LabeledContent(L("Cartella")) {
                HStack(spacing: 8) {
                    Text(folder.isEmpty ? ShotPrefs.defaultFolder.path : folder)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        .frame(maxWidth: 180, alignment: .leading)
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
            }
            LabeledContent(L("Opzioni")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Salva le catture Retina a 1x"), isOn: $downscale)
                    Toggle(L("Suono di scatto"), isOn: $sound)
                }
            }
        } footer: {
            Text(L("Con «Salva» ogni cattura viene salvata subito nella cartella e le modifiche nell'editor aggiornano lo stesso file."))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("Scorciatoie di sistema")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("1. Vai in Impostazioni di Sistema → Tastiera → Abbreviazioni da tastiera"))
                    Text(L("2. Seleziona «Istantanee schermo» e togli le spunte alle scorciatoie di sistema"))
                    Text(L("3. Inserisci ⇧⌘3 in Finestra e ⇧⌘4 in Area qui sotto"))
                    Button(L("Apri Impostazioni di Sistema")) { Self.openKeyboardSettings() }
                }
                .font(.callout)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if ShotAction.allCases.contains(where: status.systemConflict) {
                LabeledContent("") {
                    Label(L("Le scorciatoie di macOS per le istantanee sono ancora attive: macOS le intercetta prima di WinLife. Disattivale come spiegato sopra."),
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                        .frame(maxWidth: 360, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            Text(L("Come riassegnare le scorciatoie predefinite")).font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { status.refreshSystem() }
        Section {
            ForEach(ShotAction.allCases) { a in row(a) }
        } footer: {
            Text(L("Trascina per selezionare · Spazio durante il trascinamento sposta la selezione · Invio cattura lo schermo intero · Esc annulla"))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func row(_ a: ShotAction) -> some View {
        let _ = status.revision
        LabeledContent(a.settingsTitle) {
            VStack(alignment: .leading, spacing: 2) {
                ShortcutRecorder(combo: ShotHotkeys.combo(for: a), onChange: { setCombo(a, $0) }, onRecordingChange: recording)
                    .frame(width: 150, height: 24)
                    // An NSView has no text baseline: give it one at its middle so the left label lines up.
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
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

// MARK: - Window background picker

/// Four small previews (Shottr-style); the selected one gets an accent border.
struct WindowBackgroundPicker: View {
    @Binding var selection: String
    @Binding var color: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(WindowBackground.allCases) { bg in
                VStack(spacing: 6) {
                    Button { selection = bg.rawValue } label: {
                        preview(bg)
                            .frame(width: 70, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(selection == bg.rawValue ? Color.accentColor : Color.primary.opacity(0.15),
                                              lineWidth: selection == bg.rawValue ? 2.5 : 1))
                    }
                    .buttonStyle(.plain)
                    Text(title(bg)).font(.caption)
                    if bg == .solid {
                        ColorPicker("", selection: colorBinding, supportsOpacity: false)
                            .labelsHidden()
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func title(_ bg: WindowBackground) -> String {
        switch bg {
        case .wallpaper: L("Sfondo scrivania")
        case .transparent: L("Trasparente")
        case .solid: L("Colore pieno")
        case .trim: L("Senza ombra")
        }
    }

    private var swiftColor: Color {
        let c = ColorValue(hex: color) ?? ColorValue(r: 0.17, g: 0.17, b: 0.18)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    private var colorBinding: Binding<Color> {
        Binding(get: { swiftColor }, set: { new in
            if let c = NSColor(new).usingColorSpace(.sRGB) {
                color = ColorValue(r: c.redComponent, g: c.greenComponent, b: c.blueComponent).hex()
            }
        })
    }

    @ViewBuilder private func preview(_ bg: WindowBackground) -> some View {
        ZStack {
            switch bg {
            case .wallpaper:
                LinearGradient(colors: [Color(red: 0.1, green: 0.45, blue: 0.2), Color(red: 0.45, green: 0.75, blue: 0.3)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            case .transparent:
                Checkerboard().fill(Color.primary.opacity(0.08))
            case .solid:
                swiftColor
            case .trim:
                Color.clear
            }
            miniWindow(shadow: bg.includesShadow)
                .padding(bg == .trim ? 6 : 12)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func miniWindow(shadow: Bool) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color(white: 0.97))
            .overlay(alignment: .topLeading) {
                HStack(spacing: 3) {
                    Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
                    Circle().fill(Color(red: 1, green: 0.74, blue: 0.18))
                    Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25))
                }
                .frame(height: 5)
                .padding(5)
            }
            .shadow(color: .black.opacity(shadow ? 0.35 : 0), radius: 4, y: 2)
    }
}

/// Checkerboard used for "transparent" previews.
nonisolated struct Checkerboard: Shape {
    var cell: CGFloat = 6
    func path(in rect: CGRect) -> Path {
        var p = Path()
        var y: CGFloat = 0
        var row = 0
        while y < rect.height {
            var x: CGFloat = row % 2 == 0 ? 0 : cell
            while x < rect.width {
                p.addRect(CGRect(x: x, y: y, width: cell, height: cell))
                x += cell * 2
            }
            y += cell
            row += 1
        }
        return p
    }
}
