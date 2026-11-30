import AppKit
import SwiftUI

/// Hosting view that takes the first click: WinLife's window panels never become key or active, and without
/// this the first click on a thumbnail would be eaten.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Borderless, non-activating floating panel used by Alt-Tab and Dock Preview. It never takes key status, so the
/// frontmost app keeps focus and keyboard input.
final class WindowGridPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
    }
}

/// State of a window grid panel.
@Observable final class WindowGridModel {
    var items: [SwitchableWindow] = []
    var images: [WindowKey: NSImage] = [:]
    var selection: Int?
    var grid = ThumbnailGrid.layout(count: 0, tile: .zero, maxSize: .zero, flow: .rows)
    /// Height of the image area inside a tile.
    var thumbHeight: CGFloat = 0
    /// Close / minimize buttons on the highlighted tile (Dock Preview).
    var showsButtons = false
    /// Hovering a tile selects it.
    var selectOnHover = true

    @ObservationIgnored var onClick: (Int) -> Void = { _ in }
    @ObservationIgnored var onClose: (Int) -> Void = { _ in }
    @ObservationIgnored var onMinimize: (Int) -> Void = { _ in }

    static let titleHeight: CGFloat = 22
    static let inset: CGFloat = 6

    /// Tile size for a thumbnail width (image area ≈ 16:10 plus the title row).
    static func tileSize(thumbWidth: CGFloat) -> CGSize {
        CGSize(width: thumbWidth + inset * 2, height: (thumbWidth * 0.62).rounded() + titleHeight + inset * 2)
    }

    /// Size of the image area for a tile size.
    static func thumbBox(tile: CGSize) -> CGSize {
        CGSize(width: tile.width - inset * 2, height: tile.height - titleHeight - inset * 2)
    }

    /// Captures (or reuses) thumbnails for the visible windows and shows them. Results that arrive after the
    /// items changed are dropped.
    func loadThumbnails(scale: CGFloat) async {
        let box = Self.thumbBox(tile: grid.tile)
        let snapshot = items
        let requests = snapshot.compactMap { w -> ThumbnailRequest? in
            guard w.state == .normal, let id = w.windowID else { return nil }
            return ThumbnailRequest(windowID: id, pixelSize: ThumbnailSizing.pixelSize(window: w.frame.size, box: box, scale: scale))
        }
        // Minimized / hidden windows can't be captured: show the image they had when last visible.
        var out = self.images
        for w in snapshot where w.state != .normal {
            if let id = w.windowID, let cg = WindowThumbnails.shared.lastKnownImage(id) {
                out[w.key] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            }
        }
        self.images = out
        guard !requests.isEmpty else { return }
        let images = await WindowThumbnails.shared.images(for: requests)
        guard snapshot.map(\.key) == items.map(\.key) else { return }
        out = self.images
        for w in snapshot {
            if let id = w.windowID, let cg = images[id] {
                out[w.key] = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            }
        }
        self.images = out
    }
}

struct WindowGridView: View {
    var model: WindowGridModel

    var body: some View {
        let grid = model.grid
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.items.enumerated()), id: \.offset) { i, item in
                if i < grid.count {
                    WindowTileView(item: item, image: model.images[item.key], selected: model.selection == i,
                                   showsButtons: model.showsButtons, tile: grid.tile,
                                   close: { model.onClose(i) }, minimize: { model.onMinimize(i) })
                        .frame(width: grid.tile.width, height: grid.tile.height)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside, model.selectOnHover { model.selection = i }
                            else if !inside, model.showsButtons, model.selection == i { model.selection = nil }
                        }
                        .onTapGesture { model.onClick(i) }
                        .offset(x: grid.origin(of: i).x, y: grid.origin(of: i).y)
                }
            }
        }
        .frame(width: grid.panelSize.width, height: grid.panelSize.height, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.12)))
    }
}

struct WindowTileView: View {
    let item: SwitchableWindow
    let image: NSImage?
    let selected: Bool
    let showsButtons: Bool
    let tile: CGSize
    var close: () -> Void
    var minimize: () -> Void

    var body: some View {
        let box = WindowGridModel.thumbBox(tile: tile)
        VStack(spacing: 0) {
            ZStack {
                if let image {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .opacity(item.state == .normal ? 1 : 0.75)
                        .overlay(alignment: .bottomTrailing) {
                            if let note = stateNote {
                                Text(note).font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.thinMaterial, in: Capsule())
                                    .padding(5)
                            }
                        }
                } else {
                    VStack(spacing: 6) {
                        Image(nsImage: item.appIcon).resizable().frame(width: min(64, box.height * 0.6), height: min(64, box.height * 0.6))
                        if let note = stateNote {
                            Text(note).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
            }
            .frame(width: box.width, height: box.height)
            .overlay(alignment: .topLeading) {
                if showsButtons, selected { buttons.padding(4) }
            }
            HStack(spacing: 5) {
                Image(nsImage: item.appIcon).resizable().frame(width: 16, height: 16)
                Text(item.displayTitle).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
            }
            .frame(width: box.width, height: WindowGridModel.titleHeight)
        }
        .padding(WindowGridModel.inset)
        .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.28) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
    }

    private var stateNote: String? {
        switch item.state {
        case .normal: nil
        case .minimized: L("Ridotta a icona")
        case .hidden: L("App nascosta")
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            circleButton("xmark", color: .red, help: L("Chiudi finestra"), action: close)
            if item.state != .hidden {
                circleButton(item.state == .minimized ? "plus" : "minus", color: .yellow,
                             help: item.state == .minimized ? L("Ripristina finestra") : L("Riduci a icona"), action: minimize)
            }
        }
    }

    private func circleButton(_ symbol: String, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(.black.opacity(0.7))
                .frame(width: 16, height: 16)
                .background(Circle().fill(color))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
