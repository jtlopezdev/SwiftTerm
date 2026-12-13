//
//  SearchService.swift
//  SwiftTerm
//
//  Ported and adapted from the xterm.js search addon infrastructure.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

/// Who made a "highlight all matches" pattern active.
enum SearchHighlightOwner {
    /// The host application, through the public find functions.
    case host
    /// The view's built-in find bar.
    case findBar
}

/// Search state is guarded by `terminal.terminalLock`; callers must hold it.
final class SearchService {
    private enum Constants {
        static let defaultHighlightLimit = 1000
    }

    private let terminal: Terminal
    private let state = SearchState()
    private let lineCache: SearchLineCache
    private let engine: SearchEngine
    private var lastSelection: SearchSelection?

    private var anchor: SearchAnchor?
    var lastResult: SearchResult? {
        guard let anchor, !anchor.needsValidation else { return nil }
        return anchor.hit.result
    }
    /// Goes up whenever the buffer's content or size may have changed, so a
    /// caller can tell that a count it took earlier is out of date. The
    /// frame path compares it when a visible match can depend on rows that
    /// are not visible.
    private(set) var generation = 0
    /// The matches of the last count, kept until the content changes: going
    /// from one match to the next then costs no further pass over the buffer.
    private var countedMatches: (term: String, options: SearchOptions, limit: Int, results: [SearchHit])?
    /// The highlight pattern of each owner. A find sets only its owner's
    /// pattern, so the find bar does not remove the highlights of the host.
    private var highlightPatterns: [SearchHighlightOwner: (term: String, options: SearchOptions)] = [:]
#if DEBUG
    var testingSearchRowVisits: Int { engine.testingRowVisits }
    var testingVisibleRowsTranslated: Int { engine.testingVisibleRowsTranslated }
#endif

    /// The pattern that "highlight all matches" paints: the find bar's
    /// pattern while it has one, or else the host's. `invalidate()` keeps
    /// it. `reset()` and `clearHighlightPattern()` remove it.
    var activePattern: (term: String, options: SearchOptions)? {
        highlightPatterns[.findBar] ?? highlightPatterns[.host]
    }

    /// Removes the highlight pattern of `owner`, or of all owners for nil.
    /// The find state stays, so the next `findNext` continues from the
    /// current match.
    func clearHighlightPattern (owner: SearchHighlightOwner? = nil) {
        if let owner {
            highlightPatterns[owner] = nil
        } else {
            highlightPatterns.removeAll()
        }
    }

    /// See `SearchEngine.findTimeLimit`.
    var findTimeLimit: UInt64 {
        get { engine.findTimeLimit }
        set { engine.findTimeLimit = newValue }
    }

    /// See `SearchEngine.visibleMatchTimeLimit`.
    var visibleMatchTimeLimit: UInt64 {
        get { engine.visibleMatchTimeLimit }
        set { engine.visibleMatchTimeLimit = newValue }
    }

    /// The match columns of the rows `firstRow ..< firstRow + rowCount`, or
    /// nil for a search that used too much time. See
    /// `SearchEngine.visibleMatches` for the limits of this search.
    func visibleMatches (term: String, options: SearchOptions, firstRow: Int, rowCount: Int) -> [[Range<Int>]]? {
        engine.visibleMatches(term: term, searchOptions: options, firstRow: firstRow, rowCount: rowCount)
    }

    init (terminal: Terminal) {
        self.terminal = terminal
        let cache = SearchLineCache(terminal: terminal)
        self.lineCache = cache
        self.engine = SearchEngine(terminal: terminal, lineCache: cache)
    }

    /**
     * Invalidates the current search snapshot due to content or size changes.
     * The cache should be invalidated when either the content of the buffer or the buffer dimensions change
     * because the snapshot has direct mappings to buffer line and locations.
    */
    func invalidate () {
        lineCache.invalidate()
        generation &+= 1
        countedMatches = nil
        anchor = anchor.map { SearchAnchor(hit: $0.hit, needsValidation: true, revision: $0.revision) }
        lastSelection = nil
    }

    /// - Parameter keepingHostHighlights: true removes only the find bar's
    ///   highlight pattern.
    func reset (keepingHostHighlights: Bool = false) {
        clearHighlightPattern(owner: keepingHostHighlights ? .findBar : nil)
        lineCache.invalidate()
        generation &+= 1
        countedMatches = nil
        state.reset()
        anchor = nil
        lastSelection = nil
    }

    func updateLastSelection (_ selection: SearchSelection?, revision: UInt64? = nil) {
        lastSelection = selection
        guard let previous = anchor, let selection,
              previous.revision == nil || previous.revision == revision else {
            anchor = nil
            return
        }
        // In-place scrolling translates the selected rows without changing
        // the selection revision. A new user selection has a new revision.
        let hit = previous.revision == nil ? previous.hit : previous.hit.moved(to: selection.start.row)
        guard self.selection(for: hit.result) == selection else {
            anchor = nil
            return
        }
        anchor = SearchAnchor(hit: hit, needsValidation: previous.needsValidation, revision: revision)
    }

