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

    static let showIconKey = "colorPicker.showStatusItem"
    static var showStatusItem: Bool { UserDefaults.standard.object(forKey: showIconKey) as? Bool ?? true }

    private var window: NSWindow?
    private var statusItem: PopoverStatusItem?
    func popoverPreview() -> AnyView? {
        AnyView(ColorPickerWindowView(model: .shared, pickAction: {}, openSettings: {}))
    }
    private var defaultsObserver: NSObjectProtocol?

    func start() {
        let err = HotkeyManager.shared.register(id: "colorPicker.pick", owner: id, title: L("Preleva colore"),
                                                combo: Self.hotKey) { ColorPickerModel.shared.pick(copy: true) }
        if err != nil { HUD.shared.failure(L("Scorciatoia %@ già in uso", Self.hotKey.display)) }
        if statusItem == nil {
            let host = NSHostingController(rootView: ColorPickerWindowView(
                model: .shared, pickAction: { [weak self] in self?.pickFromPopover() },
                openSettings: { [weak self] in self?.statusItem?.close(); SettingsWindow.shared.show(module: "colorPicker") }))
            host.sizingOptions = [.preferredContentSize] // the popover follows the content (no empty space)
            statusItem = PopoverStatusItem(id: "colorPicker", symbol: "eyedropper", label: L("Selettore colore"),
                                           size: NSSize(width: 360, height: 320), content: host)
        }
        syncStatusItem()
        defaultsObserver = NotificationCenter.default.addMainObserver(forName: UserDefaults.didChangeNotification) { [weak self] _ in
            self?.syncStatusItem()
        }
        ColorPickerModel.shared.onChange = { [weak self] in self?.updateDot() }
    }

    func stop() {
        HotkeyManager.shared.unregisterAll(owner: id)
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o) }
        defaultsObserver = nil
        ColorPickerModel.shared.onChange = nil
        ColorPickerModel.shared.cancel()
        statusItem?.remove()
        statusItem = nil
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

    /// Opens the popover under the menu bar icon; with the icon turned off, the same view opens in a window.
    func openWindow() {
        if let s = statusItem, s.isInstalled {
            s.show()
        } else {
            window = WindowPresenter.present(window, title: L("Color Picker"), view: ColorPickerWindowView(
                model: .shared, pickAction: { ColorPickerModel.shared.pick(copy: false) },
                openSettings: { SettingsWindow.shared.show(module: "colorPicker") }))
        }
    }

    private func syncStatusItem() {
        guard let s = statusItem else { return }
        let want = Self.showStatusItem
        if want, !s.isInstalled { s.install(); updateDot() } else if !want, s.isInstalled { s.remove() }
    }

    private func updateDot() {
        let c = ColorPickerModel.shared.current
        statusItem?.setDot(c.map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) })
    }

    /// The popover closes during the pick and reopens with the result.
    private func pickFromPopover() {
        statusItem?.close()
        ColorPickerModel.shared.pick(copy: false) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.statusItem?.show() }
        }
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
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var completion: (() -> Void)?
    private(set) var history: [String] = UserDefaults.standard.stringArray(forKey: ColorPickerModel.historyKey) ?? []

    /// Kept alive for the whole pick: a local would be deallocated and the callback would never fire.
    @ObservationIgnored private var sampler: NSColorSampler?
    @ObservationIgnored private var copyAfterPick = false

    var preferredFormat: ColorFormat {
        ColorFormat(rawValue: UserDefaults.standard.string(forKey: Self.formatKey) ?? "") ?? .hex
    }
    var uppercaseHex: Bool { UserDefaults.standard.object(forKey: Self.uppercaseKey) as? Bool ?? true }

    func text(_ format: ColorFormat, for c: ColorValue) -> String { c.string(format, uppercaseHex: uppercaseHex) }

    func pick(copy: Bool, completion: (() -> Void)? = nil) {
        guard sampler == nil else { return }
        self.completion = completion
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
        let done = completion
        completion = nil
        defer { done?() }
        guard let srgb = color?.usingColorSpace(.sRGB) else { return }
        let value = ColorValue(r: srgb.redComponent, g: srgb.greenComponent, b: srgb.blueComponent)
        select(value)
        if copyAfterPick { copy(text(preferredFormat, for: value)) }
    }

    func cancel() { sampler = nil }

    func select(_ c: ColorValue, addToHistory: Bool = true) {
        current = c
        onChange?()
        guard addToHistory else { return }
        let hex = c.hex(uppercase: true)
        history.removeAll { $0 == hex }
        history.insert(hex, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        UserDefaults.standard.set(history, forKey: Self.historyKey)
    }

    func remove(_ hex: String) {
        history.removeAll { $0 == hex }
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

// MARK: - Popover / window content

struct ColorPickerWindowView: View {
    var model: ColorPickerModel
    var pickAction: () -> Void
    var openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GlassMetrics.spacing) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(model.current.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? Color.secondary.opacity(0.15))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                    .frame(width: 88, height: 88)
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.current.map { model.text(.hex, for: $0) } ?? L("Nessun colore"))
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    Text(model.current.map { model.text(.rgb, for: $0) } ?? L("Preleva un colore dallo schermo"))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button(action: pickAction) { Label(L("Preleva colore"), systemImage: "eyedropper") }
                            .keyboardShortcut(.defaultAction)
                            .glassButton(prominent: true)
                        ColorPicker(L("Regola"), selection: adjustBinding, supportsOpacity: false)
                            .labelsHidden().help(L("Regola il colore a mano"))
                    }
                }
            }
            .glassCard()

            if let c = model.current {
                VStack(spacing: 4) {
                    ForEach(ColorFormat.allCases) { f in
                        let t = model.text(f, for: c)
                        HStack {
                            Text(f.title).frame(width: 64, alignment: .leading).foregroundStyle(.secondary)
                            Text(t).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(1)
                            Spacer()
                            Button { model.copy(t) } label: { Image(systemName: "doc.on.doc") }
                                .buttonStyle(.borderless).help(L("Copia"))
                        }
                        .font(.callout)
                    }
                }
                .glassCard()
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    GlassSectionLabel(L("Cronologia"))
                    Spacer()
                    Button(action: openSettings) { Image(systemName: "gearshape") }
                        .buttonStyle(.borderless).help(L("Impostazioni"))
                }
                if model.history.isEmpty {
                    Text(L("I colori scelti compariranno qui.")).font(.caption).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 6), count: 10), alignment: .leading, spacing: 6) {
                        ForEach(model.history, id: \.self) { hex in
                            if let c = ColorValue(hex: hex) {
                                Circle()
                                    .fill(Color(red: c.r, green: c.g, blue: c.b))
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.18)))
                                    .frame(width: 26, height: 26)
                                    .help(hex)
                                    .onTapGesture { model.select(c, addToHistory: false) }
                                    .contextMenu {
                                        Button(L("Copia hex")) { model.copy(hex) }
                                        Button(L("Elimina"), role: .destructive) { model.remove(hex) }
                                    }
                            }
                        }
                    }
                }
            }
            .glassCard()
        }
        .padding(GlassMetrics.popoverPadding)
        .frame(width: 360)
    }

    private var adjustBinding: Binding<Color> {
        Binding {
            model.current.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? .gray
        } set: { new in
            guard let c = NSColor(new).usingColorSpace(.sRGB) else { return }
            model.select(ColorValue(r: c.redComponent, g: c.greenComponent, b: c.blueComponent), addToHistory: false)
        }
    }
}

