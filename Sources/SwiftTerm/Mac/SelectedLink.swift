#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit

/// Retain immutable row identities and positions, never mutable render rows.
/// The terminal can receive more output before the renderer takes another frame.
struct TerminalLinkFrame {
    private struct Row {
        let identity: BufferLine.RenderIdentity?
        let generation: UInt64
        let isWrapped: Bool
        let visualColumns: [Int]?

        func matches(_ line: BufferLine) -> Bool {
            identity === line.renderIdentity && generation == line.generation
        }
    }

    private let columns: Int
    private let rows: [Row]

    init(_ snapshot: TerminalSnapshot) {
        columns = snapshot.cols
        rows = snapshot.rows.prefix(snapshot.rowCount).map {
            Row(identity: $0.sourceIdentityToken, generation: $0.sourceGeneration, isWrapped: $0.line.isWrapped,
                visualColumns: $0.bidiLayout?.logicalToVisualCol)
        }
    }

    /// An erase can remove a prefix, a suffix, or the wrap itself. Checking
    /// only the new match would miss rows still visible in the old one.
    func paragraphIsCurrent(at row: Int, in buffer: Buffer) -> Bool {
        let index = row - buffer.yDisp
        guard rows.indices.contains(index) else { return false }
        var first = index
        var last = index
        while first > 0 && rows[first].isWrapped { first -= 1 }
        while last + 1 < rows.count && rows[last + 1].isWrapped { last += 1 }
        guard last < buffer.rows, buffer.yDisp + last < buffer.lines.count else { return false }
        return (first...last).allSatisfy { rows[$0].matches(buffer.lines[buffer.yDisp + $0]) }
    }

    func contains(_ range: Range<Int>, row: Int, in buffer: Buffer) -> Bool {
        let index = row - buffer.yDisp
        guard columns == buffer.cols, rows.indices.contains(index), index < buffer.rows else { return false }
        let source = rows[index]
        let line = buffer.lines[row]
        guard source.matches(line), range.upperBound <= min(line.count, columns) else { return false }
        guard line.renderMode != .single else { return true }
        // Both halves of double-height lines are also double-width. Columns
        // are scaled after BiDi layout, so a logical prefix can be clipped.
        let limit = columns / 2
        guard let visual = source.visualColumns else { return range.upperBound <= limit }
        return range.allSatisfy { visual.indices.contains($0) && (0..<limit).contains(visual[$0]) }
    }
}

extension TerminalView {
    /// True when a stream selection lies inside one visible OSC 8 label or detected link.
    /// This checks the cells, without asking the delegate to open anything.
    public var hasSelectedLink: Bool { selectedLink() != nil }

    /// Request the link under the current selection without needing to hover.
    /// Returns true when the selection identified a link. The delegate and the
    /// normal link policy still decide whether to open the destination.
    @discardableResult
    public func openSelectedLink() -> Bool {
        guard let target = selectedLink() else { return false }
        activateLink(target.link, params: target.params, isExplicit: target.isExplicit)
        return true
    }

    private func selectedLink() -> (link: String, params: [String: String], isExplicit: Bool)? {
        // Never enter the render owner from inside the terminal lock.
        guard let frame = renderOwner.linkFrame() else { return nil }
        return withTerminal { terminal in
            // While a frame is frozen the buffer can already contain a different destination.
            guard !terminal.synchronizedOutputActive,
                  let selection, selection.active, !selection.isBlock else { return nil }
            let first = min(selection.start.row, selection.end.row)
            let last = max(selection.start.row, selection.end.row)
            let lines = terminal.displayBuffer.lines
            guard first >= 0, last < lines.count,
                  (first..<last).allSatisfy({ row in
                      lines[row + 1].isScreenEdgeWrapped && !lines[row].hasTextBeyond(terminal.cols)
                  }),
                  let columns = selection.selectedColumnsRange(row: first, cols: terminal.cols)
            else { return nil }
            // An exclusive end at column zero covers no cells on that row.
            let endsAtWrap = last > first
                && selection.selectedColumnsRange(row: last, cols: terminal.cols) == nil
            let rows = first...(endsAtWrap ? last - 1 : last)
            let hit = Position(col: columns.lowerBound, row: first)
            // Detect against retained text, then reject any match that extends
            // off screen. A clipped path or URL can name a different resource.
            guard let match = terminal.linkMatch(at: .buffer(hit), mode: .explicitAndImplicit,
                                                includingClippedText: true)
            else { return nil }
            if match.isExplicit {
                guard let payload = payloadStringLocked(at: hit),
                      selectsLabelLocked(payload, rows: rows, frame: frame) else { return nil }
            } else {
                guard selectsDetectedLinkLocked(match, rows: rows, frame: frame) else { return nil }
            }
            return resolvedLinkLocked(match: match, at: hit)
        }
    }

