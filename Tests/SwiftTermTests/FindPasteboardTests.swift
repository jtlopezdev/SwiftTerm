#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import SwiftTerm
import Testing

@MainActor
struct FindPasteboardTests {
    @Test func aHostCanShareFindBetweenJustItsOwnTerminals() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let frame = NSRect(x: 0, y: 0, width: 480, height: 160)
        let source = TerminalView(frame: frame)
        let destination = TerminalView(frame: frame)
        #expect(source.findPasteboard.name == .find)
        source.findPasteboard = board
        destination.findPasteboard = board
        source.feed(text: "needle")
        destination.feed(text: "find the needle")
        source.setSelectionRange(start: Position(col: 0, row: 0), end: Position(col: 6, row: 0))
        try #require(source.getSelection() == "needle")

        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.setSearchString.rawValue
        source.performTextFinderAction(item)
        try #require(board.string(forType: .string) == "needle")
        item.tag = NSTextFinder.Action.nextMatch.rawValue
        destination.performTextFinderAction(item)
        #expect(destination.getSelection() == "needle")
        #expect(destination.accessibilitySelectedTextRange() == NSRange(location: 9, length: 6))
    }
}
#endif
