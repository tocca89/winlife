import Foundation

/// One worksheet read from an Excel file (.xlsx via `XLSXReader`, legacy .xls via `XLSReader`):
/// cells as display text, row by row; short rows are padded by the converters.
nonisolated struct SpreadsheetSheet: Sendable, Equatable {
    var name: String
    var rows: [[String]]
}

nonisolated enum SpreadsheetFormat {
    static let extensions: Set<String> = ["xlsx", "xlsm", "xls"]
}
