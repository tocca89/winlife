import AppKit
import Carbon
import SwiftUI

/// Eyedropper modeled on System Color Picker: pick a pixel anywhere on screen, copy it in your preferred format.
final class ColorPickerModule: WinLifeModule {
    let id = "colorPicker"
    var title: String { L("Selettore colore") }
    let symbol = "eyedropper"
    var summary: String { L("Preleva un colore da qualsiasi punto dello schermo con ⌃⇧C e copialo in Hex, RGB, HSL, OKLCH…") }
    let inspiredBy = "System Color Picker"
    // No permissions: NSColorSampler needs no Screen Recording access.

    static let hotKey = KeyCombo(kVK_ANSI_C, [.control, .shift], "C")

    private var window: NSWindow?

    func start() {
        let err = HotkeyManager.shared.register(id: "colorPicker.pick", owner: id, title: L("Preleva colore"),
                                                combo: Self.hotKey) { ColorPickerModel.shared.pick(copy: true) }
        if err != nil { HUD.shared.failure(L("Scorciatoia %@ già in uso", Self.hotKey.display)) }
    }

    func stop() {
        HotkeyManager.shared.unregisterAll(owner: id)
        ColorPickerModel.shared.cancel()
        window?.close()
        window = nil
    }

    func menuItems() -> [NSMenuItem] {
        [
            MenuAction.item(L("Preleva colore"), key: "c", modifiers: [.control, .shift]) { ColorPickerModel.shared.pick(copy: true) },
            MenuAction.item(L("Apri Color Picker")) { [weak self] in self?.openWindow() },
        ]
    }

    func settingsView() -> AnyView { AnyView(ColorPickerSettingsView()) }

    func openWindow() {
        window = WindowPresenter.present(window, title: L("Color Picker"), view: ColorPickerWindowView(model: .shared))
    }
}

// MARK: - Model

@Observable final class ColorPickerModel {
    static let shared = ColorPickerModel()
    static let formatKey = "colorPicker.format"
    static let uppercaseKey = "colorPicker.uppercaseHex"
    static let historyKey = "colorPicker.history"
    static let historyLimit = 30

    var current: ColorValue?
    private(set) var history: [String] = UserDefaults.standard.stringArray(forKey: ColorPickerModel.historyKey) ?? []

    /// Kept alive for the whole pick: a local would be deallocated and the callback would never fire.
    @ObservationIgnored private var sampler: NSColorSampler?
    @ObservationIgnored private var copyAfterPick = false

    var preferredFormat: ColorFormat {
        ColorFormat(rawValue: UserDefaults.standard.string(forKey: Self.formatKey) ?? "") ?? .hex
    }
    var uppercaseHex: Bool { UserDefaults.standard.object(forKey: Self.uppercaseKey) as? Bool ?? true }

    func text(_ format: ColorFormat, for c: ColorValue) -> String { c.string(format, uppercaseHex: uppercaseHex) }

    func pick(copy: Bool) {
        guard sampler == nil else { return }
        copyAfterPick = copy
        let s = NSColorSampler()
        sampler = s
        s.show { [weak self] color in
            // AppKit calls the selection handler on the main thread.
            MainActor.assumeIsolated { self?.finish(color) }
        }
    }

    private func finish(_ color: NSColor?) {
        sampler = nil
        guard let srgb = color?.usingColorSpace(.sRGB) else { return }
        let value = ColorValue(r: srgb.redComponent, g: srgb.greenComponent, b: srgb.blueComponent)
        select(value)
        if copyAfterPick { copy(text(preferredFormat, for: value)) }
    }

    func cancel() { sampler = nil }

    func select(_ c: ColorValue, addToHistory: Bool = true) {
        current = c
        guard addToHistory else { return }
        let hex = c.hex(uppercase: true)
        history.removeAll { $0 == hex }
        history.insert(hex, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        HUD.shared.success(L("Copiato: %@", text), urls: [])
    }
}

// MARK: - Window

struct ColorPickerWindowView: View {
    var model: ColorPickerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(model.current.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? Color.secondary.opacity(0.15))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.15)))
                    .frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.current.map { model.text(.hex, for: $0) } ?? L("Nessun colore"))
                        .font(.system(.title2, design: .monospaced))
                    Button(L("Scegli colore")) { model.pick(copy: false) }
                        .keyboardShortcut(.defaultAction)
                }
            }
            if let c = model.current {
                VStack(spacing: 6) {
                    ForEach(ColorFormat.allCases) { f in
                        let t = model.text(f, for: c)
                        HStack {
                            Text(f.title).frame(width: 64, alignment: .leading).foregroundStyle(.secondary)
                            Text(t).font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(1)
                            Spacer()
                            Button { model.copy(t) } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless).help(L("Copia"))
                        }
                    }
                }
            }
            Divider()
            Text(L("Cronologia")).font(.headline)
            if model.history.isEmpty {
                Text(L("I colori scelti compariranno qui.")).font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 10), spacing: 6) {
                    ForEach(model.history, id: \.self) { hex in
                        if let c = ColorValue(hex: hex) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color(red: c.r, green: c.g, blue: c.b))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.2)))
                                .frame(width: 28, height: 28)
                                .help(hex)
                                .onTapGesture { model.select(c, addToHistory: false) }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

// MARK: - Settings page

struct ColorPickerSettingsView: View {
    @AppStorage(ColorPickerModel.formatKey) private var format = ColorFormat.hex.rawValue
    @AppStorage(ColorPickerModel.uppercaseKey) private var uppercase = true

    var body: some View {
        Section(L("Scorciatoia")) {
            Picker(L("Formato copiato"), selection: $format) {
                ForEach(ColorFormat.allCases) { f in Text(f.title).tag(f.rawValue) }
            }
            Toggle(L("Hex maiuscolo"), isOn: $uppercase)
            HStack {
                Text(L("Scorciatoia globale"))
                Spacer()
                Text(ColorPickerModule.hotKey.display).font(.system(.body, design: .rounded).weight(.semibold))
            }
        }
        Section(L("Cronologia")) {
            Button(L("Svuota cronologia"), role: .destructive) { ColorPickerModel.shared.clearHistory() }
        }
    }
}
