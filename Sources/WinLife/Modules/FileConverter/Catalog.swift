import AppKit

nonisolated enum WheelKind: Int, CaseIterable {
    case convert, tools, actions

    var title: String { [L("Converti"), L("Strumenti"), L("Azioni")][rawValue] }
    var symbol: String { ["arrow.triangle.2.circlepath", "wrench.and.screwdriver", "bolt"][rawValue] }
    var next: WheelKind { WheelKind(rawValue: (rawValue + 1) % 3)! }
}

/// One slice of the wheel. The work is either background (file conversions: blocking, may take long)
/// or main-thread (UI actions: pasteboard, AirDrop, panels). The compiler enforces the difference.
nonisolated struct WheelItem: Sendable {
    enum Work: Sendable {
        case background(@Sendable ([URL]) throws -> [URL])
        case main(@MainActor @Sendable ([URL]) throws -> [URL])
    }

    var title: String
    /// SF Symbol name. Empty = draw the title big (used for format names like "PNG").
    var symbol: String = ""
    /// Output extension, used to hide "convert to the same format".
    var ext: String? = nil
    /// Quiet items (file actions) run immediately without progress HUD.
    var quiet: Bool = false
    var doneMessage: String? = nil
    var work: Work

    /// Background item (default for conversions).
    init(title: String, symbol: String = "", ext: String? = nil, quiet: Bool = false, doneMessage: String? = nil,
         run: @escaping @Sendable ([URL]) throws -> [URL]) {
        self.title = title; self.symbol = symbol; self.ext = ext; self.quiet = quiet; self.doneMessage = doneMessage
        work = .background(run)
    }

    /// Main-thread item (needs AppKit: pasteboard, sharing, panels, attributed-string HTML import…).
    static func onMain(title: String, symbol: String = "", ext: String? = nil, quiet: Bool = false, doneMessage: String? = nil,
                       run: @escaping @MainActor @Sendable ([URL]) throws -> [URL]) -> WheelItem {
        var item = WheelItem(title: title, symbol: symbol, ext: ext, quiet: quiet, doneMessage: doneMessage) { _ in [] }
        item.work = .main(run)
        return item
    }

    var mainThread: Bool { if case .main = work { true } else { false } }

    /// Runs synchronously on the main thread (command-line mode and tests).
    @MainActor func runNow(_ urls: [URL]) throws -> [URL] {
        switch work {
        case .background(let f): try f(urls)
        case .main(let f): try f(urls)
        }
    }
}

nonisolated enum Catalog {
    static func items(_ kind: WheelKind, for urls: [URL]) -> [WheelItem] {
        guard !urls.isEmpty else { return [] }
        switch kind {
        case .convert: return filterSameFormat(convertItems(urls), urls) + ffmpegOffer(urls)
        case .tools: return toolItems(urls)
        case .actions: return ActionOps.items()
        }
    }

    static func normExt(_ e: String) -> String {
        let e = e.lowercased()
        return ["jpeg": "jpg", "tif": "tiff", "htm": "html", "aif": "aiff", "markdown": "md", "heif": "heic", "text": "txt"][e] ?? e
    }

    private static func filterSameFormat(_ items: [WheelItem], _ urls: [URL]) -> [WheelItem] {
        let exts = Set(urls.map { normExt($0.pathExtension) })
        guard exts.count == 1, let e = exts.first else { return items }
        return items.filter { $0.ext.map(normExt) != e }
    }

    /// "More formats…" slice for audio/video when ffmpeg is missing: opens the guided installer.
    private static func ffmpegOffer(_ urls: [URL]) -> [WheelItem] {
        guard Shell.ffmpeg == nil, let cat = FileKinds.commonCategory(urls), cat == .audio || cat == .video else { return [] }
        return [WheelItem.onMain(title: L("Altri formati…"), symbol: "plus.circle", quiet: true) { _ in
            FFmpegInstaller.shared.show()
            return []
        }]
    }

    private static func convertItems(_ urls: [URL]) -> [WheelItem] {
        switch FileKinds.commonCategory(urls) {
        case .image: return ImageOps.convertItems()
        case .audio: return MediaOps.audioConvertItems()
        case .video: return MediaOps.videoConvertItems()
        case .pdf: return DocOps.pdfConvertItems()
        case .document: return DocOps.docConvertItems()
        case .table: return TextOps.tableItems()
        case .spreadsheet: return SpreadsheetOps.convertItems()
        case .xml: return XMLOps.convertItems()
        case .subtitle: return TextOps.subtitleItems()
        case .archive: return ArchiveOps.convertItems()
        case .folder: return [ArchiveOps.zipItem, ArchiveOps.tarItem]
        default: return []
        }
    }

    private static func toolItems(_ urls: [URL]) -> [WheelItem] {
        var items: [WheelItem]
        switch FileKinds.commonCategory(urls) {
        case .image: items = ImageOps.toolItems(count: urls.count)
        case .pdf: items = DocOps.pdfToolItems(count: urls.count)
        case .video: items = MediaOps.videoToolItems()
        case .audio: items = MediaOps.audioToolItems()
        case .document, .table, .subtitle: items = [TextOps.wordCountItem]
        case .xml: items = XMLOps.toolItems()
        default: items = []
        }
        items += ffmpegOffer(urls)
        items.append(ArchiveOps.zipItem)
        if items.count < 3 { items.append(ArchiveOps.tarItem) }
        items.append(InfoOps.item)
        return items
    }
}
