#if !SWIFTTERM_EMBEDDED && os(macOS)
import CoreGraphics
import Foundation

/// A UTF-16 document for the rows currently displayed by the terminal.
/// Each query projects one immutable viewport, including the selection captured with it.
struct MacTerminalAccessibility {
    static let missingRange = NSRange(location: NSNotFound, length: 0)

    let text: NSString
    let caret: Int?
    let selectedRanges: [NSRange]
    private let lineStarts: [Int]
    private let rows: [Row]
    private let columns: Int

    private struct Row {
        let start: Int
        let content: TerminalAccessibilityRow
        let hasLineBreak: Bool

        var end: Int { start + content.length }
    }

    init(snapshot: TerminalContentSnapshot, cursorVisible: Bool, selection: TerminalAccessibilitySelection?) {
        var document = ""
        var offset = 0
        var lineStarts = [0]
        var caret: Int?
        var selected: [NSRange] = []
        var rows: [Row] = []
        let cursorRow = cursorVisible ? snapshot.cursorRow : nil
        let rowCount = snapshot.rows.lastIndex { row in
            row.absoluteRow == cursorRow || row.cells.contains { !$0.isBlank }
        }.map { $0 + 1 } ?? 0

        for (index, row) in snapshot.rows.prefix(rowCount).enumerated() {
            let cursorColumn = row.absoluteRow == cursorRow ? snapshot.cursorColumn : nil
            let projection = TerminalAccessibilityRow(row.cells, cursorColumn: cursorColumn)
            let nextRow = index + 1
            let hasLineBreak = nextRow < rowCount && !snapshot.rows[nextRow].isWrapped

            document += projection.text
            rows.append(Row(start: offset, content: projection, hasLineBreak: hasLineBreak))
            if let cursorColumn {
                caret = offset + projection.offset(at: cursorColumn)
            }
            if let selection, let range = projection.selection(
                selection, row: row.absoluteRow, hasLineBreak: hasLineBreak) {
                selected.append(NSRange(location: offset + range.lowerBound, length: range.count))
            }
            offset += projection.length
            if hasLineBreak {
                document += "\n"
                offset += 1
                lineStarts.append(offset)
            }
        }

        self.text = document as NSString
        self.caret = caret
        self.lineStarts = lineStarts
        self.rows = rows
        self.columns = snapshot.dimensions.cols
        if selection?.isBlock == false, let first = selected.first, let last = selected.last {
            self.selectedRanges = [NSRange(location: first.location, length: NSMaxRange(last) - first.location)]
        } else {
            self.selectedRanges = selected
        }
    }

    var visibleRange: NSRange { NSRange(location: 0, length: text.length) }

    var selectedRange: NSRange {
        selectedRanges.first ?? caret.map { NSRange(location: $0, length: 0) } ?? Self.missingRange
    }

    var selectedText: String? {
        guard !selectedRanges.isEmpty else { return nil }
        return selectedRanges.map { text.substring(with: $0) }.joined(separator: "\n")
    }

    func string(in range: NSRange) -> String? {
        guard contains(range) else { return nil }
        return text.substring(with: range)
    }

    private func contains(_ range: NSRange) -> Bool {
        range.location >= 0 && range.location <= text.length &&
            range.length >= 0 && range.length <= text.length - range.location
    }

    func range(forLine line: Int) -> NSRange {
        guard lineStarts.indices.contains(line) else { return Self.missingRange }
        let next = line + 1
        let end = next < lineStarts.count ? lineStarts[next] : text.length
        return NSRange(location: lineStarts[line], length: end - lineStarts[line])
    }

    func line(for index: Int) -> Int {
        guard index >= 0, index <= text.length else { return NSNotFound }
        return lineStarts.lastIndex { $0 <= index } ?? NSNotFound
    }

    func range(for index: Int) -> NSRange {
        guard index >= 0, index < text.length else { return Self.missingRange }
        return text.rangeOfComposedCharacterSequence(at: index)
    }

    func range(at point: CGPoint, in grid: TerminalAccessibilityGrid) -> NSRange {
        guard let position = grid.position(at: point), rows.indices.contains(position.row) else {
            return Self.missingRange
        }
        let row = rows[position.row]
        let column = grid.logicalColumn(position.col, row: position.row)
        guard let cell = row.content.cells.first(where: { $0.columns.contains(column) }) else {
            return Self.missingRange
        }
        return range(for: row.start + cell.offsets.lowerBound)
    }

    func frame(for range: NSRange, in grid: TerminalAccessibilityGrid) -> CGRect {
        guard contains(range), columns > 0 else { return .null }
        if range.location == text.length {
            guard let row = rows.last else { return .null }
            return grid.frame(columns: endColumn(of: row), row: rows.count - 1)
        }
        // A collapsed range points to the next character, as a caret does.
        let offsets = range.location..<(range.location + max(1, range.length))
        var frame = CGRect.null
        for (index, row) in rows.enumerated() {
            if offsets.overlaps(row.start..<row.end) {
                let local = (offsets.lowerBound - row.start)..<(offsets.upperBound - row.start)
                for cell in row.content.cells where local.overlaps(cell.offsets) {
                    frame = frame.union(grid.frame(columns: cell.columns, row: index))
                }
            }
            if row.hasLineBreak && offsets.contains(row.end) {
                frame = frame.union(grid.frame(columns: endColumn(of: row), row: index))
            }
        }
        return frame
    }

