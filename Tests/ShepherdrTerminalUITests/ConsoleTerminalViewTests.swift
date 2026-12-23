import AppKit
import Testing
import SwiftTerm
@testable import ShepherdrCore
@testable import ShepherdrTerminalUI

@MainActor
struct ConsoleTerminalViewTests {
    private final class Recorder: TerminalViewDelegate {
        var sent: [UInt8] = []
        func send(source: SwiftTerm.TerminalView, data: ArraySlice<UInt8>) { sent += data }
        func sizeChanged(source: SwiftTerm.TerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: SwiftTerm.TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: SwiftTerm.TerminalView, directory: String?) {}
        func scrolled(source: SwiftTerm.TerminalView, position: Double) {}
        func clipboardCopy(source: SwiftTerm.TerminalView, content: Data) {}
        func rangeChanged(source: SwiftTerm.TerminalView, startY: Int, endY: Int) {}
    }

    private func key(_ code: UInt16, _ characters: String, ignoring: String? = nil,
                     _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: ignoring ?? characters,
                         isARepeat: false, keyCode: code)!
    }

    @Test func lineKeysEditAsInMacTextFields() {
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        #expect(ConsoleTerminalView.sequence(for: key(123, "\u{F702}", arrows.union(.option))) == [27, 98])
        #expect(ConsoleTerminalView.sequence(for: key(124, "\u{F703}", arrows.union(.option))) == [27, 102])
        #expect(ConsoleTerminalView.sequence(for: key(51, "\u{7F}", .option)) == [27, 127])
        #expect(ConsoleTerminalView.sequence(for: key(36, "\r", .shift)) == [27, 13])
        #expect(ConsoleTerminalView.sequence(for: key(36, "\r", .option)) == [27, 13])
        #expect(ConsoleTerminalView.sequence(for: key(36, "\r", [])) == nil)
        // ⌘← and ⌘→ go to the start and end of the line, ⌘⌫ and ⌘⌦ delete to them.
        #expect(ConsoleTerminalView.sequence(for: key(123, "\u{F702}", arrows.union(.command))) == [1])
        #expect(ConsoleTerminalView.sequence(for: key(124, "\u{F703}", arrows.union(.command))) == [5])
        #expect(ConsoleTerminalView.sequence(for: key(51, "\u{7F}", .command)) == [21])
        #expect(ConsoleTerminalView.sequence(for: key(117, "\u{F728}", [.function, .command])) == [11])
        #expect(ConsoleTerminalView.sequence(for: key(123, "\u{F702}", arrows.union([.command, .shift]))) == nil)
    }

    @Test func shiftArrowsReachTheProgramAsXtermSendsThem() {
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad, .shift]
        #expect(ConsoleTerminalView.sequence(for: key(126, "\u{F700}", arrows)) == Array("\u{1b}[1;2A".utf8))
        #expect(ConsoleTerminalView.sequence(for: key(125, "\u{F701}", arrows)) == Array("\u{1b}[1;2B".utf8))
        #expect(ConsoleTerminalView.sequence(for: key(124, "\u{F703}", arrows)) == Array("\u{1b}[1;2C".utf8))
        #expect(ConsoleTerminalView.sequence(for: key(123, "\u{F702}", arrows)) == Array("\u{1b}[1;2D".utf8))
        // Plain arrows stay SwiftTerm's, which follows the program's cursor-key mode.
        #expect(ConsoleTerminalView.sequence(for: key(126, "\u{F700}", [.function, .numericPad])) == nil)
    }

    private func typed(_ code: UInt16, _ character: String, _ flags: NSEvent.ModifierFlags, reports: Bool) -> String? {
        ConsoleTerminalView.sequence(for: key(code, character, flags), keyReports: reports)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    @Test(arguments: [true, false]) func keysThatMoveCarryTheirModifiersWhateverTheProgramReads(reports: Bool) {
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        #expect(typed(126, "\u{F700}", arrows.union(.control), reports: reports) == "\u{1b}[1;5A")
        #expect(typed(126, "\u{F700}", arrows.union(.option), reports: reports) == "\u{1b}[1;3A")
        #expect(typed(123, "\u{F702}", arrows.union([.option, .shift]), reports: reports) == "\u{1b}[1;4D")
        #expect(typed(124, "\u{F703}", arrows.union([.control, .shift]), reports: reports) == "\u{1b}[1;6C")
        #expect(typed(115, "\u{F729}", [.function, .shift], reports: reports) == "\u{1b}[1;2H")
        #expect(typed(119, "\u{F72B}", [.function, .control], reports: reports) == "\u{1b}[1;5F")
        #expect(typed(117, "\u{F728}", [.function, .control], reports: reports) == "\u{1b}[3;5~")
        #expect(typed(116, "\u{F72C}", [.function, .control], reports: reports) == "\u{1b}[5;5~")
        #expect(typed(121, "\u{F72D}", [.function, .option], reports: reports) == "\u{1b}[6;3~")
        // Caps Lock is no modifier.
        #expect(typed(123, "\u{F702}", arrows.union([.shift, .capsLock]), reports: reports) == "\u{1b}[1;2D")
    }

    @Test func controlKeysReachAgentsAsKeyReports() {
        #expect(typed(36, "\r", .control, reports: true) == "\u{1b}[13;5u")
        #expect(typed(76, "\u{3}", [.control, .numericPad], reports: true) == "\u{1b}[13;5u")
        #expect(typed(36, "\r", [.control, .shift], reports: true) == "\u{1b}[13;6u")
        #expect(typed(51, "\u{7F}", .control, reports: true) == "\u{1b}[127;5u")
        #expect(typed(44, "/", .control, reports: true) == "\u{1b}[47;5u")
        // "/" is Shift-7 on a Spanish keyboard: still Control-/.
        #expect(typed(26, "/", [.control, .shift], reports: true) == "\u{1b}[47;5u")
        #expect(typed(27, "-", .control, reports: true) == "\u{1b}[45;5u")
        // Shift-Return and Option-Return stay the new line every agent reads.
        #expect(typed(36, "\r", .shift, reports: true) == "\u{1b}\r")
        #expect(typed(36, "\r", [.option, .shift], reports: true) == "\u{1b}\r")
        // SwiftTerm sends these control characters itself, and ⌘ belongs to the menus.
        for (code, character) in [(8, "c"), (30, "]"), (33, "["), (49, " ")] as [(UInt16, String)] {
            #expect(typed(code, character, .control, reports: true) == nil)
        }
        #expect(typed(36, "\r", [.command, .control], reports: true) == nil)
    }

    @Test func controlKeysReachOtherProgramsAsPlainTerminalsSendThem() {
        #expect(typed(36, "\r", .control, reports: false) == "\r")
        #expect(typed(36, "\r", [.control, .option], reports: false) == "\u{1b}\r")
        #expect(typed(51, "\u{7F}", .control, reports: false) == "\u{8}")
        #expect(typed(44, "/", .control, reports: false) == "\u{1f}")
        #expect(typed(18, "1", .control, reports: false) == nil)
    }

    @Test func optionTypesWhatTheKeyboardLayoutGives() {
        // Spanish layout: Option-2 is "@" and Option-3 is "#".
        #expect(ConsoleTerminalView.sequence(for: key(19, "@", ignoring: "2", .option)) == nil)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .titled,
                              backing: .buffered, defer: true)
        let view = ConsoleTerminalView(frame: window.contentLayoutRect)
        window.contentView = view
        view.optionAsMetaKey = false
        let recorder = Recorder()
        view.terminalDelegate = recorder
        view.keyDown(with: key(19, "@", ignoring: "2", .option))
        view.keyDown(with: key(20, "#", ignoring: "3", .option))
        #expect(recorder.sent == Array("@#".utf8))
    }

    @Test func droppedFilesAndImagesBecomeFiles() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ShepherdrTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("drop test.txt")
        try Data("hi".utf8).write(to: file)
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        #expect(ConsoleTerminalView.canTakeFiles(from: pasteboard))
        #expect(ConsoleTerminalView.files(from: pasteboard) == [file])
        // An image without a file is saved as a PNG.
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus(); NSColor.green.setFill(); NSRect(x: 0, y: 0, width: 4, height: 4).fill(); image.unlockFocus()
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        #expect(ConsoleTerminalView.canTakeFiles(from: pasteboard))
        let saved = try #require(ConsoleTerminalView.files(from: pasteboard).first)
        #expect(saved.pathExtension == "png")
        #expect(NSImage(contentsOf: saved) != nil)
        try? FileManager.default.removeItem(at: saved)
        pasteboard.clearContents()
        pasteboard.setString("just text", forType: .string)
        #expect(!ConsoleTerminalView.canTakeFiles(from: pasteboard))
    }

    @Test func framesArePaintedWithoutWaitingForSwiftTerm() {
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.show(TerminalFrame(bytes: Data("hello".utf8), columns: 40, rows: 10, isFull: false))
        let terminal = view.getTerminal()
        #expect(terminal.cols == 40 && terminal.rows == 10)
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "hello")
        // Nothing is left for SwiftTerm's delayed pass to paint.
        #expect(terminal.getUpdateRange() == nil)
    }

    @Test func clicksShepherdrDoesNotTakeReachTheProgram() {
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        let recorder = Recorder()
        view.terminalDelegate = recorder
        var clicks: [String] = []
        view.onClick = { column, row in clicks.append("\(column),\(row)") }
        let screen = "\u{1b}[1;1HFix the bug in main\u{1b}[3;1H❯ 1. Yes\u{1b}[4;1H  2. No"
        view.show(TerminalFrame(bytes: Data(screen.utf8), columns: 40, rows: 10, isFull: true))
        let size = view.cellSize
        func point(_ column: Int, _ row: Int) -> NSPoint {
            NSPoint(x: (CGFloat(column) + 0.5) * size.width, y: view.bounds.height - (CGFloat(row) + 0.5) * size.height)
        }
        // A word of the prompt: the program decides, such as Claude Code in full screen moving its cursor there.
        view.clicked(at: point(8, 0), count: 1, modifiers: [])
        #expect(clicks == ["8,0"])
        // A menu option is chosen with the arrow keys, which every agent reads; the program gets no click.
        view.clicked(at: point(4, 3), count: 1, modifiers: [])
        #expect(clicks == ["8,0"] && recorder.sent == [27, 91, 66])
        // With a modifier, the click stays Shepherdr's, as for selecting.
        view.clicked(at: point(8, 0), count: 1, modifiers: .shift)
        view.clicked(at: point(8, 0), count: 1, modifiers: .command)
        #expect(clicks == ["8,0"])
    }

    @Test func resizesLeaveNoStaleHistoryToScrollInto() {
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.getTerminal().changeHistorySize(0)
        // Herdr paints whole screens with the cursor at the bottom; a smaller one pushes rows out.
        let rows = (1...10).map { "\u{1b}[\($0);1Hrow \($0)" }.joined()
        view.show(TerminalFrame(bytes: Data(rows.utf8), columns: 40, rows: 10, isFull: true))
        view.show(TerminalFrame(bytes: Data("\u{1b}[6;1H\u{1b}[2Klive".utf8), columns: 40, rows: 6, isFull: false))
        #expect(!view.canScroll)
        // Scrolling must not leave live output out of sight behind rows from before the resize.
        view.scrollUp(lines: 3)
        #expect(view.getTerminal().getLine(row: 5)?.translateToString(trimRight: true) == "live")
    }

    @Test func theWheelScrollsWholeLinesAtMostOnceAFrame() async throws {
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        var sent: [String] = []
        view.onScroll = { up, lines, _, _ in sent.append("\(up ? "up" : "down") \(lines)") }
        view.scroll(lines: 0.4, startsGesture: true)
        #expect(sent.isEmpty)
        // A whole line goes at once; what follows within the frame waits for it to end.
        view.scroll(lines: 0.7)
        view.scroll(lines: 2.5)
        view.scroll(lines: 0.5)
        #expect(sent == ["up 1"])
        try await Task.sleep(for: .milliseconds(60))
        #expect(sent == ["up 1", "up 3"])
        // Turning the other way drops what was left of the other direction.
        view.scroll(lines: -1.2)
        try await Task.sleep(for: .milliseconds(60))
        #expect(sent == ["up 1", "up 3", "down 1"])
    }

    @Test func theWheelTurnsAtTheCellUnderThePointer() async throws {
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.show(TerminalFrame(bytes: Data("\u{1b}[2J".utf8), columns: 20, rows: 8, isFull: true))
        var sent: [String] = []
        view.onScroll = { up, lines, column, row in sent.append("\(up ? "up" : "down") \(lines) at \(column),\(row)") }
        let cell = view.cellSize
        // Points run up from the bottom of the view; rows count down from its top.
        let point = NSPoint(x: cell.width * 7.5, y: view.bounds.height - cell.height * 3.5)
        let under = view.nearestCell(to: point)
        #expect(under.row == 3 && under.column == 7)
        // In the margin past the last whole cell, the nearest cell.
        let corner = view.nearestCell(to: NSPoint(x: view.bounds.width - 1, y: 1))
        #expect(corner.row == 7 && corner.column == 19)
        view.scroll(lines: 2, at: under, startsGesture: true)
        #expect(sent == ["up 2 at 7,3"])
        // Without a pointer, the middle of the screen.
        try await Task.sleep(for: .milliseconds(60))
        view.scroll(lines: -1)
        #expect(sent == ["up 2 at 7,3", "down 1 at 10,4"])
    }

    @Test func framesSkipSynchronizedOutput() {
        let frame = Data("\u{1b}[?2026h\u{1b}[?25l\u{1b}[5;1Hspin\u{1b}[?2026l\u{1b}[?2026".utf8)
        #expect(ConsoleTerminalView.pieces(frame) == [.bytes(Array("\u{1b}[?25l\u{1b}[5;1Hspin\u{1b}[?2026".utf8))])
        // A frame that changes one row repaints that row only.
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.show(TerminalFrame(bytes: Data("\u{1b}[?2026h\u{1b}[2J\u{1b}[1;1Hfull\u{1b}[?2026l".utf8), columns: 40, rows: 10, isFull: true))
        view.getTerminal().clearUpdateRange()
        view.getTerminal().feed(text: "\u{1b}[?2026h\u{1b}[5;1Hspin\u{1b}[?2026l")
        #expect(view.getTerminal().getUpdateRange().map { [$0.0, $0.1] } == [0, 9])
        view.getTerminal().clearUpdateRange()
        guard case .bytes(let spun) = ConsoleTerminalView.pieces(Data("\u{1b}[?2026h\u{1b}[5;1Hspun\u{1b}[?2026l".utf8)).first else {
            Issue.record("The frame lost its bytes")
            return
        }
        view.getTerminal().feed(byteArray: spun)
        #expect(view.getTerminal().getUpdateRange().map { [$0.0, $0.1] } == [4, 4])
    }

    @Test func linksCoverOnlyTheirText() {
        func link(_ url: String) -> String { "\u{1b}]8;;\(url)\u{1b}\\" }
        let close = "\u{1b}]8;;\u{1b}\\"
        #expect(ConsoleTerminalView.pieces(Data("a\(link("https://x"))b\(close)c".utf8))
                == [.bytes([97]), .link(";https://x"), .bytes([98]), .link(nil), .bytes([99])])
        let view = ConsoleTerminalView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.getTerminal().changeHistorySize(0)
        view.show(TerminalFrame(bytes: Data("\u{1b}[2J\u{1b}[1;1Hsee \(link("https://a"))tam-os#1\(close) and \(link("https://b"))notes\(close).".utf8),
                                columns: 40, rows: 5, isFull: true))
        // Herdr closes a link after moving to its next change, here two rows down.
        view.show(TerminalFrame(bytes: Data("\(close)\u{1b}[1;5H\(link("https://c"))tam-os#2\u{1b}[3;1H\(close)x".utf8),
                                columns: 40, rows: 5, isFull: false))
        let terminal = view.getTerminal()
        func linked(_ row: Int) -> String {
            (0..<terminal.cols).map { column in
                (terminal.getCharData(col: column, row: row)?.getPayload() as? String).map { String($0.last!) } ?? "_"
            }.joined()
        }
        #expect(terminal.getLine(row: 0)?.translateToString(trimRight: true) == "see tam-os#2 and notes.")
        #expect(linked(0) == "____cccccccc_____bbbbb" + String(repeating: "_", count: 18))
        #expect(linked(1) == String(repeating: "_", count: 40))
        #expect(linked(2) == String(repeating: "_", count: 40))
    }
}