    // An explicit label has one match per physical row. Require the same
    // OSC 8 payload (including parameters) across each boundary.
    private func selectsLabelLocked(_ payload: String, rows: ClosedRange<Int>, frame: TerminalLinkFrame) -> Bool {
        terminal.terminalLock.preconditionLocked()
        return rows.allSatisfy { row in
            let line = terminal.displayBuffer.lines[row]
            guard let columns = linkColumnsLocked(row: row),
                  frame.contains(columns, row: row, in: terminal.displayBuffer) else { return false }
            let hit = Position(col: columns.lowerBound, row: row)
            // Canonically equivalent Unicode paths can address different resources.
            guard let label = payloadStringLocked(at: hit), label.utf8.elementsEqual(payload.utf8),
                  let match = terminal.linkMatch(at: .buffer(hit), mode: .explicitOnly),
                  columns.clamped(to: match.range) == columns else { return false }
            return columns.allSatisfy { !line.packedAttribute(at: $0).style.contains(.invisible) }
        }
    }

    // Resolve a wrapped URL or path only once. Check the whole destination,
    // including any unselected suffix, for concealed text or embedded links.
    private func selectsDetectedLinkLocked(_ match: Terminal.LinkMatch, rows: ClosedRange<Int>,
                                           frame: TerminalLinkFrame) -> Bool {
        terminal.terminalLock.preconditionLocked()
        let buffer = terminal.displayBuffer
        guard let first = match.rowRanges.first, let end = match.rowRanges.last?.row,
              match.rowRanges.count == end - first.row + 1,
              first.row <= rows.lowerBound, end >= rows.upperBound,
              frame.paragraphIsCurrent(at: match.row, in: buffer) else { return false }
        // A lost URL prefix can turn a retained suffix into a file path.
        if first.row == 0 && first.range.lowerBound == 0 && buffer.lines[0].isScreenEdgeWrapped {
            return false
        }
        return match.rowRanges.allSatisfy { part in
            let line = buffer.lines[part.row]
            guard frame.contains(part.range, row: part.row, in: buffer) else { return false }
            if rows.contains(part.row) {
                guard let columns = linkColumnsLocked(row: part.row),
                      columns.clamped(to: part.range) == columns else { return false }
            }
            return part.range.allSatisfy { isPlainLinkCell(in: line, column: $0) }
        }
    }

    private func isPlainLinkCell(in line: BufferLine, column: Int) -> Bool {
        !(terminal.enableOsc8Hyperlinks && line.packedCell(at: column).hasPayload)
            && !line.packedAttribute(at: column).style.contains(.invisible)
    }

    // A wide glyph can leave a spacer before a wrap. Widening without
    // reflow adds more padding. Typed spaces and wide tails are text.
    private func linkColumnsLocked(row: Int) -> Range<Int>? {
        terminal.terminalLock.preconditionLocked()
        let line = terminal.displayBuffer.lines[row]
        guard let columns = selectedColumnsRange(row: row, cols: terminal.cols),
              columns.upperBound <= line.count else { return nil }
        guard row + 1 < terminal.displayBuffer.lines.count, columns.upperBound == terminal.cols,
              terminal.displayBuffer.lines[row + 1].isScreenEdgeWrapped else { return columns }
        let end = min(columns.upperBound, line.getTrimmedLength())
        guard end > columns.lowerBound, (end..<columns.upperBound).allSatisfy({
            isPlainLinkCell(in: line, column: $0)
        }) else { return nil }
        return columns.lowerBound..<end
    }
}
#endif
