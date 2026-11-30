import AppKit
import Carbon
import SwiftUI

/// Module 12: Rondo's radial-wheel file converter, unchanged in behavior.
final class FileConverterModule: WinLifeModule {
    let id = "fileConverter"
    var title: String { L("Convertitore file") }
    let symbol = "arrow.triangle.2.circlepath"
    var summary: String { L("Trascina un file, premi un tasto: una ruota di conversioni attorno al cursore.") }
    let inspiredBy = "Rondo"
    // No permissions: drag detection polls public state, the hot key uses Carbon.

    static let finderHotKey = KeyCombo(kVK_ANSI_R, [.control, .option], "R")

    private let monitor = DragMonitor()
    private var welcomeWindow: NSWindow?

    func start() {
        Prefs.registerDefaults()
        monitor.onTap = { kind, urls in WheelController.shared.showForDrag(kind: kind, urls: urls) }
        monitor.onEnd = { WheelController.shared.dragEnded() }
        monitor.start()
        HotkeyManager.shared.register(id: "fileConverter.finderSelection", owner: id, title: L("Apri selezione del Finder"),
                                      combo: Self.finderHotKey) { [weak self] in self?.openFinderSelection() }
        if Prefs.d.bool(forKey: "showWelcome") { showWelcome() }
    }

    func stop() {
        monitor.stop()
        WheelController.shared.hide()
        HotkeyManager.shared.unregisterAll(owner: id)
    }

    func menuItems() -> [NSMenuItem] {
        var items = [
            MenuAction.item(L("Apri selezione del Finder"), key: "r", modifiers: [.control, .option]) { [weak self] in self?.openFinderSelection() },
            MenuAction.item(L("Scegli file…")) { [weak self] in self?.chooseFiles() },
            MenuAction.item(L("Mostra Float")) { FloatShelf.shared.show() },
        ]
        if Shell.ffmpeg == nil {
            items.append(MenuAction.item(L("Installa ffmpeg…")) { FFmpegInstaller.shared.show() })
        }
        return items
    }

    func settingsView() -> AnyView {
        AnyView(FileConverterSettingsView(showWelcome: { [weak self] in self?.showWelcome() }))
    }

    // MARK: Actions

    func openFinderSelection() {
        let urls = Self.finderSelection()
        if urls.isEmpty { chooseFiles() } else { WheelController.shared.showInteractive(urls: urls) }
    }

    func chooseFiles() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.message = L("Scegli i file da convertire")
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        let urls = p.urls
        DispatchQueue.main.async { WheelController.shared.showInteractive(urls: urls) }
    }

    func showWelcome() {
        welcomeWindow?.close()
        welcomeWindow = WindowPresenter.present(nil, title: L("Come si usa il convertitore"), view: WelcomeView(
            openSettings: { SettingsWindow.shared.show(module: "fileConverter") },
            close: { [weak self] in
                Prefs.d.set(false, forKey: "showWelcome")
                self?.welcomeWindow?.close()
            },
            practice: PracticeModel()))
    }

    static func finderSelection() -> [URL] {
        let src = """
        tell application "Finder"
            set out to ""
            repeat with i in (get selection)
                set out to out & POSIX path of (i as alias) & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        return (r?.stringValue ?? "").split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }
}

// MARK: - Settings page

struct FileConverterSettingsView: View {
    var showWelcome: () -> Void

    @AppStorage("convertKey") private var convertKey = 0
    @AppStorage("toolsKey") private var toolsKey = 1
    @AppStorage("actionsKey") private var actionsKey = 2
    @AppStorage("outputMode") private var outputMode = 0
    @AppStorage("customFolder") private var customFolder = ""
    @AppStorage("quality") private var quality = 0.85
    @AppStorage("pdfDPI") private var pdfDPI = 300.0
    @AppStorage("revealAfter") private var revealAfter = false
    @AppStorage("playSound") private var playSound = true
    @AppStorage("ffmpegPath") private var ffmpegPath = ""

    var body: some View {
        Section {
            keyPicker(L("Ruota Converti"), $convertKey)
            keyPicker(L("Ruota Strumenti"), $toolsKey)
            keyPicker(L("Ruota Azioni"), $actionsKey)
            if Set([convertKey, toolsKey, actionsKey]).count < 3 {
                LabeledContent("") {
                    Label(L("Due ruote usano lo stesso tasto"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Hot key globale: ⌃⌥R apre la ruota sui file selezionati nel Finder."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L("Come si usa"), action: showWelcome).controlSize(.small)
            }
        }
        Section {
            LabeledContent(L("Salva i file")) {
                Picker("", selection: $outputMode) {
                    Text(L("Accanto all'originale")).tag(0)
                    Text(L("In Download")).tag(1)
                    Text(L("In una cartella…")).tag(2)
                }
                .labelsHidden().fixedSize()
            }
            if outputMode == 2 {
                LabeledContent(L("Cartella")) {
                    HStack(spacing: 8) {
                        Text(customFolder.isEmpty ? L("Nessuna cartella") : customFolder)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).frame(maxWidth: 220, alignment: .leading)
                        Button(L("Scegli…")) {
                            let p = NSOpenPanel()
                            p.canChooseFiles = false
                            p.canChooseDirectories = true
                            p.canCreateDirectories = true
                            if p.runModal() == .OK, let u = p.url { customFolder = u.path }
                        }
                    }
                }
            }
            LabeledContent(L("Qualità JPG/HEIC/WebP")) {
                HStack(spacing: 8) {
                    Slider(value: $quality, in: 0.3...1.0).frame(width: 180)
                    Text("\(Int(quality * 100))%").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            LabeledContent(L("Risoluzione PDF")) {
                Picker("", selection: $pdfDPI) {
                    Text("72 DPI").tag(72.0)
                    Text("150 DPI").tag(150.0)
                    Text("300 DPI").tag(300.0)
                    Text("600 DPI").tag(600.0)
                }
                .labelsHidden().fixedSize()
            }
            LabeledContent(L("Al termine")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Mostra nel Finder al termine"), isOn: $revealAfter)
                    Toggle(L("Suono al termine"), isOn: $playSound)
                }
            }
        }
        Section {
            LabeledContent("ffmpeg") {
                if let p = Shell.ffmpeg {
                    Label(p, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 300, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        Label(L("non trovato"), systemImage: "xmark.circle").foregroundStyle(.secondary)
                        Button(L("Installa…")) { FFmpegInstaller.shared.show() }.controlSize(.small)
                    }
                }
            }
            LabeledContent(L("Percorso ffmpeg")) {
                TextField("", text: $ffmpegPath, prompt: Text(L("automatico")))
                    .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 260)
            }
        }
    }

    private func keyPicker(_ title: String, _ value: Binding<Int>) -> some View {
        LabeledContent(title) {
            Picker("", selection: value) {
                ForEach(ModKey.allCases) { k in Text("\(k.glyph)  \(k.name)").tag(k.rawValue) }
            }
            .labelsHidden().fixedSize()
        }
    }
}
