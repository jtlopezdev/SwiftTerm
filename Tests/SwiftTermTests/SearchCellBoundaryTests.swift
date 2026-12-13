import Testing

@testable import SwiftTerm

struct SearchCellBoundaryTests {
    @Test func appendingAMarkPreservesTheSelectedOccurrenceAndUpdatesItsEnd() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        terminal.feed(text: "e\u{301}")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: ".", options: options)?.term == "e")
            #expect(service.findNext(term: ".", options: options)?.term == "\u{301}")
            service.invalidate()
        }
        terminal.feed(text: "\u{302}x")
        terminal.terminalLock.withLock {
            let start = Position(col: 0, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 1, row: 0)))
            for limit in 1...4 {
                let index = service.matchSummary(term: ".", options: options, limit: limit, current: start).index
                #expect(index == (limit == 1 ? 0 : 2))
            }
            #expect(service.findNext(term: ".", options: options)?.term == "\u{302}")
            #expect(service.findPrevious(term: ".", options: options)?.term == "\u{301}")
        }
    }

    @Test func aChangedLookbehindSplitsOneMatchIntoTwoInsideTheSelection() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        let term = #"(?<=A)e\p{M}|e|\p{M}|z"#
        terminal.feed(text: "Ae\u{301}z")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: term, options: options)?.term == "e\u{301}")
            service.invalidate()
        }
        terminal.feed(text: "\rB")
        terminal.terminalLock.withLock {
            let start = Position(col: 1, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 2, row: 0)))
            for limit in 1...3 {
                #expect(service.matchSummary(term: term, options: options, limit: limit, current: start).index == 1)
            }
            #expect(service.findNext(term: term, options: options)?.term == "\u{301}")
            #expect(service.matchSummary(term: term, options: options, limit: 3, current: start).index == 2)
            #expect(service.findPrevious(term: term, options: options)?.term == "e")
        }
    }

    @Test func aValidThirdMatchInTheSameCellStaysBeyondTheCapAfterOutput() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        terminal.feed(text: "e\u{301}\u{301}")
        terminal.terminalLock.withLock {
            for _ in 1...3 { #expect(service.findNext(term: ".", options: options)?.col == 0) }
            service.invalidate()
        }
        terminal.feed(text: "x")
        terminal.terminalLock.withLock {
            let start = Position(col: 0, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 1, row: 0)))
            for limit in 1...3 {
                let index = service.matchSummary(term: ".", options: options, limit: limit, current: start).index
                #expect(index == (limit == 3 ? 3 : 0))
            }
            #expect(service.findNext(term: ".", options: options)?.term == "x")
        }
    }

    @Test func aChangedLookbehindRecountsTheSameCellAtAnyLimit() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        let term = #"(?<=A)e|e\p{M}|z"#
        terminal.feed(text: "Ae\u{301}z")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: term, options: options)?.term == "e")
            service.invalidate()
        }
        terminal.feed(text: "\rB")
        terminal.terminalLock.withLock {
            let start = Position(col: 1, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 2, row: 0)))
            for limit in 1...2 {
                #expect(service.matchSummary(term: term, options: options, limit: limit, current: start).index == 1)
            }
        }
    }

    @Test func aCappedCountSurvivesCombiningTextBeforeTheSelection() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        terminal.feed(text: "Axz")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "x|z", options: options)?.col == 1)
            service.invalidate()
        }
        terminal.feed(text: "\rA\u{301}")
        terminal.terminalLock.withLock {
            let start = Position(col: 1, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 2, row: 0)))
            let summary = service.matchSummary(term: "x|z", options: options, limit: 1, current: start)
            #expect(summary.index == 1 && summary.capped)
        }
    }

    @Test func anUnlimitedCountIncludesTheCurrentMatch() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "xx")
        terminal.terminalLock.withLock {
            let summary = service.matchSummary(term: "x", options: .init(), limit: .max,
                                               current: Position(col: 1, row: 0))
            #expect(summary.index == 2 && summary.total == 2 && !summary.capped)
        }
    }

    @Test func aChangedCellDoesNotReuseItsOldTextOffset() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        terminal.feed(text: "e\u{301}x")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: ".", options: options)?.term == "e")
            #expect(service.findNext(term: ".", options: options)?.term == "\u{301}")
            service.invalidate()
        }
        terminal.feed(text: "\rAB")
        terminal.terminalLock.withLock {
            let start = Position(col: 0, row: 0)
            service.updateLastSelection(SearchSelection(start: start, end: Position(col: 1, row: 0)))
            #expect(service.matchSummary(term: ".", options: options, limit: 10, current: start).index == 1)
            #expect(service.findNext(term: ".", options: options)?.term == "B")
        }
    }

    @Test func evenIdenticalMatchesWithinOneCellCanBeCountedAndRevisited() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        let term = #"\p{M}"#
        terminal.feed(text: "e\u{301}\u{301}")
        terminal.terminalLock.withLock {
            let accent = SearchResult(term: "\u{301}", col: 0, row: 0, size: 1)
            #expect(service.findAll(term: term, options: options) == [accent, accent])
            for (forward, index) in [(true, 1), (true, 2), (false, 1), (false, 2)] {
                let selected = forward ? service.findNext(term: term, options: options)
                    : service.findPrevious(term: term, options: options)
                #expect(selected == accent)
                let current = Position(col: 0, row: 0)
                #expect(service.matchSummary(term: term, options: options, limit: 10, current: current).index == index)
            }
        }
    }

    @Test(arguments: [
        (".", ["e", "\u{301}", "x"]),
        (#"e|\p{M}x|x"#, ["e", "\u{301}x"]),
        (#"\p{M}|x"#, ["\u{301}", "x"]),
    ])
    func consecutiveRegexMatchesInOneCellKeepTheirOwnIndexes(pattern: String, expected: [String]) throws {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 16, rows: 2)
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(regex: true)
        terminal.feed(text: "e\u{301}x")
        try terminal.terminalLock.withLock {
            let matches = service.findAll(term: pattern, options: options)
            try #require(matches.map(\.term) == expected)
            for forward in [true, false] {
                service.reset()
                let order = forward ? Array(matches.indices) : Array(matches.indices.reversed())
                for index in order + order {
                    let selected = forward ? service.findNext(term: pattern, options: options)
                        : service.findPrevious(term: pattern, options: options)
                    #expect(selected == matches[index])
                    let current = selected.map { Position(col: $0.col, row: $0.row) }
                    let summary = service.matchSummary(term: pattern, options: options, limit: 10, current: current)
                    #expect(summary.index == index + 1)
                    #expect(summary.total == expected.count)
                    let capped = service.matchSummary(term: pattern, options: options, limit: 1, current: current)
                    #expect(capped.capped && capped.index == (index == 0 ? 1 : 0))
                }
            }
        }
    }
}
