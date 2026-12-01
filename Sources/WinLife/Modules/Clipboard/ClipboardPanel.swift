import AppKit
import Carbon
import SwiftUI

/// Non-activating panel that can become key (so the search field takes typing without stealing the frontmost app).
/// Key events are intercepted in `sendEvent`, before the focused text field sees them.
final class ClipPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keyHandler?(event) == true { return }
        super.sendEvent(event)
    }
}

/// State and actions shared by the ⌃⇧V floating panel and the menu bar popover: both show the same list view.
@Observable final class ClipboardPanelModel {
    var query = ""
    var selection = 0
    var items: [ClipItem] = []
    var hovered: UUID?

    @ObservationIgnored weak var module: ClipboardModule?
    /// App to give focus back to when pasting.
    @ObservationIgnored var previousApp: () -> NSRunningApplication? = { nil }
    @ObservationIgnored var closeUI: () -> Void = {}

    var visible: [ClipItem] { ClipSearch.filter(items, query: query) }

    var selected: ClipItem? {
        let v = visible
        return v.indices.contains(selection) ? v[selection] : nil
    }

    func reload() {
        items = module?.history.items ?? []
        selection = min(selection, max(0, visible.count - 1))
    }

    func reset() {
        query = ""
        selection = 0
        hovered = nil
        reload()
    }

    func move(_ delta: Int) {
        let n = visible.count
        guard n > 0 else { return }
        selection = min(n - 1, max(0, selection + delta))
    }

    func paste(_ item: ClipItem) { module?.paste(item, previousApp: previousApp()) }
    func pasteSelected() { if let i = selected { paste(i) } }
    func copy(_ item: ClipItem) { closeUI(); module?.copyOnly(item) }

    func togglePin(_ item: ClipItem) {
        module?.togglePin(item.id)
        reload()
        if let i = visible.firstIndex(where: { $0.id == item.id }) { selection = i }
    }

    func delete(_ item: ClipItem) { module?.delete(item.id); reload() }
    func clear() { module?.clearHistory() }
    func openSettings() { closeUI(); SettingsWindow.shared.show(module: "clipboard") }

    /// Keyboard commands. Returns true when the event was consumed.
    func handleKey(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        switch Int(e.keyCode) {
        case kVK_Escape: closeUI(); return true
        case kVK_DownArrow: move(1); return true
        case kVK_UpArrow: move(-1); return true
        case kVK_Return, kVK_ANSI_KeypadEnter: pasteSelected(); return true
        case kVK_Delete where cmd:
            if let i = selected { delete(i) }
            return true
        case kVK_ANSI_P where cmd:
            if let i = selected { togglePin(i) }
            return true
        default: break
        }
        if cmd, let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n) {
            let v = visible
            if v.indices.contains(n - 1) { paste(v[n - 1]) }
            return true
        }
        return false
    }
}

// MARK: - Floating panel (⌃⇧V)

final class ClipboardPanelController: NSObject, NSWindowDelegate {
    private let previousApp: NSRunningApplication?
    let model = ClipboardPanelModel()
    private let panel: ClipPanel

    var isVisible: Bool { panel.isVisible }

    init(module: ClipboardModule, previousApp: NSRunningApplication?) {
        self.previousApp = previousApp
        panel = ClipPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 440),
                          styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        model.module = module
        model.previousApp = { [weak self] in self?.previousApp }
        model.closeUI = { [weak self] in self?.close() }
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.model.handleKey(e) ?? false }
        panel.contentView = NSHostingView(rootView: ClipboardPanelChrome(model: model))
        model.reload()
    }

    func reload() { model.reload() }

    func show() {
        model.reset()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        var origin = NSPoint(x: mouse.x - panel.frame.width / 2, y: mouse.y - panel.frame.height + 20)
        if let vf = screen?.visibleFrame {
            origin.x = min(max(origin.x, vf.minX + 8), vf.maxX - panel.frame.width - 8)
            origin.y = min(max(origin.y, vf.minY + 8), vf.maxY - panel.frame.height - 8)
        }
        panel.setFrameOrigin(origin)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel.orderOut(nil) }

    func windowDidResignKey(_ notification: Notification) { close() }
}

