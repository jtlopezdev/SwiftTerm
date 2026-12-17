import Testing
@testable import SwiftTerm

extension LinkLookupTests {
    @Test func restoringAPathWaitsForWholeWideCharactersAndDropsSentencePunctuation() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 5))
        let path = "/tmp/中文.txt"
        terminal.feed(text: path + "!")
        terminal.resize(cols: 4, rows: 5)
        terminal.resize(cols: 8, rows: 5) // Only the first wide character fits.
        #expect(destination(in: terminal, column: 2) == path)
        terminal.resize(cols: 40, rows: 5)
        #expect(destination(in: terminal, column: 2) == path)
    }

    @Test func aCursorBeyondTheRestoredPathDoesNotKeepItClipped() {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 5))
        terminal.feed(text: "A /tmp/file.txt\u{1b}[31G")
        terminal.resize(cols: 8, rows: 5)
        terminal.resize(cols: 20, rows: 5)
        // Discard the saved line by editing outside the path.
        terminal.feed(text: "\rB")
        #expect(destination(in: terminal) == "/tmp/file.txt")
    }

    @Test(arguments: ["\u{1b}[M", "\u{1b}[L"])
    func movingARowAfterNarrowingDoesNotLoseItsClippedPrefix(command: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 20, rows: 3))
        terminal.feed(text: "https://example.orgx/etc/hosts")
        terminal.resize(cols: 19, rows: 3)
        try #require(destination(in: terminal, column: 1, row: 1) == nil)
        let delete = command == "\u{1b}[M"
        terminal.feed(text: (delete ? "\u{1b}[1;1H" : "\u{1b}[2;1H") + command)
        let row = delete ? 0 : 2
        try #require(terminal.getText(start: Position(col: 0, row: row), end: Position(col: 10, row: row)) == "/etc/hosts")
        #expect(destination(in: terminal, column: 1, row: row) == nil)
    }

    @Test(arguments: ["\u{1b}[T", "\u{1b}[1;1H\u{1b}[L", "\u{1b}[1;1H\u{1b}M"])
    func insertingAboveAnOrphanedPathDoesNotGiveItANewBeginning(command: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3, scrollback: 0))
        terminal.feed(text: "https://example.org/etc/hosts\r\nnext\r\nlast")
        try #require(terminal.getText(start: Position(col: 0, row: 0), end: Position(col: 10, row: 0)) == "/etc/hosts")
        let point = Terminal.LinkLookupLocation.screen(Position(col: 1, row: 0))
        #expect(terminal.link(at: point, mode: .explicitAndImplicit) == nil)
        try #require(destination(in: terminal, column: 1) == nil)
        terminal.feed(text: command)
        try #require(terminal.getText(start: Position(col: 0, row: 1), end: Position(col: 10, row: 1)) == "/etc/hosts")
        #expect(destination(in: terminal, column: 1, row: 1) == nil)
    }

    @Test(arguments: ["", "\u{1b}[2K"])
    func rewritingTheFirstRowAfterEvictionStartsAFreshPath(erase: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3, scrollback: 0))
        terminal.feed(text: "https://example.org/etc/hosts\r\nnext\r\nlast")
        try #require(destination(in: terminal, column: 1) == nil)
        terminal.feed(text: "\u{1b}[1;1H" + erase + "/var/fresh")
        #expect(destination(in: terminal, column: 1) == "/var/fresh")
        #expect(terminal.link(at: .screen(Position(col: 1, row: 0)), mode: .explicitAndImplicit) == "/var/fresh")
    }

    @Test func insertingABlankBeforeAnEvictedPathDoesNotStartANewLink() throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3, scrollback: 0))
        terminal.feed(text: "https://example.org/etc/hosts\r\nnext\r\nlast\u{1b}[1;1H\u{1b}[@")
        try #require(terminal.getText(start: Position(col: 1, row: 0), end: Position(col: 11, row: 0)) == "/etc/hosts")
        #expect(destination(in: terminal, column: 2) == nil)
        #expect(terminal.link(at: .screen(Position(col: 2, row: 0)), mode: .explicitAndImplicit) == nil)
    }

    @Test(arguments: [1, 3])
    func aRecycledRowOrInsertedPaddingCannotStartAFileLink(rows: Int) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: rows, scrollback: 0))
        terminal.feed(text: "https://example.org/etc/hosts")
        // A one-row buffer already recycled the host during the wrap.
        // On a taller screen, shift the continuation right by one blank.
        let row = rows == 1 ? 0 : 1
        if rows > 1 { terminal.feed(text: "\u{1b}[2;3r\u{1b}[2;1H\u{1b}[1 A") }
        let start = Position(col: row, row: row)
        try #require(terminal.getText(start: start, end: Position(col: row + 10, row: row)) == "/etc/hosts")
        #expect(destination(in: terminal, column: 2, row: row) == nil)
        #expect(terminal.link(at: .screen(Position(col: 2, row: row)), mode: .explicitAndImplicit) == nil)
    }

    @Test(arguments: ["\u{1b}[S", "\u{1b}[T", "\u{1b}[3;11H\n", "\u{1b}[2;11H\u{1b}M",
                      "\u{1b}[2;11H\u{1b}[L", "\u{1b}[2;11H\u{1b}[M",
                      "\u{1b}[2;11H\u{1b}[1 @", "\u{1b}[2;11H\u{1b}[1 A"], [17, 19])
    func scrollingBesideAWrappedPathCannotSplitItsURL(command: String, right: Int) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3))
        let url = "https://example.org/etc/hosts"
        terminal.feed(text: url)
        try #require(destination(in: terminal, column: 1, row: 1) == url)
        // Only blank columns to the right of /etc/hosts participate in the scroll.
        terminal.feed(text: "\u{1b}[?69h\u{1b}[11;\(right)s\u{1b}[2;3r" + command)
        try #require(terminal.getText(start: Position(col: 0, row: 1), end: Position(col: 10, row: 1)) == "/etc/hosts")
        let path = Terminal.LinkLookupLocation.screen(Position(col: 1, row: 1))
        let host = Terminal.LinkLookupLocation.screen(Position(col: 8, row: 0))
        for match in [terminal.link(at: path, mode: .explicitAndImplicit),
                      terminal.link(at: host, mode: .explicitAndImplicit),
                      destination(in: terminal, column: 1, row: 1), destination(in: terminal)] {
            #expect(match == nil || match == url)
        }
    }

    private func destination(in terminal: Terminal, column: Int = 8, row: Int = 0) -> String? {
        let cell = Terminal.LinkLookupLocation.screen(Position(col: column, row: row))
        return terminal.linkMatch(at: cell, mode: .explicitAndImplicit, includingClippedText: true)?.text
    }

    @Test(arguments: ["\u{1b}[S", "\u{1b}[T", "\u{1b}[3;1H\n", "\u{1b}[2;1H\u{1b}[M",
                      "\u{1b}[2;1H\u{1b}[L", "\u{1b}[2;1H\u{1b}M"], ["", "\u{1b}[?69h", "\u{1b}[?69h\u{1b}[1;17s"])
    func aMovedSuffixCannotShortenTheHost(command: String, margins: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3))
        let url = "https://example.org.test/file"
        terminal.feed(text: url)
        try #require(destination(in: terminal) == url)
        terminal.feed(text: margins + "\u{1b}[2;3r" + command)
        #expect(destination(in: terminal) == nil)
        let host = Terminal.LinkLookupLocation.screen(Position(col: 8, row: 0))
        #expect(terminal.link(at: host, mode: .explicitAndImplicit) == nil)
    }

    @Test(arguments: ["\u{1b}[S", "\u{1b}[4;1H\n", "\u{1b}[2;1H\u{1b}[M"])
    func movingBothRowsPreservesTheWholeLink(command: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 4))
        let url = "https://example.org.test/file"
        terminal.feed(text: "a\r\nb\r\n" + url + "\u{1b}[2;4r" + command)
        #expect(destination(in: terminal, row: 1) == url)
        #expect(destination(in: terminal, row: 2) == url)
    }

    @Test(arguments: ["", "\u{1b}[?1049h"])
    func aNarrowerViewportCannotInventAShorterURL(screen: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 40, rows: 5))
        let url = "https://example.org.test/file"
        terminal.feed(text: screen + "A " + url)
        try #require(destination(in: terminal, column: 10) == url)
        terminal.resize(cols: 21, rows: 5)
        terminal.feed(text: "\rB")
        let match = destination(in: terminal, column: 10)
        #expect(match == nil || match == url)
    }

    @Test(arguments: [" ", "\u{1b}[1C"])
    func aSpaceAtACutCanBelongToAFileName(gap: String) throws {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 12, rows: 5))
        terminal.feed(text: "/tmp/new\(gap)file.txt")
        try #require(destination(in: terminal, column: 2) == "/tmp/new file.txt")
        terminal.resize(cols: 9, rows: 5)
        #expect(destination(in: terminal, column: 2) == nil)
    }

    @Test(arguments: ["/tmp/two.txt", "./two.txt", "../two.txt", "~/two.txt", "https://example.org"])
    func aSeparatePathBeforeACutIsStillUsable(following: String) throws {
        let first = "/tmp/one.txt"
        let width = first.count + following.count
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: width, rows: 5))
        terminal.feed(text: first + " " + following)
        terminal.resize(cols: width - 1, rows: 5)
        #expect(destination(in: terminal) == first)
    }

    @Test(arguments: ["\u{1b}[S", "\u{1b}[3;1H\n", "\u{1b}[2;1H\u{1b}[M"], ["", "\u{1b}[?69h", "\u{1b}[?69h\u{1b}[1;17s"])
    func aMovedPathCannotBorrowAnotherURL(command: String, margins: String) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3))
        terminal.feed(text: "https://a.io\r\nhttps://example.org/etc/hosts")
        let file = Terminal.LinkLookupLocation.screen(Position(col: 1, row: 1))
        let header = Terminal.LinkLookupLocation.screen(Position(col: 8, row: 0))
        terminal.feed(text: margins + "\u{1b}[2;3r" + command)
        #expect(terminal.link(at: file, mode: .explicitAndImplicit) == nil)
        #expect(terminal.link(at: header, mode: .explicitAndImplicit) == "https://a.io")
    }

    @Test(arguments: ["\u{1b}[S", "\u{1b}[1;1H\u{1b}[M"], ["", "\u{1b}[?69h", "\u{1b}[?69h\u{1b}[1;17s"])
    func aLostURLPrefixCannotLeaveAFileLink(command: String, margins: String) {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: 19, rows: 3))
        terminal.feed(text: "\u{1b}[?1049hhttps://example.org/etc/hosts" + margins + command)
        let point = Terminal.LinkLookupLocation.screen(Position(col: 1, row: 0))
        #expect(terminal.link(at: point, mode: .explicitAndImplicit) == nil)
        terminal.feed(text: "\u{1b}[1;1H/etc/hosts")
        #expect(terminal.link(at: point, mode: .explicitAndImplicit) == "/etc/hosts")
    }
}
