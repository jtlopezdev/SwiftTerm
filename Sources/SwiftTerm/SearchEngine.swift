//
//  SearchEngine.swift
//  SwiftTerm
//
//  Ported from xterm.js search addon infrastructure.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

struct SearchResult: Equatable {
    let term: String
    let col: Int
    let row: Int
    let size: Int

    var start: Position { Position(col: col, row: row) }
}

/// The selection covers complete terminal cells. The search can match
/// more than once within one cell, so navigation and counts also need
/// the UTF-16 units between the match and each edge of the selection.
/// These distances survive changes to the text before the selected cells.
struct SearchHit: Equatable {
    let result: SearchResult
    let startInset: Int
    let endInset: Int

    /// Appending a combining mark changes the distance to the end of
    /// the cell without moving or replacing the selected occurrence.
    func isSameOccurrence (as other: SearchHit) -> Bool {
        result == other.result && startInset == other.startInset
    }

    func moved(to row: Int) -> SearchHit {
        let moved = SearchResult(term: result.term, col: result.col, row: row, size: result.size)
        return SearchHit(result: moved, startInset: startInset, endInset: endInset)
    }
}

/// Output can change a logical line without moving the selected cells.
/// An old range is only a candidate until a search confirms it again.
struct SearchAnchor {
    let hit: SearchHit
    let needsValidation: Bool
    let revision: UInt64?
}

struct SearchSelection: Equatable {
    let start: Position
    let end: Position
}

final class SearchEngine {
    private let terminal: Terminal
    private let lineCache: SearchLineCache
    private let nonWordScalars: Set<Unicode.Scalar> = Set(" ~!@#$%^&*()+`-=[]{}|\\;:\"',./<>?".unicodeScalars)
    private var compiledRegex: (pattern: String, caseSensitive: Bool, regex: NSRegularExpression?)?
#if DEBUG
    /// Search entry and wrapped-parent row visits. Access under the terminal lock.
    private(set) var testingRowVisits = 0
    /// Rows that `visibleMatches` translated. Access under the terminal lock.
    private(set) var testingVisibleRowsTranslated = 0
#endif

    /// Rows that `visibleMatches` reads above and below the visible rows.
    static let visibleMatchMargin = 64
    /// The most time that one `visibleMatches` call can use, in nanoseconds.
    /// The search runs with the terminal lock held when a frame is prepared,
    /// so its cost has a limit. A search that uses more time gives no result.
    ///
    /// An optimized build needs 0.2 ms (80x24) to 2.2 ms (200x50, all cells
    /// match) for one search. A debug build needs four to five times more,
    /// so its limit is higher.
#if DEBUG
    var visibleMatchTimeLimit: UInt64 = 20_000_000
#else
    var visibleMatchTimeLimit: UInt64 = 4_000_000
#endif

    /// The most time that one regex find (`find`, `findAll`, find next,
    /// find previous) can use, in nanoseconds. A find runs with the
    /// terminal lock held, and a regex can backtrack without end. A regex
    /// find that uses more time stops: it gives no match, and `findAll`
    /// gives the matches that it has.
    ///
    /// A plain-text find has no limit. Its time is linear in the size of
    /// the buffer, and a limit could report "not found" for a term that
    /// is in a large scrollback.
    var findTimeLimit: UInt64 = 1_000_000_000
    /// The time (uptime nanoseconds) at which the find in progress stops.
    private var findDeadline: UInt64?

    /// The stop time for a find with these options: only a regex find
    /// has one.
    private func findDeadline (for options: SearchOptions?) -> UInt64? {
        guard options?.regex == true else { return nil }
        return TerminalEventTime.now().uptimeNanoseconds &+ findTimeLimit
    }

    /// True when the find in progress is past its time limit.
    private func findIsLate () -> Bool {
        guard let findDeadline else { return false }
        return TerminalEventTime.now().uptimeNanoseconds >= findDeadline
    }

    init (terminal: Terminal, lineCache: SearchLineCache) {
        self.terminal = terminal
        self.lineCache = lineCache
    }