struct ClipboardPanelChrome: View {
    var model: ClipboardPanelModel
    var body: some View {
        ClipboardListView(model: model)
            .frame(width: 440, height: 440)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
    }
}

// MARK: - Shared list view

struct ClipboardListView: View {
    var model: ClipboardPanelModel

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SearchField(text: $model.query, placeholder: L("Cerca nella cronologia"))
                .frame(height: 24)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            Divider()
            let visible = model.visible
            if visible.isEmpty {
                Text(model.query.isEmpty ? L("Niente ancora: copia qualcosa") : L("Nessun risultato"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(visible.enumerated()), id: \.element.id) { i, item in
                                if item.pinned, i == 0 { header(L("Fissati")) }
                                if !item.pinned, i == 0 || visible[i - 1].pinned, visible.contains(where: \.pinned) { header(L("Recenti")) }
                                ClipRow(item: item, index: i, selected: i == model.selection, hovered: model.hovered == item.id,
                                        model: model)
                                    .id(item.id)
                                    .onTapGesture { model.selection = i; model.paste(item) }
                                    .onHover { inside in
                                        if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: model.selection) { _, new in
                        if visible.indices.contains(new) { proxy.scrollTo(visible[new].id) }
                    }
                }
            }
            Divider()
            HStack {
                Text(L("%d elementi", model.items.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Svuota cronologia")) { model.clear() }
                    .glassButton().controlSize(.small)
                    .disabled(!model.items.contains { !$0.pinned })
                Button { model.openSettings() } label: { Image(systemName: "gearshape") }
                    .glassButton().controlSize(.small).help(L("Impostazioni"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .help(L("↵ incolla   ⌘1–9 scelta rapida   ⌘P fissa   ⌘⌫ elimina   esc chiudi"))
        }
        .onChange(of: model.query) { _, _ in model.selection = 0 }
    }

    private func header(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
    }
}

struct ClipRow: View {
    let item: ClipItem
    let index: Int
    let selected: Bool
    let hovered: Bool
    let model: ClipboardPanelModel

    var body: some View {
        HStack(spacing: 8) {
            if let icon = AppIcons.icon(for: item.sourceApp) {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            } else {
                Image(systemName: "doc.text").frame(width: 22, height: 22).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.preview(item.text)).lineLimit(2).truncationMode(.tail).font(.system(size: 12.5))
                Text(Self.relative(item.date)).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if item.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
            if hovered {
                Menu {
                    actions
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            } else if index < 9 {
                Text("⌘\(index + 1)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.28) : hovered ? Color.primary.opacity(0.08) : .clear))
        .contentShape(Rectangle())
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button(L("Copia")) { model.copy(item) }
        Button(item.pinned ? L("Rimuovi dai fissati") : L("Fissa")) { model.togglePin(item) }
        Button(L("Elimina"), role: .destructive) { model.delete(item) }
    }

    static func preview(_ s: String) -> String {
        let flat = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\t", with: " ")
        return String(flat.prefix(200))
    }

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.locale = Locale(identifier: Lang.current)
        return f
    }()

    static func relative(_ d: Date) -> String {
        formatter.locale = Locale(identifier: Lang.current)
        return formatter.localizedString(for: d, relativeTo: Date())
    }
}

/// App icons by bundle id, cached.
enum AppIcons {
    private static var cache: [String: NSImage?] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        var img: NSImage?
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            img = NSWorkspace.shared.icon(forFile: url.path)
        }
        cache[bundleID] = img
        return img
    }
}

/// Search field that takes keyboard focus as soon as it is in a window that can become key.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let w = self.window else { return }
                w.makeFirstResponder(self)
            }
        }
    }

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.placeholderString = placeholder
        f.delegate = context.coordinator
        f.focusRingType = .none
        return f
    }

    func updateNSView(_ f: Field, context: Context) {
        if f.stringValue != text { f.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ p: SearchField) { parent = p }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSSearchField { parent.text = f.stringValue }
        }
    }
}
