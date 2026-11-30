import CoreGraphics
import Foundation

/// Editor tools (toolbar order).
nonisolated enum EditorTool: String, CaseIterable, Sendable {
    /// Toolbar order follows Shottr.
    case select, text, measure, rectangle, spotlight, freehand, arrow, erase, blur, highlighter, pixelate, marker, ellipse, line,
         crop, eyedropper

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .spotlight: "rectangle.center.inset.filled"
        case .erase: "eraser"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .freehand: "scribble"
        case .text: "textformat"
        case .marker: "1.circle"
        case .highlighter: "highlighter"
        case .pixelate: "squareshape.split.3x3"
        case .blur: "drop"
        case .crop: "crop"
        case .measure: "ruler"
        case .eyedropper: "eyedropper"
        }
    }

    var title: String {
        switch self {
        case .select: L("Seleziona")
        case .spotlight: L("Riflettore")
        case .erase: L("Cancella area")
        case .arrow: L("Freccia")
        case .line: L("Linea")
        case .rectangle: L("Rettangolo")
        case .ellipse: L("Ellisse")
        case .freehand: L("Mano libera")
        case .text: L("Testo")
        case .marker: L("Marcatori numerati")
        case .highlighter: L("Evidenziatore")
        case .pixelate: L("Pixel")
        case .blur: L("Sfocatura")
        case .crop: L("Ritaglia")
        case .measure: L("Righello (clic: misura automatica)")
        case .eyedropper: L("Contagocce")
        }
    }
}

/// sRGB color with alpha, components 0...1.
nonisolated struct ShotColor: Equatable, Sendable {
    var r: Double, g: Double, b: Double, a: Double = 1
    static let red = ShotColor(r: 1, g: 0.23, b: 0.19)
    static let yellow = ShotColor(r: 1, g: 0.86, b: 0.1)
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// One vector annotation. Coordinates are **image pixels**, top-left origin.
nonisolated struct Annotation: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable { case arrow, line, rectangle, ellipse, freehand, text, marker, highlighter, pixelate, blur, spotlight, erase }

    var id = UUID()
    var kind: Kind
    /// arrow/line: [start, end]; rectangle-like: [corner, opposite corner]; freehand: path;
    /// text: [top-left]; marker: [center].
    var points: [CGPoint]
    var color: ShotColor = .red
    var width: CGFloat = 4
    var text: String = ""
    /// Text font size or marker radius, in pixels.
    var size: CGFloat = 0
    var number: Int = 0
    /// Text bounds measured at creation (the model stays free of font code).
    var textSize: CGSize = .zero

    /// Normalized rect between the first two points (or the text / marker box).
    var bounds: CGRect {
        switch kind {
        case .text:
            guard let p = points.first else { return .null }
            return CGRect(origin: p, size: textSize)
        case .marker:
            guard let c = points.first else { return .null }
            return CGRect(x: c.x - size, y: c.y - size, width: size * 2, height: size * 2)
        case .freehand:
            guard let f = points.first else { return .null }
            return points.dropFirst().reduce(CGRect(origin: f, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        default:
            guard points.count >= 2 else { return .null }
            return ShotGeometry.selection(from: points[0], to: points[1],
                                          clampedTo: CGRect(x: -1e7, y: -1e7, width: 2e7, height: 2e7))
        }
    }

    func moved(by d: CGVector) -> Annotation {
        var a = self
        a.points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
        return a
    }

    /// True when `p` touches the annotation. `tolerance` is in image pixels (grows when zoomed out).
    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        let tol = tolerance + width / 2
        switch kind {
        case .arrow, .line:
            guard points.count >= 2 else { return false }
            return Self.distance(p, segment: points[0], points[1]) <= tol
        case .freehand:
            if points.count == 1 { return hypot(p.x - points[0].x, p.y - points[0].y) <= tol }
            return zip(points, points.dropFirst()).contains { Self.distance(p, segment: $0, $1) <= tol }
        case .rectangle:
            let r = bounds
            return r.insetBy(dx: -tol, dy: -tol).contains(p) && !r.insetBy(dx: tol, dy: tol).contains(p)
        case .ellipse:
            let r = bounds
            let rx = r.width / 2, ry = r.height / 2
            guard rx > 0, ry > 0 else { return r.insetBy(dx: -tol, dy: -tol).contains(p) }
            let nx = (p.x - r.midX), ny = (p.y - r.midY)
            // Radial distance from the outline, approximated along the ray from the center.
            let k = ((nx * nx) / (rx * rx) + (ny * ny) / (ry * ry)).squareRoot()
            let len = hypot(nx, ny)
            guard k > 0 else { return min(rx, ry) <= tol }
            return abs(len - len / k) <= tol
        case .text, .highlighter, .pixelate, .blur, .spotlight, .erase:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .marker:
            guard let c = points.first else { return false }
            return hypot(p.x - c.x, p.y - c.y) <= size + tolerance
        }
    }

    static func distance(_ p: CGPoint, segment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }
}

/// The editable state of a screenshot: annotations + crop, with snapshot-based undo/redo.
nonisolated struct AnnotationDocument: Sendable {
    struct State: Equatable, Sendable {
        var annotations: [Annotation] = []
        /// Crop in image pixels; nil = whole image.
        var crop: CGRect?
        /// Shottr's "backdrop": export with a gradient margin and a shadow around the screenshot.
        var backdrop = false
    }

    private(set) var state = State()
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    static let undoLimit = 200

    var annotations: [Annotation] { state.annotations }
    var crop: CGRect? { state.crop }
    var backdrop: Bool { state.backdrop }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Next numbered-marker value: one more than the highest marker present (so undo/delete give the number back).
    var nextMarkerNumber: Int { (state.annotations.filter { $0.kind == .marker }.map(\.number).max() ?? 0) + 1 }

    /// Applies a change as one undoable step (no-op changes are not recorded).
    mutating func change(_ body: (inout State) -> Void) {
        var s = state
        body(&s)
        guard s != state else { return }
        undoStack.append(state)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
        state = s
    }

    mutating func add(_ a: Annotation) {
        var a = a
        if a.kind == .marker { a.number = nextMarkerNumber }
        change { $0.annotations.append(a) }
    }

    mutating func remove(id: UUID) { change { $0.annotations.removeAll { $0.id == id } } }

    mutating func replace(_ a: Annotation) {
        change { s in if let i = s.annotations.firstIndex(where: { $0.id == a.id }) { s.annotations[i] = a } }
    }

    mutating func setCrop(_ r: CGRect?) { change { $0.crop = r } }
    mutating func setBackdrop(_ on: Bool) { change { $0.backdrop = on } }

    mutating func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(state)
        state = s
    }

    mutating func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(state)
        state = s
    }

    /// Topmost annotation under a point.
    func hit(_ p: CGPoint, tolerance: CGFloat) -> Annotation? {
        state.annotations.last { $0.hitTest(p, tolerance: tolerance) }
    }
}
