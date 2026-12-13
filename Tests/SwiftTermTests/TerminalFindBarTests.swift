#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@Suite("TerminalView find bar")
struct TerminalFindBarTests {
    final class FakeFindBar: NSView, TerminalFindBar {
        weak var findBarDelegate: TerminalFindBarDelegate?
        var searchText = ""
        var options = SearchOptions()
        var showsMatchCount = true
        var statuses: [TerminalFindStatus] = []
        var focused = 0

        func focusSearchField() {
            focused += 1
        }

        func setFindStatus(_ status: TerminalFindStatus) {
            statuses.append(status)
        }

        func type(_ text: String) {
            searchText = text
            findBarDelegate?.findBarSearchTextChanged(self)
        }
    }

    @MainActor
    private func wait(_ condition: () -> Bool, within seconds: TimeInterval = 3) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return condition()
    }

    /// A view with three "needle" lines parsed. It has a find pasteboard of
    /// its own, so the tests neither read nor change the user's.
    @MainActor
    private func makeView() throws -> TerminalView {
        let view = TerminalView(frame: CGRect(origin: .zero, size: .init(width: 640, height: 320)))
        view.findPasteboard = NSPasteboard.withUniqueName()
        view.feed(text: "needle one\r\nNeedle two\r\nhay\r\nneedle three")
        // The view parses a feed on its I/O thread.
        try #require(wait { view.visibleRowsText(3..<4) == ["needle three"] })
        return view
    }

    @MainActor
    private func showFind(_ view: TerminalView) {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        view.performTextFinderAction(item)
    }

    @MainActor
    private func makeView(with bar: FakeFindBar) throws -> TerminalView {
        let view = try makeView()
        view.findBarProvider = { bar }
        showFind(view)
        return view
    }

    @MainActor
    @Test(arguments: [-1, 0, 1])
    func wrappedMatchStopsAtItsLastCell(offset: Int) throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let columns = view.terminalDimensions.cols
        let needle = String(repeating: "a", count: 2 * columns + offset - 1) + "z"
        let line = needle + (offset == -1 ? "!" : "")
        view.feed(text: line + "\r\nnext")
        try #require(wait { (view.accessibilityValue() as? String)?.contains("next") == true })

        try #require(view.findNext(needle))
        #expect(view.getSelection() == needle)
        #expect(view.accessibilitySelectedText() == needle)
        #expect(view.accessibilitySelectedTextRange() == NSRange(location: 0, length: needle.utf16.count))
        let highlights = try selectedColumns(in: view)
        #expect(highlights == [0..<columns, 0..<(columns + min(0, offset)), offset > 0 ? 0..<1 : nil])
    }

    @MainActor
    private func selectedColumns(in view: TerminalView) throws -> [Range<Int>?] {
        let state = FrameViewState(view: view)
        _ = try #require(view.prepareFrame(viewState: state))
        var ranges: [Range<Int>?] = []
        view.withSnapshotForDrawing(viewState: state) { _, context in
            ranges = (0..<3).map { context.selection.columns(forRow: $0) }
        }
        return ranges
    }

    @MainActor
    @Test(arguments: [false, true])
    func extendingBeforeAMatchKeepsItsExactEnd(aroundPivot: Bool) throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let columns = view.terminalDimensions.cols
        let needle = String(repeating: "x", count: columns - 1)
        let after = String(repeating: "a", count: columns - 1) + "?"
        view.feed(text: "before\r\n" + needle + "!\r\n" + after)
        try #require(wait { view.visibleRowsText(2..<3) == [after] })
        try #require(view.findNext(needle))
        view.withTerminal { _ in
            if aroundPivot {
                view.selection.pivot = view.selection.end
                view.selection.pivotExtend(bufferPosition: view.selection.end)
                view.selection.pivotExtend(row: 2, col: columns - 1)
            } else {
                view.selection.shiftExtend(row: 0, col: 0)
                view.selection.dragExtend(bufferPosition: view.selection.start)
                view.selection.dragExtend(row: 2, col: columns - 1)
            }
        }
        #expect(view.getSelection() == "!\n" + after)
        #expect(view.accessibilitySelectedText() == "!\n" + after)
        let forwards = try selectedColumns(in: view)
        #expect(forwards == [nil, (columns - 1)..<columns, 0..<columns])

        view.withTerminal { _ in
            if aroundPivot {
                view.selection.pivotExtend(row: 0, col: 0)
            } else {
                view.selection.dragExtend(row: 0, col: 1)
            }
        }
        let text = (aroundPivot ? "before\n" : "efore\n") + needle
        #expect(view.getSelection() == text)
        #expect(view.accessibilitySelectedText() == text)
        let highlights = try selectedColumns(in: view)
        #expect(highlights[1] == 0..<(columns - 1))

        // The same final column reached by a pointer must include the '!'.
        if aroundPivot {
            view.setSelectionRange(start: Position(col: 0, row: 0),
                                   end: Position(col: columns - 1, row: 1))
        } else {
            view.withTerminal { _ in
                view.selection.shiftExtend(row: 2, col: 0)
                view.selection.dragExtend(row: 1, col: columns - 1)
            }
        }
        #expect(view.getSelection() == text + "!")
        #expect(view.accessibilitySelectedText() == text + "!")
        let changed = try selectedColumns(in: view)
        #expect(changed[1] == 0..<columns)
    }

    @MainActor
    @Test func matchMayEndAtTheFinalBufferCell() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let size = view.terminalDimensions
        let rows = size.rows
        let needle = String(repeating: "x", count: size.cols - 1) + "z"
        view.feed(text: String(repeating: "\r\n", count: rows - 1) + needle)
        try #require(wait { view.visibleRowsText((rows - 1)..<rows) == [needle] })
        try #require(view.findNext(needle))
        #expect(view.getSelection() == needle)
        #expect(view.accessibilitySelectedText() == needle)
    }

    @MainActor
    @Test(arguments: ["", "\r\n"])
    func adjacentFullRowsCanBeFoundInBothDirections(separator: String) throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let needle = String(repeating: "x", count: view.terminalDimensions.cols - 1) + "z"
        view.feed(text: needle + separator + needle + "\r\ndone")
        try #require(wait { view.visibleRowsText(2..<3) == ["done"] })
        for (forward, index) in [(true, 1), (true, 2), (true, 1), (false, 2), (false, 1)] {
            let found = forward ? view.findNext(needle) : view.findPrevious(needle)
            try #require(found)
            #expect(view.searchMatchSummary(needle).index == index)
            #expect(view.getSelection() == needle)
            #expect(view.accessibilitySelectedText() == needle)
        }
    }

    @MainActor
    @Test func aLongerPrefixDoesNotMoveTheMatchWithinASelectedCell() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let options = SearchOptions(regex: true)
        let cell = "e\u{301}"
        view.feed(text: "A" + cell + "x")
        try #require(wait { view.visibleRowsText(0..<1) == ["A" + cell + "x"] })
        for _ in 0..<3 { try #require(view.findNext(".", options: options)) }
        #expect(view.searchMatchSummary(".", options: options).index == 3)
        view.feed(text: "\rA\u{301}")
        try #require(wait { view.visibleRowsText(0..<1) == ["A\u{301}" + cell + "x"] })
        #expect(view.accessibilitySelectedText() == cell)
        #expect(view.searchMatchSummary(".", options: options).index == 4)
        try #require(view.findPrevious(".", options: options))
        #expect(view.searchMatchSummary(".", options: options).index == 3)
        #expect(view.accessibilitySelectedText() == cell)
    }

    @MainActor
    @Test func theSelectedMatchFollowsAnInPlaceScroll() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let options = SearchOptions(regex: true)
        let cell = "e\u{301}"
        view.feed(text: "\u{1b}[?1049h\u{1b}[3;1H" + cell + "x")
        try #require(wait { view.visibleRowsText(2..<3) == [cell + "x"] })
        for _ in 0..<2 { try #require(view.findNext(".", options: options)) }
        #expect(view.searchMatchSummary(".", options: options).index == 2)
        view.feed(text: "\u{1b}[2;5r\u{1b}[5;1H\r\n\u{1b}[1;5r")
        try #require(wait { view.visibleRowsText(1..<2) == [cell + "x"] })
        #expect(view.accessibilitySelectedText() == cell)
        #expect(view.searchMatchSummary(".", options: options).index == 2)
        try #require(view.findPrevious(".", options: options))
        #expect(view.searchMatchSummary(".", options: options).index == 1)
        #expect(view.accessibilitySelectedText() == cell)
    }

    @MainActor
    @Test func aNewSelectionAtTheSameColumnDoesNotInheritAnAccentMatch() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let options = SearchOptions(regex: true)
        let cell = "e\u{301}"
        view.feed(text: cell + "\r\n" + cell)
        try #require(wait { view.visibleRowsText(0..<2) == [cell, cell] })
        for _ in 0..<2 { try #require(view.findNext(".", options: options)) }
        #expect(view.searchMatchSummary(".", options: options).index == 2)
        view.setSelectionRange(start: Position(col: 0, row: 1), end: Position(col: 1, row: 1))
        #expect(view.accessibilitySelectedText() == cell)
        #expect(view.searchMatchSummary(".", options: options).index == 3)
    }

    @MainActor
    @Test func theCountFollowsTheActualSelectionWhenItMovesOrClears() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let options = SearchOptions(regex: true)
        view.feed(text: "e\u{301}x")
        try #require(wait { view.visibleRowsText(0..<1) == ["e\u{301}x"] })
        try #require(view.findNext(".", options: options) && view.findNext(".", options: options))
        #expect(view.searchMatchSummary(".", options: options).index == 2)
        view.setSelectionRange(start: Position(col: 1, row: 0), end: Position(col: 2, row: 0))
        #expect(view.accessibilitySelectedText() == "x")
        #expect(view.searchMatchSummary(".", options: options).index == 3)
        view.selectNone()
        #expect(view.searchMatchSummary(".", options: options).index == 0)
    }

    @MainActor
    @Test(arguments: [true, false])
    func unrelatedOutputPreservesTheExactPositionWithinACell(forward: Bool) throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let options = SearchOptions(regex: true)
        view.feed(text: "e\u{301}x")
        try #require(wait { view.visibleRowsText(0..<1) == ["e\u{301}x"] })
        try #require(view.findNext(".", options: options))
        if !forward { try #require(view.findNext(".", options: options)) }
        view.feed(text: "\r\nZ")
        try #require(wait { view.visibleRowsText(1..<2) == ["Z"] })
        #expect(view.accessibilitySelectedText() == "e\u{301}")
        let updated = view.searchMatchSummary(".", options: options)
        #expect(updated.total == 4 && updated.index == (forward ? 1 : 2))
        let capped = view.searchMatchSummary(".", options: options, limit: 1)
        #expect(capped.index == (forward ? 1 : 0))
        let next = view.find(".", options: options, forward: forward, countLimit: 10, highlights: .findBar)
        #expect(next.count?.index == (forward ? 2 : 1))
        #expect(view.accessibilitySelectedText() == "e\u{301}")
    }

    @MainActor
    @Test func partialCellMatchesKeepTheWholeCellSelectedAndAdvanceTheCount() throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 240))
        let cell = "e\u{301}"
        view.feed(text: cell + "x")
        try #require(wait { view.visibleRowsText(0..<1) == [cell + "x"] })
        for (forward, index) in [(true, 1), (true, 2), (true, 3), (false, 2), (false, 1)] {
            let result = view.find(".", options: SearchOptions(regex: true), forward: forward,
                                   countLimit: 10, highlights: .findBar)
            try #require(result.found)
            #expect(result.count?.total == 3)
            #expect(result.count?.index == index)
            let selected = index == 3 ? "x" : cell
            #expect(view.getSelection() == selected)
            #expect(view.accessibilitySelectedText() == selected)
        }
    }

    @MainActor
    @Test func theProvidedBarIsShownAndDrivesTheSearch() throws {
        let bar = FakeFindBar()
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        #expect(bar.superview === view)
        #expect(!bar.isHidden)
        #expect(bar.focused == 1)
        #expect(bar.findBarDelegate === view)
        #expect(bar.statuses.isEmpty)

        // The match is selected at once; the count follows when typing pauses.
        bar.type("needle")
        #expect(bar.statuses == [.found])
        #expect(view.getSelection() == "needle")
        #expect(view.findPasteboard.string(forType: .string) == "needle")
        try #require(wait { bar.statuses.last == .matches(current: 1, total: 3, capped: false) })

        // Going to another match reports its position immediately.
        bar.findBarDelegate?.findBar(bar, findNext: true)
        #expect(bar.statuses.last == .matches(current: 2, total: 3, capped: false))
        bar.findBarDelegate?.findBar(bar, findNext: false)
        #expect(bar.statuses.last == .matches(current: 1, total: 3, capped: false))

        bar.options = SearchOptions(caseSensitive: true)
        bar.findBarDelegate?.findBarOptionsChanged(bar)
        #expect(bar.statuses.last == .matches(current: 2, total: 2, capped: false))

        bar.type("no-such-word")
        #expect(bar.statuses.last == .notFound)
        bar.type("")
        #expect(bar.statuses.last == TerminalFindStatus.none)

        bar.findBarDelegate?.findBarClose(bar)
        #expect(bar.isHidden)
    }

    /// Counting reads the whole scrollback, so a bar that shows no count
    /// costs none.
    @MainActor
    @Test func aBarThatShowsNoCountIsNotCountedFor() throws {
        let bar = FakeFindBar()
        bar.showsMatchCount = false
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.type("needle")
        bar.findBarDelegate?.findBar(bar, findNext: true)
        _ = wait({ false }, within: TerminalView.findCountDelay * 3)
        #expect(bar.statuses == [.found, .found])
    }

    /// Typing and stepping both read the bar's options, also when the bar
    /// never said they changed.
    @MainActor
    @Test func optionsTheBarStartsWithApplyToTyping() throws {
        let bar = FakeFindBar()
        bar.options = SearchOptions(caseSensitive: true)
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.type("needle")
        try #require(wait { bar.statuses.last == .matches(current: 1, total: 2, capped: false) })
        bar.findBarDelegate?.findBar(bar, findNext: true)
        #expect(bar.statuses.last == .matches(current: 2, total: 2, capped: false))
    }

    @MainActor
    @Test func reopeningFindKeepsTheLastRegexSpelling() throws {
        let bar = FakeFindBar()
        bar.options = SearchOptions(regex: true)
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        let composed = "\u{e9}"
        let decomposed = "e\u{301}"
        view.feed(text: "\r\n" + composed)
        try #require(wait { view.visibleRowsText(4..<5) == [composed] })

        bar.type(composed)
        #expect(view.getSelection() == composed)
        bar.type(decomposed)
        try #require(bar.statuses.last == .notFound)
        try #require(view.getSelection() == nil)
        let saved = try #require(view.findPasteboard.string(forType: .string))
        #expect(saved.utf8.elementsEqual(decomposed.utf8))
        let writes = view.findPasteboard.changeCount

        bar.findBarDelegate?.findBarClose(bar)
        showFind(view)
        #expect(bar.searchText.utf8.elementsEqual(decomposed.utf8))
        #expect(bar.statuses.last == .notFound)
        #expect(view.findPasteboard.changeCount == writes)
    }

    @MainActor
    @Test(arguments: [false, true])
    func useSelectionForFindReadsOnlyAnActiveSelection(active: Bool) throws {
        let bar = FakeFindBar()
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.type("needle")
        bar.findBarDelegate?.findBarClose(bar)
        view.setSelectionRange(start: Position(col: 0, row: 2), end: Position(col: 3, row: 2))
        try #require(view.getSelection() == "hay")
        if !active { view.selectNone() }
        let writes = view.findPasteboard.changeCount

        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.setSearchString.rawValue
        view.performTextFinderAction(item)
        let expected = active ? "hay" : "needle"
        #expect(view.findPasteboard.string(forType: .string) == expected)
        #expect(view.findPasteboard.changeCount == writes + (active ? 1 : 0))
        #expect(bar.searchText == expected)
        #expect(view.getSelection()?.lowercased() == expected)
    }

    @MainActor
    @Test func anInvalidPatternIsReportedAsAMessage() throws {
        let bar = FakeFindBar()
        bar.options = SearchOptions(regex: true)
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.type("needle (")
        #expect(bar.statuses.last == .message("Invalid regular expression"))
        bar.type("needle (one|three)")
        try #require(wait { bar.statuses.last == .matches(current: 1, total: 2, capped: false) })
    }

    @MainActor
    @Test func newOutputUpdatesTheCount() throws {
        let bar = FakeFindBar()
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.type("needle")
        try #require(wait { bar.statuses.last == .matches(current: 1, total: 3, capped: false) })
        view.feed(text: "\r\nneedle four")
        try #require(wait { bar.statuses.last == .matches(current: 1, total: 4, capped: false) })

        // A query without matches is looked for again in later output. No
        // match is selected then, so there is no current one.
        bar.type("thimble")
        #expect(bar.statuses.last == .notFound)
        view.feed(text: "\r\nthimble")
        try #require(wait { bar.statuses.last == .matches(current: 0, total: 1, capped: false) })
    }

    /// A new provider replaces a showing bar: the old view goes back to the
    /// application as it came, and no longer drives the search.
    @MainActor
    @Test func changingTheProviderReplacesAShowingBar() throws {
        let old = FakeFindBar()
        old.options = SearchOptions(caseSensitive: true)
        let view = try makeView(with: old)
        defer { view.findPasteboard.releaseGlobally() }
        #expect(!old.translatesAutoresizingMaskIntoConstraints)
        old.type("needle")
        try #require(wait { old.statuses.last == .matches(current: 1, total: 2, capped: false) })

        let new = FakeFindBar()
        view.findBarProvider = { new }
        #expect(old.superview == nil)
        #expect(old.findBarDelegate == nil)
        #expect(old.translatesAutoresizingMaskIntoConstraints)
        #expect(!old.isHidden)
        #expect(new.superview === view)
        #expect(!new.isHidden)
        #expect(new.searchText == "needle")
        // The focus was not in the old bar, so nothing takes it.
        #expect(new.focused == 0)
        // The search starts over with the new bar's options.
        try #require(wait { new.statuses.last == .matches(current: 1, total: 3, capped: false) })

        let seen = old.statuses
        view.findBar(old, findNext: true)
        view.findBarClose(old)
        #expect(old.statuses == seen)
        #expect(!new.isHidden)
        #expect(new.statuses.last == .matches(current: 1, total: 3, capped: false))
    }

    @MainActor
    @Test func aHiddenBarIsDiscardedWithoutAReplacement() throws {
        let bar = FakeFindBar()
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        bar.findBarDelegate?.findBarClose(bar)
        view.findBarProvider = nil
        #expect(bar.superview == nil)
        #expect(!view.subviews.contains { $0 is TerminalFindBarView })
        showFind(view)
        #expect(view.subviews.contains { $0 is TerminalFindBarView })
    }

    /// A bar that only has a frame keeps that size; one wider than the view
    /// keeps its width.
    @MainActor
    @Test func aFrameSizedBarKeepsItsSize() throws {
        let bar = FakeFindBar(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        let view = try makeView(with: bar)
        defer { view.findPasteboard.releaseGlobally() }
        // In a window the view's width is fixed; without one, say so.
        view.widthAnchor.constraint(equalToConstant: view.frame.width).isActive = true
        view.layoutSubtreeIfNeeded()
        #expect(bar.frame.size == NSSize(width: 300, height: 30))
        #expect(bar.frame.maxX == view.bounds.maxX - 8)

        // A frame does not compete with sizing the bar has of its own.
        let hugging = FakeFindBar(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        let label = NSTextField(labelWithString: "Find")
        label.translatesAutoresizingMaskIntoConstraints = false
        hugging.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: hugging.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: hugging.trailingAnchor),
            label.topAnchor.constraint(equalTo: hugging.topAnchor),
            label.bottomAnchor.constraint(equalTo: hugging.bottomAnchor)
        ])
        view.findBarProvider = { hugging }
        view.layoutSubtreeIfNeeded()
        #expect(hugging.frame.size == label.intrinsicContentSize)
        #expect(!hugging.hasAmbiguousLayout)

        let wide = FakeFindBar()
        wide.translatesAutoresizingMaskIntoConstraints = false
        wide.widthAnchor.constraint(equalToConstant: 900).isActive = true
        wide.heightAnchor.constraint(equalToConstant: 30).isActive = true
        view.findBarProvider = { wide }
        view.layoutSubtreeIfNeeded()
        #expect(wide.frame.width == 900)
        #expect(wide.frame.maxX == view.bounds.maxX - 8)
    }
}
#endif