    private func endColumn(of row: Row) -> Range<Int> {
        let column = min(row.content.cells.last?.columns.upperBound ?? 0, columns - 1)
        return column..<(column + 1)
    }
}

/// The terminal draws rows from the top of the AppKit view.
struct TerminalAccessibilityGrid {
    let bounds: CGRect
    let cellSize: CGSize
    let layouts: [BidiRowLayout?]

    func position(at point: CGPoint) -> Position? {
        guard bounds.contains(point), cellSize.width > 0, cellSize.height > 0 else { return nil }
        return Position(col: Int((point.x - bounds.minX) / cellSize.width),
                        row: Int((bounds.maxY - point.y) / cellSize.height))
    }

    func logicalColumn(_ column: Int, row: Int) -> Int {
        guard let layout = layouts[row], layout.visualToLogicalCol.indices.contains(column) else {
            return column
        }
        return layout.visualToLogicalCol[column]
    }

    func frame(columns: Range<Int>, row: Int) -> CGRect {
        let first = visualColumn(columns.lowerBound, row: row)
        let last = visualColumn(columns.upperBound - 1, row: row)
        return CGRect(x: bounds.minX + CGFloat(min(first, last)) * cellSize.width,
                      y: bounds.maxY - CGFloat(row + 1) * cellSize.height,
                      width: CGFloat(abs(last - first) + 1) * cellSize.width, height: cellSize.height)
    }

    private func visualColumn(_ column: Int, row: Int) -> Int {
        guard let layout = layouts[row], layout.logicalToVisualCol.indices.contains(column) else {
            return column
        }
        return layout.logicalToVisualCol[column]
    }
}

/// Uses buffer-relative rows, as SwiftTerm's selection and both renderers do.
struct TerminalAccessibilitySelection {
    let firstBufferRow: Int
    let columns: Int
    let start: Position
    let end: Position
    let isBlock: Bool
    let exclusiveEnd: Bool

    func columns(on absoluteRow: Int) -> Range<Int>? {
        SelectionService.selectedColumns(row: absoluteRow - firstBufferRow, cols: columns,
                                         start: start, end: end, block: isBlock,
                                         exclusiveEnd: exclusiveEnd)
    }

    func includesLineBreak(after absoluteRow: Int) -> Bool {
        let row = absoluteRow - firstBufferRow
        return !isBlock && row >= min(start.row, end.row) && row < max(start.row, end.row)
    }
}

private struct TerminalAccessibilityRow {
    struct Cell {
        let columns: Range<Int>
        let offsets: Range<Int>
    }

    let text: String
    let length: Int
    let cells: [Cell]

    init(_ row: [TerminalCellSnapshot], cursorColumn: Int?) {
        let last = row.lastIndex { !$0.isBlank }
        let writtenColumns = last.map { $0 + max(1, row[$0].width) } ?? 0
        let limit = min(row.count, max(writtenColumns, cursorColumn ?? 0))
        var text = ""
        var offset = 0
        var column = 0
        var cells: [Cell] = []

        func append(_ value: String, columns: Range<Int>) {
            let end = offset + value.utf16.count
            cells.append(Cell(columns: columns, offsets: offset..<end))
            text += value
            offset = end
        }

        while column < limit {
            let cell = row[column]
            let next = column + 1
            let wide = cell.width == 2 && next < limit && row[next].isBlank
            let endColumn = wide ? next + 1 : next
            if cell.attribute.style.contains(.invisible) {
                // Each concealed column still takes up its own space on screen.
                for concealed in column..<endColumn {
                    append(" ", columns: concealed..<(concealed + 1))
                }
            } else {
                append(cell.isBlank ? " " : cell.text, columns: column..<endColumn)
            }
            column = endColumn
        }

        self.text = text
        self.length = offset
        self.cells = cells
    }

    func offset(at column: Int) -> Int {
        cells.first { $0.columns.contains(column) }?.offsets.lowerBound ?? length
    }

    func selection(_ selection: TerminalAccessibilitySelection, row: Int,
                   hasLineBreak: Bool) -> Range<Int>? {
        let columns = selection.columns(on: row)
        let includesBreak = hasLineBreak && selection.includesLineBreak(after: row)
        let start = columns.map { offset(at: $0.lowerBound) } ?? length
        let end = columns.map { range in
            cells.last { $0.columns.overlaps(range) }?.offsets.upperBound ?? start
        } ?? start
        let upperBound = includesBreak ? length + 1 : end
        return start < upperBound ? start..<upperBound : nil
    }
}
#endif
