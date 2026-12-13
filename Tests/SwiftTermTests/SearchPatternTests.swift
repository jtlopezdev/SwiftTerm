import Testing

@testable import SwiftTerm

struct SearchPatternTests {
    @Test func changedRegexUsesItsOwnMatchesAndCount() {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: 32, rows: 2)
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        terminal.feed(text: composed + " " + decomposed + " " + decomposed)
        let service = SearchService(terminal: terminal)
        let regex = SearchOptions(regex: true)
        terminal.terminalLock.withLock {
            #expect(service.findAll(term: composed, options: regex).map(\.col) == [0])
            #expect(service.matchSummary(term: composed, options: regex, limit: 10, current: nil).total == 1)
            let fresh = SearchService(terminal: terminal)
            #expect(fresh.findAll(term: decomposed, options: regex).map(\.col) == [2, 4])
            #expect(service.findAll(term: decomposed, options: regex).map(\.col) == [2, 4])
            #expect(service.matchSummary(term: decomposed, options: regex, limit: 10, current: nil).total == 2)
            #expect(service.findAll(term: composed).map(\.col) == [0, 2, 4])
        }
    }

    @Test(arguments: [true, false])
    func aDifferentExpressionStartsAtTheCurrentSelection(forward: Bool) {
        let (terminal, _) = TerminalTestHarness.makeTerminal()
        let service = SearchService(terminal: terminal)
        let regex = SearchOptions(regex: true)
        terminal.feed(text: "Z e\u{301} \u{e9}")
        terminal.terminalLock.withLock {
            #expect(service.findNext(term: "Z|\u{e9}", options: regex)?.col == 0)
            let pattern = "Z|e\u{301}"
            let first = forward ? service.findNext(term: pattern, options: regex)
                : service.findPrevious(term: pattern, options: regex)
            #expect(first?.col == 0)
            #expect(service.findNext(term: pattern, options: regex)?.col == 2)
        }
    }
}