    func find (term: String, startRow: Int, startCol: Int, searchOptions: SearchOptions? = nil) -> SearchResult? {
        if term.isEmpty {
            return nil
        }
        if startCol > terminal.cols {
            return nil
        }
        findDeadline = findDeadline(for: searchOptions)
        defer { findDeadline = nil }

        lineCache.initLinesCache()

        let rows = terminal.displayBuffer.lines.count
        guard (0..<rows).contains(startRow) else { return nil }
        var position = SearchPosition(startCol: startCol, startRow: startRow)
        let hit = findInLine(term: term, searchPosition: &position, searchOptions: searchOptions)
            ?? firstMatch(of: term, in: (startRow + 1)..<rows, options: searchOptions)
        return hit?.result
    }

    /// The first `limit` matches, top to bottom, each starting past the end
    /// of the one before. One pass over each logical line: searching again
    /// from each match's end walked the line from its start every time.
    /// To detect overflow, include one more match and finish the final
    /// counted cell. A selected occurrence beyond the cap may be in it.
    func findAll (term: String, searchOptions: SearchOptions? = nil, limit: Int,
                  probingForMore: Bool = false) -> [SearchHit] {
        guard !term.isEmpty, limit > 0 else {
            return []
        }
        findDeadline = findDeadline(for: searchOptions)
        defer { findDeadline = nil }

        lineCache.initLinesCache()

        let buffer = terminal.displayBuffer
        let options = searchOptions ?? SearchOptions()
        var results: [SearchHit] = []
        for row in 0..<buffer.lines.count where row == 0 || !buffer.lines[row].isWrapped {
            let entry = logicalLine(at: row)
            let line = entry.lineAsString
            let finished = forEachMatch(of: term, in: line, options: options, deadline: findDeadline) { found, range in
                let match = hit(term: options.regex ? String(line[found]) : term, at: range, row: row,
                                offsets: entry.lineOffsets)
                results.append(match)
                return results.count < limit ||
                    (probingForMore && match.result.start == results[limit - 1].result.start)
            }
            if !finished || (probingForMore ? results.count > limit : results.count == limit) {
                break
            }
        }
        return results
    }

