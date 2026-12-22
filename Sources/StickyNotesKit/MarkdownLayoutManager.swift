import AppKit

extension NSLayoutManager {
    /// The baseline of the line that holds the character, in the text container's coordinates.
    func baseline(atCharacter location: Int) -> CGFloat {
        let glyph = glyphIndexForCharacter(at: location)
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + self.location(forGlyphAt: glyph).y
    }
}

/// Draws what the styler marks but cannot paint with a text attribute: the tinted block behind
/// code, the bar beside a quote, the line of a horizontal rule and the rounded tint behind a code
/// span. All of it sits behind the text and is drawn from the layout the text already has, so
/// nothing is stored and nothing is laid out twice.
@MainActor final class MarkdownLayoutManager: NSLayoutManager {
    static var blockTint: NSColor {
        (Appearance.isDark ? NSColor.white : NSColor.black).withAlphaComponent(Appearance.isDark ? 0.09 : 0.055)
    }
    static var spanTint: NSColor {
        (Appearance.isDark ? NSColor.white : NSColor.black).withAlphaComponent(Appearance.isDark ? 0.14 : 0.08)
    }
    static var lineInk: NSColor {
        (Appearance.isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.35)
    }

    static let barWidth: CGFloat = 2.5
    static let barStep: CGFloat = 12

    nonisolated override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        // AppKit draws on the main thread; the layout manager is only not marked as such.
        nonisolated(unsafe) let manager = self
        MainActor.assumeIsolated { manager.drawBlocks(forGlyphRange: glyphsToShow, at: origin) }
    }

    private func drawBlocks(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        // A block is always drawn whole and the clip cuts it, because a rounded rectangle built
        // from only the lines being redrawn would have corners inside the block.
        storage.enumerateAttribute(.mdCodeBlock, in: characters, options: []) { value, part, _ in
            guard value != nil else { return }
            let run = wholeRun(of: .mdCodeBlock, at: part.location, in: storage)
            Self.blockTint.setFill()
            for rect in lineRects(for: run, origin: origin, fullWidth: true, merged: true) {
                NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            }
        }
        storage.enumerateAttribute(.mdQuoteDepth, in: characters, options: []) { value, part, _ in
            guard let depth = value as? Int, depth > 0 else { return }
            let run = withoutLeadingHidden(wholeRun(of: .mdQuoteDepth, at: part.location, in: storage), in: storage)
            Self.lineInk.setFill()
            for rect in lineRects(for: run, origin: origin, fullWidth: false, merged: true) {
                for level in 0..<depth {
                    NSBezierPath(
                        roundedRect: NSRect(
                            x: rect.minX + CGFloat(level) * Self.barStep, y: rect.minY, width: Self.barWidth, height: rect.height),
                        xRadius: Self.barWidth / 2, yRadius: Self.barWidth / 2
                    ).fill()
                }
            }
        }
        storage.enumerateAttribute(.mdRule, in: characters, options: []) { value, run, _ in
            guard value != nil, storage.attribute(.mdHidden, at: run.location, effectiveRange: nil) != nil else { return }
            Self.lineInk.setFill()
            for rect in lineRects(for: run, origin: origin, fullWidth: true, merged: false) {
                NSRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1).fill()
            }
        }
        storage.enumerateAttribute(.mdInlineCode, in: characters, options: []) { value, run, _ in
            guard value != nil else { return }
            Self.spanTint.setFill()
            let font = storage.attribute(.font, at: run.location, effectiveRange: nil) as? NSFont
            for rect in glyphRects(for: run, font: font, origin: origin) {
                NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: 0), xRadius: 3, yRadius: 3).fill()
            }
        }
    }

    private func wholeRun(of key: NSAttributedString.Key, at location: Int, in storage: NSTextStorage) -> NSRange {
        var whole = NSRange(location: location, length: 0)
        _ = storage.attribute(key, at: location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
        return whole
    }

    /// A hidden marker at the start of a line is laid out at the end of the line above, so a
    /// block that begins with one would seem to begin a line too early.
    private func withoutLeadingHidden(_ run: NSRange, in storage: NSTextStorage) -> NSRange {
        var hidden = NSRange(location: run.location, length: 0)
        guard storage.attribute(.mdHidden, at: run.location, longestEffectiveRange: &hidden, in: run) != nil,
              hidden.length < run.length else { return run }
        return NSRange(location: NSMaxRange(hidden), length: run.length - hidden.length)
    }

    /// The line fragments of `characters`, in the view's coordinates, joined into one rectangle
    /// when `merged`, so that the lines of a block read as one.
    private func lineRects(for characters: NSRange, origin: NSPoint, fullWidth: Bool, merged: Bool) -> [NSRect] {
        let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var rects: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { rect, _, container, _, _ in
            let x = fullWidth ? origin.x : origin.x + container.lineFragmentPadding
            let width = fullWidth ? container.size.width : max(0, container.size.width - container.lineFragmentPadding)
            let moved = NSRect(x: x, y: rect.minY + origin.y, width: width, height: rect.height)
            if merged, let last = rects.last, abs(last.maxY - moved.minY) < 1 {
                rects[rects.count - 1] = last.union(moved)
            } else {
                rects.append(moved)
            }
        }
        return rects
    }

    /// The rectangles that the glyphs of `characters` take on each line they are set on: as high
    /// as the font, because the line's extra height is all above the text.
    private func glyphRects(for characters: NSRange, font: NSFont?, origin: NSPoint) -> [NSRect] {
        let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var rects: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, container, lineGlyphs, _ in
            let part = NSIntersectionRange(lineGlyphs, glyphs)
            guard part.length > 0 else { return }
            var rect = self.boundingRect(forGlyphRange: part, in: container)
            guard !rect.isEmpty else { return }
            if let font {
                rect.origin.y = fragment.minY + self.location(forGlyphAt: part.location).y - font.ascender
                rect.size.height = font.ascender - font.descender
            }
            rect.origin.x += origin.x
            rect.origin.y += origin.y
            rects.append(rect)
        }
        return rects
    }
}
