import AppKit

// MARK: - XML

/// XML → JSON / CSV / Excel, plus format / minify / validate. Parsing uses Foundation's XMLDocument.
/// Table conversions look for the "records": the element name repeated most under one parent
/// (e.g. <product> inside <products>); each record becomes a row, its attributes and leaf children the columns.
nonisolated enum XMLOps {
    // MARK: Tree

    struct Node: Equatable, Sendable {
        var name: String
        var attributes: [Pair] = []
        var children: [Node] = []
        var text: String = ""
        var isLeaf: Bool { children.isEmpty }
    }

    struct Pair: Equatable, Sendable {
        var key: String
        var value: String
    }

    static func parse(_ data: Data) throws -> Node {
        let doc: XMLDocument
        do { doc = try XMLDocument(data: data, options: []) } catch {
            throw OpError(L("XML non valido: %@", error.localizedDescription))
        }
        guard let root = doc.rootElement() else { throw OpError(L("XML vuoto")) }
        return node(root)
    }

    private static func node(_ e: XMLElement) -> Node {
        var n = Node(name: e.name ?? "")
        n.attributes = (e.attributes ?? []).map { Pair(key: $0.name ?? "", value: $0.stringValue ?? "") }
        var text = ""
        for c in e.children ?? [] {
            if let ce = c as? XMLElement { n.children.append(node(ce)) }
            else if c.kind == .text { text += c.stringValue ?? "" }
        }
        n.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return n
    }

    // MARK: JSON (keeps the document order)

    indirect enum JSONValue: Equatable, Sendable {
        case string(String)
        case array([JSONValue])
        case object([(String, JSONValue)])

        static func == (a: JSONValue, b: JSONValue) -> Bool {
            switch (a, b) {
            case let (.string(x), .string(y)): x == y
            case let (.array(x), .array(y)): x == y
            case let (.object(x), .object(y)): x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            default: false
            }
        }
    }

    /// Attributes become "@name", text next to children "#text", repeated children an array.
    static func json(_ n: Node) -> JSONValue {
        if n.isLeaf && n.attributes.isEmpty { return .string(n.text) }
        var pairs: [(String, JSONValue)] = n.attributes.map { ("@" + $0.key, .string($0.value)) }
        var order: [String] = []
        var groups: [String: [JSONValue]] = [:]
        for c in n.children {
            if groups[c.name] == nil { order.append(c.name) }
            groups[c.name, default: []].append(json(c))
        }
        for name in order {
            let values = groups[name] ?? []
            pairs.append((name, values.count == 1 ? values[0] : .array(values)))
        }
        if !n.text.isEmpty { pairs.append(("#text", .string(n.text))) }
        return .object(pairs)
    }

    static func jsonText(_ v: JSONValue, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent), inner = String(repeating: "  ", count: indent + 1)
        switch v {
        case .string(let s): return TextOps.jsonString(s)
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { inner + jsonText($0, indent: indent + 1) }.joined(separator: ",\n") + "\n" + pad + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            return "{\n" + o.map { inner + TextOps.jsonString($0.0) + ": " + jsonText($0.1, indent: indent + 1) }
                .joined(separator: ",\n") + "\n" + pad + "}"
        }
    }

    static func toJSON(_ root: Node) -> String {
        jsonText(.object([(root.name, json(root))])) + "\n"
    }

    // MARK: Table

    /// The repeated record elements (best candidate), or nil if the document has no list of records.
    static func records(_ root: Node) -> [Node]? {
        var best: (score: Double, nodes: [Node])?
        func visit(_ n: Node) {
            let groups = Dictionary(grouping: n.children, by: \.name)
            for (_, nodes) in groups where nodes.count >= 2 {
                // Prefer many records whose content is mostly flat (leaf children / attributes).
                let fields = nodes.map { r in r.attributes.count + r.children.filter(\.isLeaf).count + (r.isLeaf ? 1 : 0) }
                let avgFields = Double(fields.reduce(0, +)) / Double(nodes.count)
                guard avgFields > 0 else { continue }
                let score = Double(nodes.count) * min(avgFields, 12)
                if best == nil || score > best!.score { best = (score, nodes) }
            }
            n.children.forEach(visit)
        }
        visit(root)
        return best?.nodes
    }

    /// Header + rows: attributes, leaf children (repeated ones joined with "; "), and the leaf children of
    /// nested elements as "parent.child". Columns keep the order of first appearance.
    static func table(_ root: Node) throws -> [[String]] {
        guard let recs = records(root) else { throw OpError(L("L'XML non contiene un elenco di record da mettere in tabella")) }
        var columns: [String] = []
        var rows: [[String: String]] = []
        func add(_ key: String, _ value: String, to row: inout [String: String]) {
            if !columns.contains(key) { columns.append(key) }
            row[key] = row[key].map { $0 + "; " + value } ?? value
        }
        for r in recs {
            var row: [String: String] = [:]
            for a in r.attributes { add(a.key, a.value, to: &row) }
            if r.isLeaf { add(r.name, r.text, to: &row) }
            for c in r.children {
                if c.isLeaf {
                    add(c.name, c.text, to: &row)
                    for a in c.attributes { add(c.name + "@" + a.key, a.value, to: &row) }
                } else {
                    for a in c.attributes { add(c.name + "@" + a.key, a.value, to: &row) }
                    for g in c.children where g.isLeaf { add(c.name + "." + g.name, g.text, to: &row) }
                }
            }
            rows.append(row)
        }
        return [columns] + rows.map { row in columns.map { row[$0] ?? "" } }
    }

    // MARK: Wheel items

    static func convertItems() -> [WheelItem] {
        [
            WheelItem(title: "JSON", ext: "json") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "json")
                    try toJSON(parse(Data(contentsOf: u))).write(to: out, atomically: true, encoding: .utf8)
                    return out
                }
            },
            WheelItem(title: "Excel", ext: "xlsx") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "xlsx")
                    // XML exports (Italian price lists…) often write decimals with a comma: make those numbers too.
                    try XLSXWriter.write(table(parse(Data(contentsOf: u))), to: out, decimalComma: true)
                    return out
                }
            },
            WheelItem(title: "CSV", ext: "csv") { urls in
                try urls.map { u in
                    let out = Engine.output(for: u, ext: "csv")
                    try TextOps.serialize(table(parse(Data(contentsOf: u))), sep: ",").write(to: out, atomically: true, encoding: .utf8)
                    return out
                }
            },
        ]
    }

    static func toolItems() -> [WheelItem] {
        [
            WheelItem(title: L("Formatta"), symbol: "text.alignleft") { urls in
                try urls.map { u in try rewrite(u, suffix: L("formattato"), options: [.nodePrettyPrint, .nodeCompactEmptyElement]) }
            },
            WheelItem(title: L("Minifica"), symbol: "arrow.down.right.and.arrow.up.left") { urls in
                try urls.map { u in try rewrite(u, suffix: L("minificato"), options: [.nodeCompactEmptyElement]) }
            },
            WheelItem.onMain(title: L("Valida"), symbol: "checkmark.seal", quiet: true) { urls in
                let lines = urls.prefix(10).map { u -> String in
                    do {
                        _ = try XMLDocument(data: try Data(contentsOf: u), options: [])
                        return "✓ " + u.lastPathComponent + " — " + L("XML ben formato")
                    } catch {
                        return "✗ " + u.lastPathComponent + " — " + error.localizedDescription
                    }
                }
                InfoOps.alert(L("Validazione XML"), lines.joined(separator: "\n\n"), copyable: true)
                return []
            },
        ]
    }

    /// Re-serializes the document (whitespace-only text dropped by the parser) next to the original.
    private static func rewrite(_ u: URL, suffix: String, options: XMLNode.Options) throws -> URL {
        let doc: XMLDocument
        do { doc = try XMLDocument(data: try Data(contentsOf: u), options: []) } catch {
            throw OpError(L("XML non valido: %@", error.localizedDescription))
        }
        let out = Engine.output(for: u, ext: u.pathExtension.isEmpty ? "xml" : u.pathExtension, suffix: suffix)
        try doc.xmlData(options: options).write(to: out)
        return out
    }
}