    /// The columns of all matches on the rows `firstRow ..< firstRow + rowCount`.
    ///
    /// The result index is the row minus `firstRow`. The ranges of a row are
    /// in ascending order, and adjacent ranges are merged.
    ///
    /// This is the frame path. It reads only the window
    /// `firstRow - visibleMatchMargin ..< firstRow + rowCount + visibleMatchMargin`
    /// and it does not use the lines cache. When a logical line is longer
    /// than the window, the search sees only the part in the window. At such
    /// a clip edge the result can be different from `findNext`, which
    /// searches the full logical line:
    /// - a regex anchor (`^`, `$`) or a lookaround can match at the edge;
    /// - the whole-word test sees the edge as a word boundary;
    /// - a match that crosses the edge is absent or shorter.
    /// A different result is visible only if it extends across the margin.
    ///
    /// The result is nil when the search used more than
    /// `visibleMatchTimeLimit`. There is no partial result: highlights on
    /// only the top rows of the view would look like a wrong search. The
    /// time limit also stops a regex that backtracks without end.
    func visibleMatches (term: String, searchOptions: SearchOptions? = nil,
                         firstRow: Int, rowCount: Int) -> [[Range<Int>]]? {
        let buffer = terminal.displayBuffer
        let cols = terminal.cols
        let lineCount = buffer.lines.count
        guard !term.isEmpty, rowCount > 0, cols > 0, firstRow >= 0, firstRow < lineCount else {
            return []
        }
        let endRow = min(firstRow + rowCount, lineCount)
        let windowTop = max(0, firstRow - Self.visibleMatchMargin)
        let windowLast = min(lineCount, endRow + Self.visibleMatchMargin) - 1
        let options = searchOptions ?? SearchOptions()
        var rows = [[Range<Int>]](repeating: [], count: endRow - firstRow)
        let deadline = TerminalEventTime.now().uptimeNanoseconds &+ visibleMatchTimeLimit

        var row = firstRow
        while row > windowTop && buffer.lines[row].isWrapped {
            row -= 1
        }
        while row < endRow {
            if TerminalEventTime.now().uptimeNanoseconds >= deadline {
                return nil
            }
            let entry = lineCache.translateBufferLineToStringWithWrap(
                lineIndex: row, trimRight: true, lastRow: windowLast)
#if DEBUG
            testingVisibleRowsTranslated &+= entry.lineOffsets.count
#endif
            let line = entry.lineAsString
            let offsets = entry.lineOffsets
            // Matches come in ascending order, so the row of a match is
            // found from the row of the match before it, and each row's
            // column table is built one time.
            var tables = [ColumnTable?](repeating: nil, count: offsets.count)
            var startRowOffset = 0
            let finished = forEachMatch(of: term, in: line, options: options, deadline: deadline) { _, range in
                let offset = range.lowerBound
                let end = range.upperBound
                while startRowOffset < offsets.count - 1 && offset >= offsets[startRowOffset + 1] {
                    startRowOffset += 1
                }
                var endRowOffset = startRowOffset
                while endRowOffset < offsets.count - 1 && end > offsets[endRowOffset + 1] {
                    endRowOffset += 1
                }
                if row + startRowOffset >= endRow {
                    return false
                }
                if row + endRowOffset < firstRow {
                    return true
                }
                if tables[startRowOffset] == nil {
                    tables[startRowOffset] = columnTable(row: row + startRowOffset)
                }
                if tables[endRowOffset] == nil {
                    tables[endRowOffset] = columnTable(row: row + endRowOffset)
                }
                var col = tables[startRowOffset]!.startColumn(offset - offsets[startRowOffset])
                let endCol = tables[endRowOffset]!.endColumn(end - offsets[endRowOffset])
                var remaining = endCol - col + cols * (endRowOffset - startRowOffset)
                var matchRow = row + startRowOffset
                while remaining > 0 && matchRow < endRow {
                    let count = min(remaining, cols - col)
                    guard count > 0 else {
                        break
                    }
                    if matchRow >= firstRow {
                        let index = matchRow - firstRow
                        if let last = rows[index].last, last.upperBound >= col {
                            rows[index][rows[index].count - 1] = last.lowerBound..<max(last.upperBound, col + count)
                        } else {
                            rows[index].append(col..<(col + count))
                        }
                    }
                    remaining -= count
                    matchRow += 1
                    col = 0
                }
                return true
            }
            if !finished {
                return nil
            }
            row += offsets.count
        }
        return rows
    }

    /// Calls `body` for each match in `line` that the options accept, with
    /// the match and its UTF-16 range in the line. The matches are in
    /// ascending order and do not overlap. `body` returns false to stop.
    ///
    /// With a `deadline` (uptime nanoseconds), the search stops when the
    /// time is past it, also in the middle of one regex match attempt. The
    /// result is false only for a search that the deadline stopped.
    ///
    /// A regex gets one pass on the full line, so `^`, `$`, `\b` and
    /// lookarounds see the real text around each match. A search that starts
    /// again at the end of each match takes that position as a line start.
    @discardableResult
    private func forEachMatch (of term: String, in line: String, options: SearchOptions,
                               deadline: UInt64? = nil,
                               _ body: (_ found: Range<String.Index>, _ range: Range<Int>) -> Bool) -> Bool {
        var matchCount = 0
        // The clock is read one time for each 64 matches.
        func isLate () -> Bool {
            guard let deadline else { return false }
            matchCount &+= 1
            return matchCount & 63 == 0 && TerminalEventTime.now().uptimeNanoseconds >= deadline
        }
        var lower = line.startIndex
        var lowerOffset = 0
        // Count from the previous match to keep a long line linear. Joined
        // graphemes can span cells, and a query may use a different normalization.
        func offsets (of found: Range<String.Index>) -> Range<Int> {
            let offset = lowerOffset + line.utf16.distance(from: lower, to: found.lowerBound)
            lowerOffset = offset + line.utf16.distance(from: found.lowerBound, to: found.upperBound)
            lower = found.upperBound
            return offset..<lowerOffset
        }
        if options.regex {
            guard let regex = regex(for: term, caseSensitive: options.caseSensitive) else {
                return true
            }
            var late = false
            // `reportProgress` calls the block with no match during a long
            // match attempt, which is the only place to stop such an attempt.
            // On Linux, Foundation declares this block as escaping. It does
            // not escape: `enumerateMatches` calls it only before it returns.
            withoutActuallyEscaping(body) { body in
                regex.enumerateMatches(in: line, options: deadline == nil ? [] : [.reportProgress],
                                       range: NSRange(lower..<line.endIndex, in: line)) { match, flags, stop in
                    if let deadline, flags.contains(.progress) || match == nil {
                        if TerminalEventTime.now().uptimeNanoseconds >= deadline {
                            late = true
                            stop.pointee = true
                        }
                        return
                    }
                    if isLate() {
                        late = true
                        stop.pointee = true
                        return
                    }
                    // A match without a valid range in the line, or that
                    // overlaps the match before it, has no place in the line.
                    guard let match, match.range.length > 0, let found = line.scalarRange(for: match.range),
                          found.lowerBound >= lower,
                          !options.wholeWord || self.isWholeWord(found, in: line) else {
                        return
                    }
                    if !body(found, offsets(of: found)) {
                        stop.pointee = true
                    }
                }
            }
            return !late
        }
        while let found = nextMatch(of: term, in: line, from: lower, options: options) {
            if isLate() {
                return false
            }
            if !body(found, offsets(of: found)) {
                return true
            }
        }
        return true
    }

