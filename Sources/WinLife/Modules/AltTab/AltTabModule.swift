import AppKit
import SwiftUI

/// Window switcher modeled on AltTab: hold ⌥ and press Tab to see every window as a thumbnail, release to switch.
/// An active event tap (not a Carbon hot key) watches the shortcut, because the switcher must notice ⌥ being
/// released and swallow Tab only while ⌥ is held.
final class AltTabModule: WinLifeModule {
    let id = "altTab"
    var title: String { L("Alt-Tab") }
    let symbol = "rectangle.on.rectangle"
    var summary: String { L("Tieni premuto ⌥ e premi Tab per passare da una finestra all'altra, con anteprime.") }
    let inspiredBy = "AltTab"
    var permissions: [Permission] { [.accessibility, .screenRecording] }

    private var tap: KeyEventTap?
    private var machine = SwitcherKeyMachine()
    private let switcher = SwitcherController()

    func start() {
        guard tap == nil else { return }
        WindowActivity.shared.retain(id)
        machine.reset()
        switcher.onClosedByItself = { [weak self] in self?.machine.reset() }
        let tap = KeyEventTap { [weak self] input in self?.handle(input) ?? false }
        if !tap.start() {
            HUD.shared.failure(L("Alt-Tab non riesce a leggere la tastiera: controlla il permesso Accessibilità"))
        }
        self.tap = tap
    }

    func stop() {
        tap?.stop()
        tap = nil
        machine.reset()
        switcher.close()
        WindowActivity.shared.release(id)
    }

    func settingsView() -> AnyView { AnyView(AltTabSettingsView()) }

    /// Runs inside the event tap callback: decide quickly, do the work afterwards on the main queue (in order).
    private func handle(_ input: KeyInput) -> Bool {
        let (consume, command) = machine.handle(input, shortcut: AltTabPrefs.shortcut)
        if let command {
            DispatchQueue.main.async { [weak self] in self?.switcher.perform(command) }
        }
        return consume
    }
}

// MARK: - Preferences

enum AltTabPrefs {
    static let shortcutKey = "altTab.shortcut"
    static let showMinimizedKey = "altTab.showMinimized"
    static let thumbnailSizeKey = "altTab.thumbnailSize"

    static var shortcut: SwitcherShortcut {
        UserDefaults.standard.string(forKey: shortcutKey).flatMap(SwitcherShortcut.init) ?? .optionTab
    }

    static var showMinimized: Bool { UserDefaults.standard.object(forKey: showMinimizedKey) as? Bool ?? true }

    static var thumbnailSize: ThumbnailSizePreset {
        UserDefaults.standard.string(forKey: thumbnailSizeKey).flatMap(ThumbnailSizePreset.init) ?? .medium
    }
}

// MARK: - Settings page

struct AltTabSettingsView: View {
    @AppStorage(AltTabPrefs.shortcutKey) private var shortcut = SwitcherShortcut.optionTab.rawValue
    @AppStorage(AltTabPrefs.showMinimizedKey) private var showMinimized = true
    @AppStorage(AltTabPrefs.thumbnailSizeKey) private var size = ThumbnailSizePreset.medium.rawValue

    var body: some View {
        Section {
            LabeledContent(L("Apri il selettore con")) {
                Picker("", selection: $shortcut) {
                    ForEach(SwitcherShortcut.allCases) { s in Text(s.display).tag(s.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Tieni premuto il modificatore e premi più volte il tasto per scorrere; rilascia per passare alla finestra. Un tocco rapido torna alla finestra precedente."))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Con il selettore aperto")).fontWeight(.semibold)
                    Text(L("Tab / ⇧Tab e frecce: sposta la selezione   Esc: annulla"))
                    Text(L("W: chiudi finestra   M: riduci a icona   Q: esci dall'app   H: nascondi app"))
                }
            }
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("Finestre")) {
                Toggle(L("Mostra finestre ridotte a icona e di app nascoste"), isOn: $showMinimized)
            }
            LabeledContent(L("Dimensione anteprime")) {
                Picker("", selection: $size) {
                    ForEach(ThumbnailSizePreset.allCases) { p in Text(p.label).tag(p.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
        } footer: {
            Text(L("Vengono mostrate le finestre dello Spazio corrente: macOS non permette di elencare quelle degli altri Spazi senza API private."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }

}
