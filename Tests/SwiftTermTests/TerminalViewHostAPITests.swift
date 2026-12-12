#if os(macOS)
import AppKit
import Testing
@testable import SwiftTerm

@Suite(.serialized)
@MainActor
struct TerminalViewHostAPITests {
    private final class RecordingDelegate: TerminalViewDelegate {
        var sent: [[UInt8]] = []
        var onSend: ((TerminalView, ArraySlice<UInt8>) -> Void)?

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            sent.append(Array(data))
            onSend?(source, data)
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
        func bell(source: TerminalView) {}
        func clipboardCopy(source: TerminalView, content: Data) {}
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }

    private final class InputCount: TerminalHostEventReceiver {
        let value = Locked(0)

        func receive(_ event: TerminalHostEvent) -> Bool {
            if case .userInput = event { value.withLock { $0 += 1 } }
            return false
        }
    }

    @Test(arguments: [false, true])
    func pastePrecedesReturnAndRegistersEachActionOnce(bracketed: Bool) async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let delegate = RecordingDelegate()
        let count = InputCount()
        view.terminalDelegate = delegate
        view.setHostEventReceiver(count)
        if bracketed { view.feed(text: "\u{1b}[?2004h") }
        let text = "λ\n🐇"
        let paste = Array((bracketed ? "\u{1b}[200~λ\n🐇\u{1b}[201~" : "λ\r🐇").utf8)
        view.pasteText(text)
        view.pasteText(text)
        view.send(txt: "\r")
        #expect(delegate.sent == [paste, paste, [13]])
        #expect(count.value.snapshot() == 3)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(delegate.sent == [paste, paste, [13]])
        #expect(count.value.snapshot() == 3)
    }

    @Test(arguments: [false, true])
    func pasteDelegateCanSendInputWithoutRecursionOrHoldingTheTerminalLock(local: Bool) {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let delegate = RecordingDelegate()
        view.terminalDelegate = delegate
        let received = Locked([[UInt8]]())
        if local {
            view.inputSender.replaceDelivery { bytes in received.withLock { $0.append(bytes) } }
        }
        var depth = 0
        delegate.onSend = { source, data in
            let locked = source.terminal.terminalLock.isLockedByCurrentThread
            #expect(!locked)
            guard !locked else { return }
            #expect(depth == 0)
            depth += 1
            defer { depth -= 1 }
            received.withLock { $0.append(Array(data)) }
            if data.elementsEqual("x".utf8) {
                source.pasteText("y")
                source.send(txt: "\r")
            }
        }
        view.pasteText("x")
        let expected = ["x", "y", "\r"].map { Array($0.utf8) }
        #expect(received.snapshot() == expected)
        #expect(delegate.sent == (local ? Array(expected.prefix(2)) : expected))
    }

    @Test func backgroundProcessInputDoesNotWaitForTheMainQueue() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let input = view.inputSender
        let delivered = Locked([[UInt8]]())
        input.replaceDelivery { bytes in
            #expect(!Thread.isMainThread)
            delivered.withLock { $0.append(bytes) }
        }
        let beforeReturn = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                input.send(data: [97][...])
                input.send(data: [13][...])
                continuation.resume(returning: delivered.snapshot())
            }
        }
        #expect(beforeReturn == [[97], [13]])
    }

    @Test(arguments: [false, true])
    func pasteApprovalRechecksModeAndCanBeConsumedOnlyOnce(changeMode: Bool) throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let delegate = RecordingDelegate()
        let count = InputCount()
        view.terminalDelegate = delegate
        view.setHostEventReceiver(count)
        var decision: (@MainActor (Bool) -> Void)?
        view.textPasteApproval = (
            requirements: { _ in (bracketed: false, unbracketed: true) },
            confirm: { _, reply in decision = reply })
        view.pasteText("a")
        let reply = try #require(decision)
        #expect(delegate.sent.isEmpty)
        #expect(count.value.snapshot() == 0)
        if changeMode { view.feed(text: "\u{1b}[?2004h") }
        reply(true)
        reply(true)
        view.send(txt: "\r")
        let expected: [[UInt8]] = changeMode ? [[13]] : [[97], [13]]
        #expect(delegate.sent == expected)
        #expect(count.value.snapshot() == expected.count)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
        }
        #expect(condition())
    }

    @Test func cursorStyleDoesNotSendHostInput() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let delegate = RecordingDelegate()
        view.terminalDelegate = delegate

        for style in CursorStyle.allCases {
            view.setCursorStyle(style)
            #expect(view.terminalStateSnapshot().cursorStyle == style)
        }

        await Task.yield()
        #expect(delegate.sent.isEmpty)
    }

    @Test func navigationKeysUseNormalAndApplicationModes() async {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
        let delegate = RecordingDelegate()
        view.terminalDelegate = delegate

        for applicationMode in [false, true] {
            view.feed(text: applicationMode ? "\u{1b}[?1h" : "\u{1b}[?1l")
            delegate.sent.removeAll()
            view.sendKeyUp()
            view.sendKeyDown()
            view.sendKeyLeft()
            view.sendKeyRight()
            view.sendKeyHome()
            view.sendKeyEnd()
            await waitUntil { delegate.sent.count == 6 }

            let prefix = applicationMode ? "\u{1b}O" : "\u{1b}["
            #expect(delegate.sent == ["A", "B", "D", "C", "H", "F"].map {
                Array((prefix + $0).utf8)
            })
        }
    }
}
#endif