    /// For one buffer row, the column of each UTF-16 offset in its text.
    /// This holds the results of `cellBoundary` for all offsets.
    private struct ColumnTable {
        var start: [Int] = [0]
        var end: [Int] = [0]
        var lastColumn = 0

        func startColumn (_ offset: Int) -> Int {
            offset < start.count ? start[max(offset, 0)] : lastColumn
        }

        func endColumn (_ offset: Int) -> Int {
            offset < end.count ? end[max(offset, 0)] : lastColumn
        }
    }

    private func columnTable (row: Int) -> ColumnTable {
        var table = ColumnTable()
        let buffer = terminal.displayBuffer
        guard row >= 0 && row < buffer.lines.count else {
            return table
        }
        let line = buffer.lines[row]
        table.start.reserveCapacity(line.count + 1)
        table.end.reserveCapacity(line.count + 1)
        var column = 0
        while column < line.count {
            let cell = line.packedView(at: column)
            let width = max(1, Int(cell.width))
            let count = cell.getText().utf16.count
            if count > 0 {
                // An offset in the middle of a cell's text.
                for _ in 1..<count {
                    table.start.append(column)
                    table.end.append(column + width)
                }
                table.start.append(column + width)
                table.end.append(column + width)
            }
            column += width
        }
        table.lastColumn = column
        return table
    }

