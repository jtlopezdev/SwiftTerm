#if os(macOS) && !SWIFTTERM_EMBEDDED
import AppKit
import Metal
import Testing

@testable import SwiftTerm

@MainActor
@Suite("Opening selected terminal links")
struct MacSelectedLinkTests {
    private final class Probe: LocalProcessTerminalView {
        var requests: [TerminalLinkRequest] = []

        func render(_ text: String) {
            feed(text: text)
            paint()
        }

        func paint(clip: CGRect? = nil) {
            frameTick()
            guard let image = bitmapImageRepForCachingDisplay(in: bounds),
                  let context = NSGraphicsContext(bitmapImageRep: image) else {
                Issue.record("Could not draw the terminal")
                return
            }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            if let clip { context.cgContext.clip(to: clip) }
            draw(bounds)
        }

        override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
            #expect(!source.terminal.terminalLock.isLockedByCurrentThread)
            requests.append(request)
        }
    }

    private func pane(_ text: String) -> Probe {
        let view = Probe(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        view.render(text)
        return view
    }

    private func select(_ view: Probe, from start: Int, to end: Int, row: Int = 0) {
        view.setSelectionRange(start: Position(col: start, row: 0), end: Position(col: end, row: row))
    }

    private func expectNoLink(_ view: Probe) {
        #expect(!view.hasSelectedLink)
        #expect(!view.openSelectedLink())
        #expect(view.requests.isEmpty)
    }

    @Test(arguments: ["https://example.org/read", "./notes.md:4:2"])
    func detectedLinkDoesNotNeedHoverOrThePasteboard(_ link: String) throws {
        let view = pane("see \(link) now")
        expectNoLink(view)
        select(view, from: 10, to: 6)
        let text = try #require(view.getSelection())
        #expect(view.hasSelectedLink)
        #expect(view.requests.isEmpty)
        #expect(view.openSelectedLink())
        let request = try #require(view.requests.first)
        #expect(view.requests.count == 1)
        #expect(request.link == link && !request.isExplicit && request.params.isEmpty)
        #expect(view.getSelection() == text)
    }

    @Test func usesTheLinkBehindAnOsc8LabelAndRevalidatesTheSelection() throws {
        let view = pane("\u{1b}]8;id=doc;https://example.org/a;b\u{7}界 guide\u{1b}]8;;\u{7} plain")
        select(view, from: 0, to: 8)
        #expect(view.hasSelectedLink)
        select(view, from: 9, to: 14)
        expectNoLink(view)
        select(view, from: 3, to: 8)
        #expect(view.openSelectedLink())
        let request = try #require(view.requests.first)
        #expect(request.link == "https://example.org/a;b")
        #expect(request.isExplicit && request.params == ["id": "doc"])
        view.requests.removeAll()
        view.enableOsc8Hyperlinks = false
        expectNoLink(view)
    }

    @Test(arguments: [
        "no links in this line",
        "https://one.org https://two.org",
        "https://one.org\u{1b}[8m/secret\u{1b}[0m",
        "https://one.org\u{1b}]8;;https://two.org\u{7}/other\u{1b}]8;;\u{7}",
        "\u{1b}]8;;https://one.org\u{7}text\u{1b}]8;;\u{7} beyond",
    ])
    func rejectsPlainMixedAndConcealedSelections(_ line: String) throws {
        let view = pane(line)
        let text = try #require(view.visibleRowsText(0..<1).first)
        select(view, from: 0, to: text.count)
        expectNoLink(view)
    }

    @Test func neverUsesTheHiddenPartOfADetectedDestination() {
        let view = pane("https://example.org\u{1b}[8m/hidden\u{1b}[0m")
        select(view, from: 3, to: 9)
        expectNoLink(view)
    }

    @Test(arguments: ["3", "4", "6"])
    func aLinkMustFitTheRenderedColumnsOfAScaledLine(mode: String) throws {
        let view = pane("")
        view.resize(cols: 38, rows: 5)
        view.render("\u{1b}#\(mode)https://example.org.test/file")
        try #require(view.findNext("example"))
        expectNoLink(view)

        let label = pane("")
        label.resize(cols: 38, rows: 5)
        label.render("\u{1b}#\(mode)                  \u{1b}]8;;https://example.org\u{7}abc\u{1b}]8;;\u{7}")
        select(label, from: 18, to: 21)
        expectNoLink(label)

        let fits = pane("")
        fits.resize(cols: 38, rows: 5)
        fits.render("\u{1b}#\(mode)https://example.org")
        select(fits, from: 8, to: 15)
        #expect(fits.openSelectedLink())
        #expect(fits.requests.map(\.link) == ["https://example.org"])
    }

    @Test func aWideLabelMustFitEvenWhenOnlyItsFirstColumnIsSelected() {
        let view = pane("")
        view.resize(cols: 38, rows: 5)
        view.render("\u{1b}#6" + String(repeating: " ", count: 18)
                    + "\u{1b}]8;;https://example.org\u{7}界\u{1b}]8;;\u{7}")
        select(view, from: 18, to: 19)
        expectNoLink(view)
    }

    @Test func aClippedDrawCannotConfirmAnUnpaintedDestination() throws {
        let view = pane("https://example.org")
        select(view, from: 8, to: 15)
        try #require(view.hasSelectedLink)
        view.feed(text: ".test/file")
        view.paint(clip: CGRect(x: 0, y: 0, width: 1, height: 1))
        expectNoLink(view)
        view.paint()
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org.test/file"])
    }

    @Test func aScrollCannotChangeTheSelectedHost() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 3)
        view.render("https://example.org.test/file")
        select(view, from: 8, to: 15)
        try #require(view.hasSelectedLink)
        view.render("\u{1b}[2;3r\u{1b}[S")
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func scrollingBesideALinkCannotTurnItsPathIntoAFile() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 3)
        view.render("https://example.org/etc/hosts")
        try #require(view.findNext("etc"))
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["https://example.org/etc/hosts"])
        view.requests.removeAll()
        view.render("\u{1b}[?69h\u{1b}[11;17s\u{1b}[2;3r\u{1b}[S")
        view.setSelectionRange(start: Position(col: 1, row: 1), end: Position(col: 4, row: 1))
        try #require(view.getSelection() == "etc")
        _ = view.openSelectedLink()
        #expect(view.requests.isEmpty || view.requests.map(\.link) == ["https://example.org/etc/hosts"])
    }

    @Test func aBlinkingSuffixCannotChangeTheVisibleHost() {
        let view = pane("https://example.org\u{1b}[5m.test/file\u{1b}[0m")
        view.setTextBlinkVisibleForTesting(false)
        view.paint()
        select(view, from: 8, to: 15)
        expectNoLink(view)
    }

    @Test func aLockedCallbackCannotReenterTheRenderOwner() {
        let view = pane("https://example.org")
        select(view, from: 8, to: 15)
        view.withTerminal { _ in expectNoLink(view) }
        #expect(view.hasSelectedLink)
    }

    @Test func aPendingRedrawCannotReplaceTheVisibleDestination() throws {
        let view = pane("https://example.org")
        select(view, from: 8, to: 15)
        try #require(view.hasSelectedLink)
        view.feed(text: "\u{1b}[?2026h.test/file")
        try #require(view.withTerminal { $0.synchronizedOutputActive })
        try #require(view.getSelection() == "example")
        expectNoLink(view)
        view.feed(text: "\u{1b}[?2026l")
        let frozen = view.renderOwner.inspection()
        try #require(frozen.rowTexts.first?.contains(".test/file") == false)
        expectNoLink(view)
        view.bidiHostPolicy = .respectTerminal
        try #require(view.renderOwner.inspection().rowTexts.first?.contains(".test/file") == true)
        expectNoLink(view)
        view.frameTick()
        expectNoLink(view)
        view.paint()
        try #require(view.renderOwner.inspection().rowTexts.first?.contains(".test/file") == true)
        #expect(view.hasSelectedLink)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org.test/file"])
    }

    private func installMetal(in view: Probe, device: MTLDevice) throws -> MetalTerminalRenderer {
        let target = TerminalMetalLayerView(frame: view.bounds)
        target.renderDevice = device
        target.renderContentsScale = 1
        target.renderDrawableSize = view.bounds.size
        let renderer = try MetalTerminalRenderer(target: target)
        renderer.waitForCompletionAfterCommit = true
        view.renderOwner.installMetalRenderer(renderer, needsExternalDraw: true)
        return renderer
    }

    @Test func preparingAMetalFrameDoesNotMakeItVisible() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let view = pane("https://example.org")
        select(view, from: 8, to: 15)
        try #require(view.hasSelectedLink)
        let renderer = try installMetal(in: view, device: device)
        defer { _ = view.renderOwner.removeMetalRenderer() }
        view.feed(text: ".test/file")
        try #require(view.refreshSnapshotForMetal())
        expectNoLink(view)
        renderer.render(acquiredFrame: nil)
        expectNoLink(view)
        try #require(view.refreshSnapshotForMetal())
        view.renderOwner.renderMetal()
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org.test/file"])
    }

    @Test(arguments: [true, false])
    func theViewCanBeNarrowerThanTheProgramGrid(metal: Bool) throws {
        let view = pane("")
        if metal {
            guard let device = MTLCreateSystemDefaultDevice() else { return }
            _ = try installMetal(in: view, device: device)
        }
        defer { if metal { _ = view.renderOwner.removeMetalRenderer() } }
        let prefix = "https://example.org"
        let url = prefix + "/" + String(repeating: "a", count: 90) + "/hidden"
        let label = String(repeating: " ", count: 110)
            + "\u{1b}]8;;\(prefix)\u{7}example\u{1b}]8;;\u{7}"
        try #require(CGFloat(url.count) * view.cellDimension.width > view.bounds.width)
        for link in [url, label, prefix] {
            view.feed(text: "\u{1b}[?40h\u{1b}[?3h" + link)
            try #require(view.withTerminal { $0.cols == 132 })
            if metal {
                try #require(view.refreshSnapshotForMetal())
                view.renderOwner.renderMetal()
            } else {
                view.paint()
            }
            try #require(view.findNext("example"))
            if link != prefix {
                expectNoLink(view)
            } else {
                #expect(view.openSelectedLink())
                #expect(view.requests.map(\.link) == [prefix])
            }
        }
    }

    @Test(arguments: ["2K", "J"])
    func aDisappearingContinuationCannotShortenTheVisibleLink(erase: String) throws {
        let view = pane("")
        view.resize(cols: 19, rows: 5)
        view.render("https://example.org.test/file")
        select(view, from: 8, to: 15)
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["https://example.org.test/file"])
        view.requests.removeAll()
        view.feed(text: "\u{1b}[?2026h\u{1b}[2;1H\u{1b}[\(erase)\u{1b}[?2026l")
        try #require(view.getSelection() == "example")
        try #require(view.renderOwner.inspection().rowTexts[1].contains(".test/file"))
        expectNoLink(view)
        view.paint()
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org"])
    }

    @Test(arguments: ["", "?", "#", " ", "?12345678912345678?", "?12345678912345678 "])
    func aDiscardedUrlPrefixDoesNotLeaveALocalFile(separator: String) throws {
        let view = pane("")
        let moreRows = separator.count / 19
        view.resize(cols: 19, rows: 2 + moreRows)
        view.changeScrollback(1)
        view.render("https://example.org\(separator)/other/file")
        let first = 1 + separator.count % 19
        let row = 1 + moreRows
        view.setSelectionRange(start: Position(col: first, row: row), end: Position(col: first + 5, row: row))
        let separate = separator.hasSuffix(" ")
        let link = separate ? "/other/file" : "https://example.org\(separator)/other/file"
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == [link])
        view.requests.removeAll()
        view.render("\r\nnext\r\nlast")
        view.scrollTo(row: 0)
        view.paint()
        try #require(view.getSelection() == "other")
        try #require(view.visibleRowsText(moreRows..<(moreRows + 1)).first?.contains("/other/file") == true)
        try #require(view.withTerminal { $0.displayBuffer.linesTop == 1 && $0.displayBuffer.lines[0].isScreenEdgeWrapped })
        if !separate {
            expectNoLink(view)
        } else {
            #expect(view.openSelectedLink())
            #expect(view.requests.map(\.link) == ["/other/file"])
        }
    }

    @Test(arguments: ["https://ok.org", "src/file.swift"])
    func aParenthesizedLinkRemainsIndependentOfALostPrefix(link: String) throws {
        let view = pane("")
        view.resize(cols: 19, rows: 2)
        view.changeScrollback(1)
        view.render("https://example.org (\(link))")
        view.setSelectionRange(start: Position(col: 6, row: 1), end: Position(col: 10, row: 1))
        let selected = try #require(view.getSelection())
        try #require(view.openSelectedLink())
        view.render("\r\nnext\r\nlast")
        view.scrollTo(row: 0)
        view.paint()
        try #require(view.getSelection() == selected)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [link, link])
    }

    @Test(arguments: ["", "$ \u{1b}]133;B\u{7}"])
    func aLinkIncludesTheWholeTextOfEachCell(prompt: String) throws {
        let cluster = "\u{A98F}\u{A9C0}\u{A994}\u{A9B8}"
        let url = "https://example.org/" + cluster + "/file"
        let view = pane(prompt + url)
        try #require(view.findNext("example"))
        #expect(view.openSelectedLink())
        let target = try #require(view.requests.first)
        #expect(target.link.utf8.elementsEqual(url.utf8))
    }

    @Test func aDisappearingPrefixCannotTurnTheVisibleLinkIntoAFilePath() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 5)
        view.render("https://example.org/other/file")
        view.setSelectionRange(start: Position(col: 1, row: 1), end: Position(col: 6, row: 1))
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["https://example.org/other/file"])
        view.requests.removeAll()
        view.feed(text: "\u{1b}[?2026h\u{1b}[1;1H\u{1b}[2K\u{1b}[?2026l")
        try #require(view.getSelection() == "other")
        try #require(view.renderOwner.inspection().rowTexts[0].contains("https://example.org"))
        expectNoLink(view)
        view.paint()
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["/other/file"])
    }

    @Test(arguments: [false, true])
    func scaledRowsUseTheRenderedPositionOfEachLinkCell(explicit: Bool) throws {
        let view = pane("")
        view.resize(cols: 38, rows: 5)
        let text = explicit ? "\u{1b}]8;;https://target.example\u{7}example\u{1b}]8;;\u{7}" : "https://example.org"
        view.render("\u{1b}[8l\u{1b}[2 k\u{1b}#6" + text)
        try #require(view.findNext("example"))
        expectNoLink(view)
    }

    @Test func scrollingMustNotHideAnyPartOfADetectedDestination() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 2)
        view.render("head\r\nhttps://example.org.test/file")
        view.scrollTo(row: 0)
        view.paint()
        view.setSelectionRange(start: Position(col: 8, row: 1), end: Position(col: 15, row: 1))
        try #require(view.accessibilitySelectedText() == "example")
        expectNoLink(view)
        view.scrollTo(row: 1)
        view.paint()
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org.test/file"])
    }

    @Test func scrollingAnExplicitSelectionOffscreenMakesItUnavailable() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 2)
        view.render("\u{1b}]8;;https://example.org\u{7}link\u{1b}]8;;\u{7}\r\n2\r\n3")
        view.scrollTo(row: 0)
        view.paint()
        select(view, from: 0, to: 4)
        try #require(view.hasSelectedLink)
        view.scrollTo(row: 1)
        view.paint()
        try #require(view.getSelection() == "link" && view.accessibilitySelectedText() == nil)
        expectNoLink(view)
        view.scrollTo(row: 0)
        view.paint()
        #expect(view.hasSelectedLink)
    }

    @Test(arguments: [true, false])
    func disablingOsc8LeavesTheVisibleImplicitLinkAvailable(disableAfterFeed: Bool) {
        let view = pane("")
        view.enableOsc8Hyperlinks = disableAfterFeed
        view.render("\u{1b}]8;;https://target.example\u{7}https://visible.example\u{1b}]8;;\u{7}")
        view.enableOsc8Hyperlinks = false
        select(view, from: 8, to: 15)
        #expect(view.hasSelectedLink)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://visible.example"])
        #expect(view.requests.first?.isExplicit == false)
    }

    @Test func aDetectedDestinationCannotIncludeAnUnselectedExplicitSuffix() {
        let view = pane("https://example.org\u{1b}]8;;https://two.org\u{7}/other\u{1b}]8;;\u{7}")
        select(view, from: 3, to: 9)
        expectNoLink(view)
    }

    @Test func aGapInAWrappedDestinationIsNotALink() {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let link = "https://example.org"
        view.render(String(repeating: " ", count: width - link.count) + link)
        view.render(String(repeating: "a", count: width) + "/last")
        select(view, from: width - 3, to: 3, row: 2)
        #expect(view.hasSelectedLink)
        view.render("\u{1b}[2;1H\u{1b}[\(width)X")
        select(view, from: width - 3, to: 3, row: 2)
        expectNoLink(view)
    }

    @Test(arguments: ["", "$ \u{1b}]133;B\u{7}"])
    func aNormalScreenResizeCannotOpenPartOfTheCursorLine(prompt: String) throws {
        let view = pane("")
        let url = "https://example.org.test/file"
        let start = prompt.isEmpty ? 0 : 2
        view.resize(cols: 40, rows: 5)
        view.render(prompt + url)
        for width in [19, 24, 40] {
            view.withTerminal { $0.resize(cols: width + start, rows: 5) }
            view.paint()
            select(view, from: start + 8, to: start + 15)
            try #require(view.getSelection() == "example")
            if width < url.count {
                expectNoLink(view)
            } else {
                #expect(view.openSelectedLink())
                #expect(view.requests.map(\.link) == [url])
            }
        }
    }

    @Test(arguments: ["\u{1b}[2;1H", "\u{1b}[4G"])
    func movingTheCursorAloneCannotShortenARetainedLink(move: String) throws {
        let view = pane("")
        let url = "https://example.org.test/file"
        view.resize(cols: 40, rows: 5)
        view.render(url + "\u{1b}[1;3H")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        expectNoLink(view)
        view.render(move)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
        view.render("\u{1b}[1;3H")
        expectNoLink(view)
        view.withTerminal { $0.resize(cols: 40, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [url])
    }

    @Test(arguments: [true, false])
    func discardingTheSavedTailDoesNotMakeItsPrefixADestination(clearHistory: Bool) throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("https://example.org.test/file\u{1b}[1;3H")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        if clearHistory {
            view.withTerminal { $0.clearScrollback() }
        } else {
            view.render("\u{1b}[2;1H")
            view.withTerminal { $0.resize(cols: 40, rows: 5) }
        }
        view.paint()
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
        view.render("\u{1b}[1;1H\u{1b}[2Khttps://example.org")
        select(view, from: 8, to: 15)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org"])
    }

    @Test func losingAPartiallyRestoredTailCannotShortenALink() throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("https://example.org.test/file")
        view.withTerminal {
            $0.resize(cols: 16, rows: 5)
            $0.resize(cols: 19, rows: 5)
            $0.clearScrollback()
        }
        view.paint()
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func aLinkBeforeTheCursorStillOpensAfterReflow() throws {
        let view = pane("")
        let url = "https://example.org.test/file"
        view.resize(cols: 40, rows: 5)
        view.render(url + "\r\nbelow")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "example")
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [url])
    }

    @Test func aWholeUrlAfterACutAndASpaceRemainsUsable() throws {
        let view = pane("")
        let url = "https://example.org"
        view.resize(cols: 24, rows: 5)
        view.render(String(repeating: "a", count: 24) + " " + url)
        view.withTerminal { $0.resize(cols: 20, rows: 5) }
        view.paint()
        view.setSelectionRange(start: Position(col: 9, row: 1), end: Position(col: 16, row: 1))
        try #require(view.getSelection() == "example")
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [url])
    }

    @Test func aWideWrapCannotHideTheLossOfTheFinalColumn() throws {
        let view = pane("")
        view.resize(cols: 25, rows: 5)
        let url = "https://example.org/ab"
        view.render(String(repeating: "x", count: 24) + "界 " + url)
        view.setSelectionRange(start: Position(col: 11, row: 1), end: Position(col: 18, row: 1))
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == [url])
        view.requests.removeAll()
        view.withTerminal { $0.resize(cols: 24, rows: 5) }
        view.paint()
        view.setSelectionRange(start: Position(col: 11, row: 1), end: Position(col: 18, row: 1))
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func narrowingACursorParagraphCannotTurnOneUrlIntoTwoNewDestinations() throws {
        let view = pane("")
        view.resize(cols: 24, rows: 5)
        view.render("https://example.org.test/other/file")
        select(view, from: 8, to: 15)
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["https://example.org.test/other/file"])
        view.requests.removeAll()
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
        view.requests.removeAll()
        view.setSelectionRange(start: Position(col: 1, row: 1), end: Position(col: 6, row: 1))
        try #require(view.getSelection() == "other")
        expectNoLink(view)
    }

    @Test(arguments: [true, false])
    func reflowCannotTurnAClippedUrlIntoAnotherDestination(join: Bool) throws {
        let view = pane("")
        view.resize(cols: join ? 24 : 40, rows: 5)
        view.render("https://example.org.test/other/file")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.render("\u{1b}[3;1H")
        view.withTerminal { $0.resize(cols: join ? 40 : 16, rows: 5) }
        view.paint()
        try #require(view.findNext("example"))
        view.paint()
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func discardingAWrappedRowBelowTheCursorCannotShortenAUrl() throws {
        let view = pane("")
        view.resize(cols: 19, rows: 5)
        view.render("\u{1b}[4;1Hhttps://example.org.test/file\u{1b}[4;1H")
        view.withTerminal { $0.resize(cols: 19, rows: 4) }
        view.paint()
        view.setSelectionRange(start: Position(col: 8, row: 3), end: Position(col: 15, row: 3))
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func changingTextBeforeAClippedUrlCannotShortenItsDestination() throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("A https://example.org.test/file")
        view.withTerminal { $0.resize(cols: 21, rows: 5) }
        view.render("\rB")
        select(view, from: 10, to: 17)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func theLastRowOfACutParagraphCanAlsoLoseItsUrlSuffix() throws {
        let view = pane("")
        view.resize(cols: 24, rows: 5)
        view.render(String(repeating: "a", count: 24) + " https://example.org.net")
        let start = Position(col: 9, row: 1)
        let end = Position(col: 16, row: 1)
        view.setSelectionRange(start: start, end: end)
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["https://example.org.net"])
        view.requests.removeAll()
        view.withTerminal { $0.resize(cols: 20, rows: 5) }
        view.paint()
        view.setSelectionRange(start: start, end: end)
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func aSpaceAtACutCanBelongToAFileName() throws {
        let view = pane("")
        view.resize(cols: 12, rows: 5)
        view.render("/tmp/new file.txt")
        select(view, from: 2, to: 5)
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == ["/tmp/new file.txt"])
        view.requests.removeAll()
        view.withTerminal { $0.resize(cols: 9, rows: 5) }
        view.paint()
        select(view, from: 2, to: 5)
        try #require(view.getSelection() == "mp/")
        expectNoLink(view)
    }

    @Test func aSpaceBeforeACutTerminatesAUrl() throws {
        let view = pane("")
        view.resize(cols: 24, rows: 5)
        view.render("https://example.org text after the link")
        view.withTerminal { $0.resize(cols: 20, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org"])
    }

    @Test(arguments: ["\u{1b}[K", "", "\u{1b}[1m"])
    func aShortLinkBeforeACutAndAReplacementAfterItRemainUsable(prefix: String) throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("https://example.org and more text")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.paint()
        select(view, from: 8, to: 15)
        try #require(view.openSelectedLink())
        view.render("\r\(prefix)https://changed.org")
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "changed")
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org", "https://changed.org"])
    }

    @Test func replacingTheClippedCellStartsANewDestination() throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("https://example.org.test/file")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.render("\rhttps://changed.or")
        select(view, from: 8, to: 15)
        expectNoLink(view)
        view.render("g")
        select(view, from: 8, to: 15)
        try #require(view.getSelection() == "changed")
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://changed.org"])
    }

    private func resizedAlternateScreen(_ text: String, from: Int, to: Int) -> Probe {
        let view = pane("")
        view.resize(cols: from, rows: 5)
        view.render("\u{1b}[?1049h" + text)
        view.resize(cols: to, rows: 5)
        view.paint()
        return view
    }

    @Test(arguments: [0, 3])
    func narrowingCannotJoinLabelsAcrossClippedText(end: Int) {
        func label(_ id: String, _ text: String) -> String {
            "\u{1b}]8;;https://example.org/\(id)\u{7}\(text)\u{1b}]8;;\u{7}"
        }
        let text = label("a", "123456789abc") + label("b", "defghijk") + label("a", "lmno")
        let view = resizedAlternateScreen(text, from: 20, to: 12)
        select(view, from: 8, to: end, row: 1)
        expectNoLink(view)
        select(view, from: 8, to: 11)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org/a"])
    }

    @Test func erasingASoftWrapAllowsANewStandaloneURL() throws {
        let view = pane("")
        let url = "https://example.org"
        view.resize(cols: 24, rows: 5)
        view.render("abcdefghijklmnopqrstuvwxyz")
        view.render("\u{1b}[1;1H\u{1b}[2K" + url)
        try #require(view.findNext("example"))
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [url])
    }

    @Test func removingPromptTagsDoesNotMakeACutDestinationWhole() throws {
        let view = pane("")
        view.resize(cols: 40, rows: 5)
        view.render("\u{1b}]133;A\u{7}>\u{1b}]133;B\u{7}\r\nhttps://example.org.test/file")
        view.withTerminal { $0.resize(cols: 19, rows: 5) }
        view.paint()
        try #require(view.findNext("example"))
        expectNoLink(view)
        view.render("\u{1b}[1;1H\u{1b}]133;N\u{7}\r\n")
        try #require(view.findNext("example"))
        try #require(view.getSelection() == "example")
        expectNoLink(view)
    }

    @Test func wideningTheAlternateScreenInStepsPreservesTheDestination() throws {
        let url = "https://example.org.test/file"
        let view = resizedAlternateScreen(url, from: 40, to: 16)
        for width in [19, 24, 40] {
            view.resize(cols: width, rows: 5)
            view.paint()
            try #require(view.findNext("example"))
            if width < url.count {
                expectNoLink(view)
            } else {
                #expect(view.openSelectedLink())
                #expect(view.requests.map(\.link) == [url])
            }
        }
    }

    @Test(arguments: [19, 20])
    func narrowingCannotTurnAPrefixIntoADifferentDestination(width: Int) throws {
        let view = resizedAlternateScreen("https://example.org.test/file.txt", from: 40, to: width)
        try #require(view.findNext("example"))
        expectNoLink(view)
    }

    @Test func aSuffixAfterACutRowIsNotAStandalonePath() {
        let view = resizedAlternateScreen("https://example.org/./notes.md", from: 20, to: 18)
        view.setSelectionRange(start: Position(col: 2, row: 1), end: Position(col: 7, row: 1))
        expectNoLink(view)
    }

    @Test(arguments: [("/tmp/new file.txt", 40, 9, 0), ("/tmp/abcdefghijklm dir/file.txt", 18, 16, 1)])
    func aSpaceInsideAClippedPathDoesNotSplitIt(path: String, width: Int, narrow: Int, row: Int) throws {
        let view = resizedAlternateScreen(path, from: width, to: width)
        let start = Position(col: 2, row: row)
        let end = Position(col: 5, row: row)
        view.setSelectionRange(start: start, end: end)
        try #require(view.openSelectedLink())
        try #require(view.requests.map(\.link) == [path])
        view.requests.removeAll()
        view.resize(cols: narrow, rows: 5)
        view.paint()
        view.setSelectionRange(start: start, end: end)
        expectNoLink(view)
    }

    @Test func aVisibleSpaceSeparatesALinkFromClippedText() {
        let view = resizedAlternateScreen("https://example.org more clipped text", from: 40, to: 22)
        select(view, from: 8, to: 15)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org"])
    }

    @Test(arguments: [false, true])
    func wideningPreservesLinksAcrossEmptyPadding(explicit: Bool) throws {
        let url = "https://example.org/something"
        let text = explicit ? "\u{1b}]8;;\(url)\u{7}\(url)\u{1b}]8;;\u{7}" : url
        let view = resizedAlternateScreen(text, from: 20, to: 32)
        select(view, from: 8, to: 3, row: 1)
        try #require(view.getSelection() == "example.org/som")
        #expect(view.hasSelectedLink)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [url])
    }

    @Test func aHardBreakSeparatesLabelsWithTheSameTarget() {
        let view = pane("\u{1b}]8;id=doc;https://example.org\u{7}text\r\nnext\u{1b}]8;;\u{7}")
        select(view, from: 0, to: 3, row: 1)
        expectNoLink(view)
    }

    // "2063/" puts the two OSC 8 payloads in the same link cache slot.
    @Test(arguments: ["", "2063/"])
    func differentUrlBytesSeparateLabelsEvenIfTheyLookTheSame(path: String) throws {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let targets = ["https://example.org/\(path)\u{e9}", "https://example.org/\(path)e\u{301}"]
        let labels = targets.map { "\u{1b}]8;id=x;\($0)\u{7}link\u{1b}]8;;\u{7}" }
        view.render(String(repeating: " ", count: width - 4) + labels.joined())
        for (row, target) in targets.enumerated() {
            let start = row == 0 ? width - 4 : 0
            view.setSelectionRange(start: Position(col: start, row: row),
                                   end: Position(col: start + 2, row: row))
            try #require(view.openSelectedLink())
            let request = try #require(view.requests.last)
            #expect(request.link.utf8.elementsEqual(target.utf8))
        }
        view.requests.removeAll()
        select(view, from: width - 3, to: 3, row: 1)
        expectNoLink(view)
    }

    @Test func labelsWithDifferentParametersAreNotOneLink() {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let first = "\u{1b}]8;id=one;https://example.org\u{7}part\u{1b}]8;;\u{7}"
        let next = "\u{1b}]8;id=two;https://example.org\u{7}more\u{1b}]8;;\u{7}"
        view.render(String(repeating: " ", count: width - 4) + first + next)
        select(view, from: width - 3, to: 3, row: 1)
        expectNoLink(view)
    }

    @Test func aSplitGraphemeBeforeTheLinkCannotHideItsLastCell() {
        // A cursor move can put two parts of one Character into different columns.
        let view = pane("\u{d4e}\u{1b}[1;2Hq https://example.org\u{1b}[8mx\u{1b}[0m")
        select(view, from: 5, to: 10)
        expectNoLink(view)
    }

    @Test func blockSelectionIsNotALink() {
        let view = pane("https://example.org")
        view.withTerminal { _ in
            view.selection.startBlockSelection(bufferPosition: Position(col: 0, row: 0))
            view.selection.dragExtend(bufferPosition: Position(col: 8, row: 0))
        }
        expectNoLink(view)
    }

    @Test func findDoesNotSelectTheAdjacentLinkAfterASplitGrapheme() throws {
        let view = pane("\u{d4e}\u{1b}[1;2Hq "
            + "\u{1b}]8;;https://one.org\u{7}A\u{1b}]8;;\u{7}"
            + "\u{1b}]8;;https://two.org\u{7}B\u{1b}]8;;\u{7}")
        try #require(view.findNext("B"))
        #expect(view.getSelection() == "B")
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://two.org"])
    }

    @Test(arguments: ["界界guide", "a界guide"])
    func findOpensAWideLabelAcrossTheRightEdge(_ label: String) throws {
        let view = pane("")
        let width = view.terminalDimensions.cols
        view.render(String(repeating: " ", count: width - 2)
            + "\u{1b}]8;;https://example.org/guide\u{7}\(label)\u{1b}]8;;\u{7}")
        try #require(view.findNext(label))
        #expect(view.getSelection() == label)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == ["https://example.org/guide"])
    }

    @Test func aRedrawCannotActivateAnEarlierDestination() {
        let view = pane("https://example.org/old")
        select(view, from: 4, to: 12)
        #expect(view.hasSelectedLink)
        view.render("\r\u{1b}[2Kplain text")
        expectNoLink(view)
    }

    @Test(arguments: [true, false])
    func aPrefixBeforeAWideWrapCanOpenTheLink(explicit: Bool) throws {
        let view = pane("")
        let prefix = explicit ? "ab" : "https://example.org/"
        let target = explicit ? "https://example.org/" : prefix + "界tail"
        let text = prefix + "界tail"
        let label = explicit ? "\u{1b}]8;;\(target)\u{7}\(text)\u{1b}]8;;\u{7}" : text
        let start = view.terminalDimensions.cols - prefix.count - 1
        view.render(String(repeating: " ", count: start) + label)
        try #require(view.findNext(prefix))
        #expect(view.getSelection() == prefix)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [target])
        select(view, from: start, to: 0, row: 1)
        try #require(view.getSelection() == prefix)
        #expect(view.openSelectedLink())
        #expect(view.requests.map(\.link) == [target, target])
    }

    @Test func aRealSpaceBeforeAWideGlyphDoesNotJoinLabels() {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let code = "\u{1b}]8;id=guide;https://example.org\u{7}"
        let close = "\u{1b}]8;;\u{7}"
        view.render(String(repeating: " ", count: width - 3) + code + "ab" + close + " ")
        view.render(code + "界tail" + close)
        select(view, from: width - 3, to: 4, row: 1)
        expectNoLink(view)
    }

    @Test func aConcealedExplicitLabelIsNotAVisibleLink() {
        let view = pane("\u{1b}]8;;https://example.org\u{7}\u{1b}[8mhidden\u{1b}[0m\u{1b}]8;;\u{7}")
        select(view, from: 1, to: 5)
        expectNoLink(view)
    }

    @Test(arguments: [false, true])
    func wideCharactersCanWrapWithinALink(explicit: Bool) throws {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let prefix = "https://example.org/"
        let link = prefix + "界tail"
        let payload = explicit ? "\u{1b}]8;id=guide;\(link)\u{7}ab界tail\u{1b}]8;;\u{7}" : link
        let start = width - 1 - (explicit ? 2 : prefix.count)
        view.render(String(repeating: " ", count: start) + payload)
        select(view, from: start, to: 4, row: 1)
        #expect(view.hasSelectedLink)
        #expect(view.openSelectedLink())
        let request = try #require(view.requests.first)
        #expect(request.link == link && request.isExplicit == explicit)
    }

    @Test(arguments: [false, true])
    func aSelectionEndingAtTheNextRowStartOnlySelectsTheWrappedPrefix(explicit: Bool) throws {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let link = "https://example.org/guide"
        let payload = explicit ? "\u{1b}]8;id=guide;\(link)\u{7}open-guide\u{1b}]8;;\u{7}" : link
        view.render(String(repeating: " ", count: width - 5) + payload)
        let start = Position(col: width - 3, row: 0)
        let end = Position(col: 0, row: 1)
        for (first, last) in [(start, end), (end, start)] {
            view.setSelectionRange(start: first, end: last)
            try #require(view.getSelection() == (explicit ? "en-" : "tps"))
            #expect(view.hasSelectedLink)
            #expect(view.openSelectedLink())
            #expect(view.requests.last?.link == link)
        }
        #expect(view.requests.count == 2)
    }

    @Test func aSelectionIncludingAHardBreakIsNotALink() {
        let view = pane("")
        let link = "https://example.org/"
        let start = view.terminalDimensions.cols - link.count
        view.render(String(repeating: " ", count: start) + link + "\r\nother")
        select(view, from: start, to: 0, row: 1)
        expectNoLink(view)
    }

    @Test(arguments: [false, true])
    func oneLinkCanWrapAcrossRows(explicit: Bool) throws {
        let view = pane("")
        let width = view.terminalDimensions.cols
        let link = "https://example.org/guide"
        let payload = explicit ? "\u{1b}]8;id=guide;\(link)\u{7}open guide\u{1b}]8;;\u{7}" : link
        view.render(String(repeating: " ", count: width - 5) + payload)
        select(view, from: width - 3, to: 3, row: 1)
        #expect(view.hasSelectedLink)
        #expect(view.openSelectedLink())
        let request = try #require(view.requests.first)
        #expect(request.link == link && request.isExplicit == explicit)
    }
}
#endif
