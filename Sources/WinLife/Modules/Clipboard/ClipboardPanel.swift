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

@Observable final class ClipboardPanelModel {
    var query = ""
    var selection = 0
    var items: [ClipItem] = []

    /// Items shown, pinned first, filtered by the search text.
    var visible: [ClipItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    var selected: ClipItem? {
        let v = visible
        return v.indices.contains(selection) ? v[selection] : nil
    }

    func move(_ delta: Int) {
        let n = visible.count
        guard n > 0 else { return }
        selection = min(n - 1, max(0, selection + delta))
    }
}

final class ClipboardPanelController: NSObject, NSWindowDelegate {
    private weak var module: ClipboardModule?
    private let previousApp: NSRunningApplication?
    private let model = ClipboardPanelModel()
    private let panel: ClipPanel

    var isVisible: Bool { panel.isVisible }

    init(module: ClipboardModule, previousApp: NSRunningApplication?) {
        self.module = module
        self.previousApp = previousApp
        panel = ClipPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 440),
                          styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.handle(e) ?? false }
        panel.contentView = NSHostingView(rootView: ClipboardPanelView(model: model, activate: { [weak self] in self?.pasteSelected() }))
        reload()
    }

    func reload() {
        model.items = module?.history.ordered ?? []
        model.selection = min(model.selection, max(0, model.visible.count - 1))
    }

    func show() {
        reload()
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

    private func pasteSelected() {
        if let item = model.selected { module?.paste(item, previousApp: previousApp) }
    }

    /// Returns true when the event was consumed.
    private func handle(_ e: NSEvent) -> Bool {
        let cmd = e.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        switch Int(e.keyCode) {
        case kVK_Escape: close(); return true
        case kVK_DownArrow: model.move(1); return true
        case kVK_UpArrow: model.move(-1); return true
        case kVK_Return, kVK_ANSI_KeypadEnter: pasteSelected(); return true
        case kVK_Delete where cmd:
            if let item = model.selected { module?.delete(item.id); reload() }
            return true
        case kVK_ANSI_P where cmd:
            if let item = model.selected {
                module?.togglePin(item.id)
                reload()
                if let i = model.visible.firstIndex(where: { $0.id == item.id }) { model.selection = i }
            }
            return true
        default: break
        }
        if cmd, let ch = e.charactersIgnoringModifiers, let n = Int(ch), (1...9).contains(n) {
            let v = model.visible
            if v.indices.contains(n - 1) { module?.paste(v[n - 1], previousApp: previousApp) }
            return true
        }
        return false
    }
}

// MARK: - Views

struct ClipboardPanelView: View {
    var model: ClipboardPanelModel
    var activate: () -> Void

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            SearchField(text: $model.query, placeholder: L("Cerca nella cronologia"))
                .frame(height: 22)
                .padding(10)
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
                                row(item, index: i, selected: i == model.selection)
                                    .id(item.id)
                                    .onTapGesture { model.selection = i; activate() }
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
            Text(L("↵ incolla   ⌘1–9 scelta rapida   ⌘P fissa   ⌘⌫ elimina   esc chiudi"))
                .font(.caption2).foregroundStyle(.secondary).padding(6)
        }
        .frame(width: 440, height: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
        .onChange(of: model.query) { _, _ in model.selection = 0 }
    }

    private func header(_ t: String) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
    }

    private func row(_ item: ClipItem, index: Int, selected: Bool) -> some View {
        HStack(spacing: 8) {
            if item.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange) }
            Text(Self.preview(item.text)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if index < 9 { Text("⌘\(index + 1)").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
        .contentShape(Rectangle())
    }

    static func preview(_ s: String) -> String {
        let flat = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\t", with: " ")
        return String(flat.prefix(160))
    }
}

/// Search field that takes keyboard focus as soon as its panel becomes key.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = placeholder
        f.delegate = context.coordinator
        f.focusRingType = .none
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }

    func updateNSView(_ f: NSSearchField, context: Context) {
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