    func findNextWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?,
                                previousSelection: SearchSelection?, anchor: SearchAnchor? = nil) -> SearchHit? {
        if term.isEmpty {
            return nil
        }
        findDeadline = findDeadline(for: searchOptions)
        defer { findDeadline = nil }

        lineCache.initLinesCache()

        let rows = terminal.displayBuffer.lines.count
        let pattern = SearchPattern(term: term, options: searchOptions ?? SearchOptions())
        let continuing = pattern.hasSameTerm(as: cachedSearchTerm)
        let start = continuing ? previousSelection?.end : previousSelection?.start
        guard let start, (0..<rows).contains(start.row) else {
            return firstMatch(of: term, in: 0..<rows, options: searchOptions)
        }
        var position = SearchPosition(startCol: start.col, startRow: start.row)
        let resume = validatedHit(anchor, term: term, options: searchOptions)
        if let match = findInLine(term: term, searchPosition: &position, searchOptions: searchOptions,
                                  mode: resume == nil ? .atSelection : .next, adjustment: -(resume?.endInset ?? 0)) {
            return match
        }
        // The rest of the logical line was searched above. Include its
        // beginning exactly once after wrapping around the buffer.
        let next = position.startRow + 1
        return firstMatch(of: term, in: next..<rows, options: searchOptions)
            ?? firstMatch(of: term, in: 0..<next, options: searchOptions)
    }

    private func firstMatch (of term: String, in rows: Range<Int>, options: SearchOptions?) -> SearchHit? {
        let buffer = terminal.displayBuffer
        for row in rows where row == 0 || !buffer.lines[row].isWrapped {
            if findIsLate() { return nil }
            var position = SearchPosition(startCol: 0, startRow: row)
            if let match = findInLine(term: term, searchPosition: &position, searchOptions: options) {
                return match
            }
        }
        return nil
    }

    func findPreviousWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?,
                                    previousSelection: SearchSelection?, anchor: SearchAnchor? = nil) -> SearchHit? {
        if term.isEmpty {
            return nil
        }
        findDeadline = findDeadline(for: searchOptions)
        defer { findDeadline = nil }

        lineCache.initLinesCache()

        let rows = terminal.displayBuffer.lines.count
        guard let selection = previousSelection else {
            return lastMatch(of: term, in: 0..<rows, options: searchOptions)
        }

        var position = SearchPosition(startCol: selection.start.col, startRow: selection.start.row)
        let pattern = SearchPattern(term: term, options: searchOptions ?? SearchOptions())
        if !pattern.hasSameTerm(as: cachedSearchTerm) {
            if let match = findInLine(term: term, searchPosition: &position, searchOptions: searchOptions,
                                      mode: .atSelection) {
                return match
            }
            position = SearchPosition(startCol: selection.end.col, startRow: selection.end.row)
        }

        let resume = validatedHit(anchor, term: term, options: searchOptions)
        if let match = findInLine(term: term, searchPosition: &position, searchOptions: searchOptions,
                                  mode: .previous, adjustment: resume?.startInset ?? 0) {
            return match
        }
        // Search earlier lines first, then wrap back through the entire
        // starting line, even if the selection began on its last row.
        let origin = min(max(0, position.startRow), rows)
        return lastMatch(of: term, in: 0..<origin, options: searchOptions)
            ?? lastMatch(of: term, in: origin..<rows, options: searchOptions)
    }

    private func validatedHit (_ anchor: SearchAnchor?, term: String, options: SearchOptions?) -> SearchHit? {
        guard let anchor else { return nil }
        let hit = anchor.hit
        guard anchor.needsValidation else { return hit }
        func candidate(at inset: Int) -> SearchHit? {
            var position = SearchPosition(startCol: hit.result.col, startRow: hit.result.row)
            return findInLine(term: term, searchPosition: &position, searchOptions: options,
                              mode: .atSelection, adjustment: inset)
        }
        let current = candidate(at: hit.startInset)
        if let current, current.isSameOccurrence(as: hit) { return current }
        // If output replaced the old occurrence, the counter falls back
        // to the first match starting here. Resume inside these cells only
        // if that replacement covers the same selection.
        guard let first = hit.startInset == 0 ? current : candidate(at: 0),
              first.result.start == hit.result.start, first.result.size == hit.result.size else { return nil }
        return first
    }

    private func lastMatch (of term: String, in rows: Range<Int>, options: SearchOptions?) -> SearchHit? {
        var end = rows.upperBound
        while end > rows.lowerBound && !findIsLate() {
            var position = SearchPosition(startCol: terminal.cols, startRow: end - 1)
            if let match = findInLine(term: term, searchPosition: &position,
                                      searchOptions: options, mode: .previous) {
                return match
            }
            // findInLine moves the position to the first row of that logical line.
            end = position.startRow
        }
        return nil
    }

    /// Whether the match at `range` stands alone: the scalars beside it,
    /// if any, are non-word characters.
    private func isWholeWord (_ range: Range<String.Index>, in line: String) -> Bool {
        // A regex match can start inside a Character: U+0600 joins the letter
        // after it. Then no Character ends before the match, so step by scalar.
        let scalars = line.unicodeScalars
        let before: Unicode.Scalar = range.lowerBound > scalars.startIndex
            ? scalars[scalars.index(before: range.lowerBound)]
            : " "
        let after: Unicode.Scalar = range.upperBound < scalars.endIndex
            ? scalars[range.upperBound]
            : " "
        return nonWordScalars.contains(before) && nonWordScalars.contains(after)
    }

    /// The compiled pattern, kept for the next row and the next search.
    private func regex (for pattern: String, caseSensitive: Bool) -> NSRegularExpression? {
        if let compiledRegex, compiledRegex.caseSensitive == caseSensitive,
           compiledRegex.pattern.utf8.elementsEqual(pattern.utf8) {
            return compiledRegex.regex
        }
        let regex = try? NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
        compiledRegex = (pattern, caseSensitive, regex)
        return regex
    }

    private enum LineSearch {
        case next, atSelection, previous
    }

    private func findInLine (term: String, searchPosition: inout SearchPosition, searchOptions: SearchOptions? = nil,
                             mode: LineSearch = .next, adjustment: Int = 0) -> SearchHit? {
#if DEBUG
        testingRowVisits &+= 1
#endif
        let buffer = terminal.displayBuffer

        guard searchPosition.startRow >= 0 && searchPosition.startRow < buffer.lines.count,
              !findIsLate() else {
            return nil
        }

        // Row zero may be a continuation whose previous row left scrollback.
        while searchPosition.startRow > 0 && buffer.lines[searchPosition.startRow].isWrapped {
#if DEBUG
            testingRowVisits &+= 1
#endif
            searchPosition.startRow -= 1
            searchPosition.startCol += terminal.cols
        }
        let row = searchPosition.startRow
        let col = searchPosition.startCol

        let cacheEntry = logicalLine(at: row)
        let stringLine = cacheEntry.lineAsString
        let offsets = cacheEntry.lineOffsets
        let offset = bufferColsToStringOffset(startRow: row, cols: col, offsets: offsets) + adjustment
        let options = searchOptions ?? SearchOptions()
        // A cell boundary can be inside a Character when the terminal moved
        // the cursor between two scalars. Rounding would skip the next cell.
        let offsetIndex = String.Index(utf16Offset: min(max(0, offset), stringLine.utf16.count), in: stringLine)
        guard let found = match(of: term, in: stringLine, at: offsetIndex, options: options, mode: mode) else {
            return nil
        }
        let start = stringLine.textInputUTF16Offset(of: found.lowerBound)
        let end = stringLine.textInputUTF16Offset(of: found.upperBound)
        return hit(term: options.regex ? String(stringLine[found]) : term, at: start..<end, row: row, offsets: offsets)
    }

    /// The text of the logical line that starts at `row`, from the cache.
    private func logicalLine (at row: Int) -> LineCacheEntry {
        if let cached = lineCache.getLineFromCache(row: row) {
            return cached
        }
        let translated = lineCache.translateBufferLineToStringWithWrap(lineIndex: row, trimRight: true)
        lineCache.setLineInCache(row: row, entry: translated)
        return translated
    }

    /// Use the same nonoverlapping matches as the count and highlights.
    /// Reading "aa" backwards in "aaaaa" would select columns 3 and 1
    /// instead of the counted matches at 2 and 0.
    private func match (of term: String, in line: String, at index: String.Index, options: SearchOptions,
                        mode: LineSearch) -> Range<String.Index>? {
        // A repeat can start at the end of a known match. A changed query
        // or selection can land inside one, so use the line's match boundaries.
        if mode == .next || (mode == .atSelection && index == line.startIndex) {
            return nextMatch(of: term, in: line, from: index, options: options)
        }
        var candidate: Range<String.Index>?
        let finished = forEachMatch(of: term, in: line, options: options, deadline: findDeadline) { found, _ in
            if mode == .atSelection {
                guard found.lowerBound >= index else { return true }
                candidate = found
                return false
            }
            guard found.upperBound <= index else { return false }
            candidate = found
            return true
        }
        return finished ? candidate : nil
    }

    private func nextMatch (of term: String, in line: String, from index: String.Index,
                            options: SearchOptions) -> Range<String.Index>? {
        if options.regex {
            guard let regex = regex(for: term, caseSensitive: options.caseSensitive) else {
                return nil
            }
            let range = index..<line.endIndex
            // The search starts in the middle of the line. These options
            // let `^`, `$`, `\b` and lookarounds see the text outside the
            // range, so the start position is not taken as a line start.
            // `reportProgress` calls the block with no match during a long
            // match attempt, so that a find past its time limit can stop.
            let bounds: NSRegularExpression.MatchingOptions = findDeadline == nil
                ? [.withoutAnchoringBounds, .withTransparentBounds]
                : [.withoutAnchoringBounds, .withTransparentBounds, .reportProgress]
            let accepted = { (match: NSTextCheckingResult) -> Range<String.Index>? in
                guard match.range.length > 0, let range = line.scalarRange(for: match.range),
                      !options.wholeWord || self.isWholeWord(range, in: line) else {
                    return nil
                }
                return range
            }
            var found: Range<String.Index>?
            regex.enumerateMatches(in: line, options: bounds, range: NSRange(range, in: line)) { match, _, stop in
                guard let match else {
                    if self.findIsLate() {
                        found = nil
                        stop.pointee = true
                    }
                    return
                }
                if let range = accepted(match) {
                    found = range
                    stop.pointee = true
                }
            }
            return found
        }
        let compareOptions: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        var lower = index
        while lower < line.endIndex, let match = line.range(of: term, options: compareOptions, range: lower..<line.endIndex) {
            if !options.wholeWord || isWholeWord(match, in: line) {
                return match
            }
            lower = line.index(after: match.lowerBound)
        }
        return nil
    }

    /// Map a matched UTF-16 range back to the cells of the logical line.
    private func hit (term matchTerm: String, at range: Range<Int>, row: Int, offsets: [Int]) -> SearchHit {
        var startRowOffset = 0
        while startRowOffset < offsets.count - 1 && range.lowerBound >= offsets[startRowOffset + 1] {
            startRowOffset += 1
        }

        var endRowOffset = startRowOffset
        while endRowOffset < offsets.count - 1 && range.upperBound > offsets[endRowOffset + 1] {
            endRowOffset += 1
        }

        let startColOffset = range.lowerBound - offsets[startRowOffset]
        let endColOffset = range.upperBound - offsets[endRowOffset]
        let start = cellBoundary(
            row: row + startRowOffset, offset: startColOffset, roundUp: false)
        let end = cellBoundary(
            row: row + endRowOffset, offset: endColOffset, roundUp: true)
        let size = end.column - start.column + terminal.cols * (endRowOffset - startRowOffset)

        let result = SearchResult(term: matchTerm, col: start.column, row: row + startRowOffset, size: size)
        return SearchHit(result: result, startInset: start.inset, endInset: end.inset)
    }

    private func cellBoundary (row: Int, offset: Int, roundUp: Bool) -> (column: Int, inset: Int) {
        let buffer = terminal.displayBuffer
        guard row >= 0 && row < buffer.lines.count, offset > 0 else { return (0, 0) }

        let line = buffer.lines[row]
        var stringOffset = 0
        var column = 0
        while column < line.count {
            let cell = line.packedView(at: column)
            let width = max(1, Int(cell.width))
            let nextStringOffset = stringOffset + cell.getText().utf16.count
            if offset < nextStringOffset {
                return roundUp ? (column + width, nextStringOffset - offset) : (column, offset - stringOffset)
            }
            if offset == nextStringOffset {
                return (column + width, 0)
            }
            stringOffset = nextStringOffset
            column += width
        }
        return (column, 0)
    }

    private func bufferColsToStringOffset (startRow: Int, cols: Int, offsets: [Int]) -> Int {
        let width = max(terminal.cols, 1)
        let row = min(max(0, cols / width), offsets.count - 1)
        let limit = min(cols - row * width, width)
        let line = terminal.displayBuffer.lines[startRow + row]
        var offset = offsets[row]
        var column = 0
        while column < min(limit, line.count) {
            let cell = line.packedView(at: column)
            offset += cell.getText().utf16.count
            column += max(1, Int(cell.width))
        }
        return offset
    }
}

private struct SearchPosition {
    var startCol: Int
    var startRow: Int
}

#endif // !SWIFTTERM_EMBEDDED