// MARK: - Settings page

struct ColorPickerSettingsView: View {
    @AppStorage(ColorPickerModel.formatKey) private var format = ColorFormat.hex.rawValue
    @AppStorage(ColorPickerModel.uppercaseKey) private var uppercase = true
    @AppStorage(ColorPickerModule.showIconKey) private var showIcon = true

    var body: some View {
        Section {
            LabeledContent(L("Barra dei menu")) {
                Toggle(L("Mostra icona nella barra dei menu"), isOn: $showIcon)
            }
        } footer: {
            Text(L("Con l'icona spenta restano la scorciatoia e il menu di WinLife. Sui MacBook con notch le icone possono sparire quando la barra dei menu è piena."))
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Section {
            LabeledContent(L("Formato copiato")) {
                Picker("", selection: $format) {
                    ForEach(ColorFormat.allCases) { f in Text(f.title).tag(f.rawValue) }
                }
                .labelsHidden().fixedSize()
            }
            LabeledContent(L("Hex")) {
                Toggle(L("Hex maiuscolo"), isOn: $uppercase)
            }
            LabeledContent(L("Scorciatoia globale")) {
                Text(ColorPickerModule.hotKey.display).font(.system(.body, design: .rounded).weight(.semibold))
            }
            LabeledContent(L("Cronologia")) {
                Button(L("Svuota cronologia"), role: .destructive) { ColorPickerModel.shared.clearHistory() }
            }
        }
    }

}
