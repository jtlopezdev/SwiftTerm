import Testing

@testable import SwiftTerm

struct SearchNavigationTests {
    @Test func newOutputDoesNotTrapFindOnTheCurrentMatch() {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "aa aa")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "aa")?.col == 0)
        }
        terminal.feed(text: " aa")
        terminal.terminalLock.withLock {
            service.invalidate()
            service.updateLastSelection(SearchSelection(start: Position(col: 0, row: 0),
                                                        end: Position(col: 2, row: 0)))
            #expect(service.findNext(term: "aa")?.col == 3)
        }
    }

    @Test(arguments: [true, false])
    func editingAQueryKeepsTheSelectionOnACountedMatch(forward: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "aaaaa")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "a")?.col == 0)
            #expect(service.findNext(term: "a")?.col == 1)
            let selected = forward ? service.findNext(term: "aa") : service.findPrevious(term: "aa")
            #expect(selected?.col == 2)
            #expect(service.findNext(term: "aa")?.col == 0)
        }
    }

    @Test(arguments: [true, false])
    func togglingCaseSensitivityUsesTheNewMatchBoundaries(forward: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "Aaaaa")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "aa", options: .init(caseSensitive: true))?.col == 1)
            let selected = forward ? service.findNext(term: "aa") : service.findPrevious(term: "aa")
            // The term is unchanged. Advance past the old match, wrapping
            // in the requested direction, as in the bar's options menu.
            #expect(selected?.col == (forward ? 0 : 2))
            #expect(service.findPrevious(term: "aa")?.col == (forward ? 2 : 0))
        }
    }

    @Test(arguments: [true, false])
    func anArbitrarySelectionCannotCreateAnOverlappingMatch(invalidated: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "aaaaa")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "aa")?.col == 0)
            if invalidated { service.invalidate() }
            service.updateLastSelection(SearchSelection(start: Position(col: 1, row: 0),
                                                        end: Position(col: 3, row: 0)))
            // Resume past the selection. With no counted match starting
            // at or beyond column 3, Find Next must wrap to column zero.
            #expect(service.findNext(term: "aa")?.col == 0)
        }
    }

    @Test func bothDirectionsIncludeTheOldestRetainedContinuation() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 2)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "01234567B1234567B")
        terminal.terminalLock.withLock {
            let rows = terminal.displayBuffer.lines
            #expect(rows.count == 2 && rows[0].isWrapped && rows[1].isWrapped)
            let expected = [0, 1].map { SearchResult(term: "B", col: 0, row: $0, size: 1) }
            #expect(service.findAll(term: "B") == expected)
            #expect(service.findNext(term: "B") == expected.first)
            #expect(service.findNext(term: "B") == expected.last)
            #expect(service.findNext(term: "B") == expected.first)
            #expect(service.findPrevious(term: "B") == expected.last)
        }
    }

    @Test(arguments: ["\r\naaaaa", "01234567aaaaa"])
    func previousSelectsOnlyCountedMatches(_ text: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 2)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: text)
        terminal.terminalLock.withLock {
            let matches = service.findAll(term: "aa")
            #expect(matches == [0, 2].map { SearchResult(term: "aa", col: $0, row: 1, size: 2) })
            #expect(service.visibleMatches(term: "aa", options: .init(), firstRow: 0, rowCount: 2) == [[], [0..<4]])
            #expect(service.findNext(term: "aa") == matches.first)
            for (index, expected) in matches.enumerated().reversed() {
                let previous = service.findPrevious(term: "aa")
                #expect(previous == expected)
                let current = previous.map { Position(col: $0.col, row: $0.row) }
                let count = service.matchSummary(term: "aa", options: .init(), limit: 10, current: current)
                #expect(count.index == index + 1)
            }
        }
    }

    @Test(arguments: ["\r\nB B", "01234567B B", "0123456701234567B B"])
    func previousWrapsWithinTheLastLogicalLine(_ text: String) {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 2)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: text)
        terminal.terminalLock.withLock {
            let matches = service.findAll(term: "B")
            #expect(matches == [0, 2].map { SearchResult(term: "B", col: $0, row: 1, size: 1) })
            let highlights = service.visibleMatches(term: "B", options: .init(), firstRow: 0, rowCount: 2)
            #expect(highlights == [[], [0..<1, 2..<3]])
            #expect(service.findNext(term: "B") == matches.first)
            #expect(service.findPrevious(term: "B") == matches.last)
            #expect(service.findPrevious(term: "B") == matches.first)
            #expect(service.findNext(term: "B") == matches.last)
        }
    }

    @Test func previousSearchesEarlierRowsBeforeWrapping() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 3)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "B\r\n01234567B B")
        terminal.terminalLock.withLock {
            let matches = service.findAll(term: "B")
            #expect(matches.count == 3)
            for expected in matches.reversed() + matches.reversed() {
                #expect(service.findPrevious(term: "B") == expected)
            }
        }
    }

    @Test func aReverseMissVisitsALongWrappedLineOnlyOnce() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 80, rows: 24, scrollback: 1000)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: String(repeating: "x", count: 80 * 500))
        terminal.terminalLock.withLock {
#if DEBUG
            let start = service.testingSearchRowVisits
#endif
            #expect(service.findPrevious(term: "missing") == nil)
#if DEBUG
            #expect(service.testingSearchRowVisits - start == terminal.displayBuffer.lines.count)
#endif
        }
    }

    @Test func aForwardMissWrapsToTheStartOfTheLineOnlyOnce() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 80, rows: 24, scrollback: 1000)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: String(repeating: "x", count: 80 * 500 - 1) + "B")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "B")?.row == 499)
#if DEBUG
            let start = service.testingSearchRowVisits
#endif
            #expect(service.findNext(term: "missing") == nil)
#if DEBUG
            #expect(service.testingSearchRowVisits - start <= terminal.displayBuffer.lines.count + 1)
#endif
        }
    }

    @Test func previousIncludesAContinuationAboveAnEmptyRow() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 8, rows: 4)
        let service = SearchService(terminal: terminal)
        terminal.feed(text: "01234567B B")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "B") == SearchResult(term: "B", col: 0, row: 1, size: 1))
            #expect(service.findPrevious(term: "B") == SearchResult(term: "B", col: 2, row: 1, size: 1))
        }
    }
}
