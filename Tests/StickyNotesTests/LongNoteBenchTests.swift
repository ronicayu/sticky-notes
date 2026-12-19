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

    private func milliseconds(_ body: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        body()
        return (CFAbsoluteTimeGetCurrent() - start) * 1000
    }

    private func typeCharacter(into editor: MarkdownEditorController, at location: Int) {
        let range = NSRange(location: location, length: 0)
        editor.textView.setSelectedRange(range)
        _ = editor.textView.shouldChangeText(in: range, replacementString: "x")
        editor.textStorage.replaceCharacters(in: range, with: "x")
        editor.textView.setSelectedRange(NSRange(location: location + 1, length: 0))
        editor.textView.didChangeText()
    }

    func testBenchmarkKeystrokeInA2000LineNote() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["STICKY_BENCH"] == "1", "set STICKY_BENCH=1 to run")
        let text = Self.longNote()
        let editor = MarkdownEditorController(text: text, store: NoteStore(rootURL: root), clock: ManualClock(), options: .note)
        let ns = text as NSString
        var samples: [String: [Double]] = [:]
        for (label, needle) in [("prose", "Some **bold**"), ("checklist", "task 60.5"), ("nested item", "deeper bullet")] {
            let found = ns.range(of: needle, range: NSRange(location: ns.length / 2, length: ns.length - ns.length / 2))
            XCTAssertNotEqual(found.location, NSNotFound, needle)
            let spot = found.location + 3
            for offset in 0..<15 { samples[label, default: []].append(milliseconds { typeCharacter(into: editor, at: spot + offset) }) }
        }
        let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
        for (label, values) in samples.sorted(by: { $0.key < $1.key }) {
            print("  \(lineCount) lines, keystroke in \(label): median", String(format: "%.1f", values.sorted()[values.count / 2]), "ms")
        }
        print("  full restyles:", editor.restyler.fullCount, "incremental:", editor.restyler.incrementalCount)
    }
}
