import Foundation
import Testing
@testable import WinLife

private let catalog = """
<?xml version="1.0" encoding="UTF-8"?>
<catalog supplier="ACME">
  <product code="00123" currency="EUR">
    <name>Caffè &amp; Tè</name>
    <price>12.50</price>
    <tag>bio</tag><tag>new</tag>
    <size><w>10</w><h>20</h></size>
  </product>
  <product code="00456">
    <name>Biscotti</name>
    <price>3</price>
  </product>
</catalog>
"""

@Test func xmlToJSONKeepsOrderAttributesAndArrays() throws {
    let root = try XMLOps.parse(Data(catalog.utf8))
    let json = XMLOps.toJSON(root)
    #expect(json.contains("\"@supplier\": \"ACME\""))
    #expect(json.contains("\"tag\": [\n"))
    #expect(json.contains("\"name\": \"Caffè & Tè\""))
    let data = Data(json.utf8)
    #expect((try? JSONSerialization.jsonObject(with: data)) != nil) // valid JSON
}

@Test func xmlTableFindsRecordsAndColumns() throws {
    let rows = try XMLOps.table(XMLOps.parse(Data(catalog.utf8)))
    #expect(rows[0] == ["code", "currency", "name", "price", "tag", "size.w", "size.h"])
    #expect(rows[1] == ["00123", "EUR", "Caffè & Tè", "12.50", "bio; new", "10", "20"])
    #expect(rows[2] == ["00456", "", "Biscotti", "3", "", "", ""])
}

@Test func xmlWithoutRecordsAndInvalidXMLFail() {
    #expect(throws: OpError.self) { try XMLOps.table(XMLOps.parse(Data("<a><b>1</b></a>".utf8))) }
    #expect(throws: OpError.self) { try XMLOps.parse(Data("<a><b></a>".utf8)) }
}

@Test func xmlCategory() {
    #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/x.xml")) == .xml)
    #expect(FileKinds.category(URL(fileURLWithPath: "/tmp/route.gpx")) == .xml)
}