    /// - Parameter highlights: the owner whose highlight pattern becomes
    ///   this term. Nil changes no highlight pattern.
    @discardableResult
    func findNext (term: String, options: SearchOptions = SearchOptions(),
                   highlights: SearchHighlightOwner? = .host) -> SearchResult? {
        find(term: term, options: options, highlights: highlights, forward: true)
    }

    @discardableResult
    func findPrevious (term: String, options: SearchOptions = SearchOptions(),
                       highlights: SearchHighlightOwner? = .host) -> SearchResult? {
        find(term: term, options: options, highlights: highlights, forward: false)
    }

    private func find (term: String, options: SearchOptions, highlights: SearchHighlightOwner?,
                       forward: Bool) -> SearchResult? {
        guard state.isValidSearchTerm(term) else {
            anchor = nil
            lastSelection = nil
            state.reset()
            if let highlights {
                highlightPatterns[highlights] = nil
            }
            return nil
        }

        if let highlights {
            highlightPatterns[highlights] = (term, options)
        }
        let previous = selectedAnchor(term: term, options: options)
        let hit = forward
            ? engine.findNextWithSelection(term: term, searchOptions: options,
                                           cachedSearchTerm: state.cachedSearchTerm, previousSelection: lastSelection,
                                           anchor: previous)
            : engine.findPreviousWithSelection(term: term, searchOptions: options,
                                               cachedSearchTerm: state.cachedSearchTerm, previousSelection: lastSelection,
                                               anchor: previous)
        state.lastSearchOptions = options
        state.cachedSearchTerm = term

        anchor = hit.map { SearchAnchor(hit: $0, needsValidation: false, revision: nil) }
        lastSelection = lastResult.map { selection(for: $0) }
        return lastResult
    }

    private func selectedAnchor (term: String, options: SearchOptions) -> SearchAnchor? {
        guard lastSelection != nil, state.cachedSearchTerm == term, !state.didOptionsChange(options) else { return nil }
        return anchor
    }

    func findAll (term: String, options: SearchOptions = SearchOptions(), limit: Int = Constants.defaultHighlightLimit) -> [SearchResult] {
        guard state.isValidSearchTerm(term) else {
            return []
        }

        return engine.findAll(term: term, searchOptions: options, limit: limit).map(\.result)
    }

    /// Counts the matches for `term`, up to `limit`, and locates the match
    /// that starts at `current` among them.
    /// - Returns: `index` is the 1-based position of that match, or 0 when
    ///   `current` is nil or is not one of the first `limit` matches.
    ///   `capped` is true when there are more than `limit` matches.
    func matchSummary (term: String, options: SearchOptions, limit: Int, current: Position?) -> (index: Int, total: Int, capped: Bool) {
        guard state.isValidSearchTerm(term), limit > 0 else {
            return (0, 0, false)
        }
        let results: [SearchHit]
        if let countedMatches, countedMatches.term == term, countedMatches.options == options, countedMatches.limit == limit {
            results = countedMatches.results
        } else {
            // One more than the limit tells "exactly the limit" from "more".
            let probeCount = limit == .max ? limit : limit + 1
            results = engine.findAll(term: term, searchOptions: options, limit: probeCount)
            countedMatches = (term, options, limit, results)
        }
        let total = min(results.count, limit)
        let capped = results.count > limit
        guard let current else { return (0, total, capped) }
        let counted = results.prefix(total)
        if current == lastSelection?.start, let selected = selectedAnchor(term: term, options: options) {
            if let index = counted.firstIndex(of: selected.hit) { return (index + 1, total, capped) }
            // If the first uncounted hit still belongs to this cell,
            // the exact occurrence may be beyond the limit.
            let sameCell = capped && results[total].result.row == current.row && results[total].result.col == current.col
            if !selected.needsValidation || sameCell { return (0, total, capped) }
        }
        let found = counted.firstIndex { $0.result.row == current.row && $0.result.col == current.col }
        return (found.map { $0 + 1 } ?? 0, total, capped)
    }

    func selectionRange (for result: SearchResult) -> (start: Position, end: Position) {
        let start = Position(col: result.col, row: result.row)
        let end = advancePosition(from: start, by: max(result.size, 0))
        return (start, end)
    }

    private func selection (for result: SearchResult) -> SearchSelection {
        let range = selectionRange(for: result)
        return SearchSelection(start: range.start, end: range.end)
    }

    private func advancePosition (from position: Position, by cells: Int) -> Position {
        guard cells > 0 else {
            return position
        }
        let cols = max(terminal.cols, 1)
        // Keep the exclusive end on the last matched row. Column zero of
        // the next row would also select the intervening hard line break.
        let lastCell = position.col + cells - 1
        return Position(col: lastCell % cols + 1, row: position.row + lastCell / cols)
    }
}

#endif // !SWIFTTERM_EMBEDDED
