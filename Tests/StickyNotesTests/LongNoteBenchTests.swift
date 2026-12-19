import AppKit
import XCTest
@testable import StickyNotesKit

/// What one typed character costs in a 2,000-line note that mixes headings,
/// prose, a fenced block, a long checklist and nested lists. Prints the times;
/// skipped unless `STICKY_BENCH=1` is set.
@MainActor final class LongNoteBenchTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LongNoteBench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    static func longNote(lines: Int = 2000) -> String {
        var out: [String] = ["---", "tags: [bench]", "---", "", "# Long note", ""]
        out += ["```swift", "- not a list", "let x = 1", "```", ""]
        var section = 0
        while out.count < lines {
            out.append("## Section \(section)")
            out.append("")
            out.append("Some **bold** and *italic* with a [link](https://example.com/\(section)) and `code`, see [[Note \(section)]].")
            out.append("")
            for item in 0..<12 { out.append("- [ ] task \(section).\(item) with **emphasis**") }
            out.append("")
            out.append("1. first")
            out.append("\t- nested bullet")
            out.append("\t\t- deeper bullet with `code`")
            out.append("2. second")
            out.append("3. third")
            out.append("")
            section += 1
        }
        return out.joined(separator: "\n")
    }

    /// Time spent on this thread, in milliseconds. Wall time on a busy Mac says more about the
    /// Mac than about the code, and every key here runs on the main thread.
    private func milliseconds(_ body: () -> Void) -> Double {
        func cpu() -> Double {
            var spec = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec)
            return Double(spec.tv_sec) * 1000 + Double(spec.tv_nsec) / 1_000_000
        }
        let start = cpu()
        body()
        return cpu() - start
    }

    private func typeCharacter(into editor: MarkdownEditorController, at location: Int) {
        let range = NSRange(location: location, length: 0)
        editor.textView.setSelectedRange(range)
        _ = editor.textView.shouldChangeText(in: range, replacementString: "x")
        editor.textStorage.replaceCharacters(in: range, with: "x")
        editor.textView.setSelectedRange(NSRange(location: location + 1, length: 0))
        editor.textView.didChangeText()
    }

    private func median(_ values: [Double]) -> String { String(format: "%.1f", values.sorted()[values.count / 2]) }

    private func place(_ editor: MarkdownEditorController, after needle: String, in text: NSString, from start: Int) -> Int {
        let found = text.range(of: needle, range: NSRange(location: start, length: text.length - start))
        XCTAssertNotEqual(found.location, NSNotFound, needle)
        editor.textView.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
        return NSMaxRange(found)
    }

    /// Typing, the arrow key that crosses chunks, Return, and Tab with Shift-Tab, at a width
    /// where lines wrap. Medians of 21 presses each, in CPU time of the main thread.
    func testBenchmarkKeysInA2000LineNote() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STICKY_BENCH"] == "1", "set STICKY_BENCH=1 to run")
        let text = Self.longNote()
        let editor = MarkdownEditorController(text: text, store: NoteStore(rootURL: root), clock: ManualClock(), options: .note)
        editor.textView.setFrameSize(NSSize(width: 320, height: 100))
        editor.textView.layoutManager?.ensureLayout(for: editor.textView.textContainer!)
        let ns = text as NSString
        let half = ns.length / 2
        var samples: [String: [Double]] = [:]

        for (label, needle) in [("type in prose", "Some **bold**"), ("type in checklist", "task 60.5"), ("type in nested item", "deeper bullet")] {
            let spot = place(editor, after: needle, in: ns, from: half)
            for offset in 0..<21 { samples[label, default: []].append(milliseconds { typeCharacter(into: editor, at: spot + offset) }) }
        }

        _ = place(editor, after: "task 50.0", in: ns, from: 0)
        let startOfDown = editor.textView.selectedRange().location
        for _ in 0..<21 { samples["down", default: []].append(milliseconds { editor.textView.moveDown(nil) }) }
        XCTAssertGreaterThan(editor.textView.selectedRange().location, startOfDown + 200, "the caret did not move down")

        let current = editor.textView.string as NSString
        _ = place(editor, after: "task 60.0", in: current, from: 0)
        for _ in 0..<21 {
            samples["return in checklist", default: []].append(milliseconds {
                _ = editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            })
            editor.textView.setSelectedRange(NSRange(location: editor.textView.selectedRange().location, length: 0))
        }

        let again = editor.textView.string as NSString
        _ = place(editor, after: "task 70.5", in: again, from: 0)
        for _ in 0..<21 {
            samples["tab"] = (samples["tab"] ?? []) + [milliseconds {
                _ = editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertTab(_:)))
            }]
            samples["shift-tab"] = (samples["shift-tab"] ?? []) + [milliseconds {
                _ = editor.textView(editor.textView, doCommandBy: #selector(NSResponder.insertBacktab(_:)))
            }]
        }

        let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
        for (label, values) in samples.sorted(by: { $0.key < $1.key }) {
            print("  BENCH \(lineCount) lines, \(label): median", median(values), "ms")
        }
        print("  BENCH full restyles:", editor.restyler.fullCount, "incremental:", editor.restyler.incrementalCount)
    }
}
