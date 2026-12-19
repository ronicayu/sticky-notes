import AppKit
import UniformTypeIdentifiers

/// Files pasted or dropped into a note.
///
/// They live in an `attachments/` folder beside `notes/`, and notes reference
/// them with a path relative to the note's own directory (`../attachments/x.png`).
/// That is what a Markdown link means to Obsidian, so a vault note renders the
/// image there too rather than showing a broken link.
enum Attachments {
    static let directoryName = "attachments"

    /// Where attachments for `store` are kept, created on demand.
    static func directory(for store: NoteStore) -> URL {
        let url = store.rootURL.appendingPathComponent(directoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The reference to write into a note body, relative to `notes/`.
    static func relativePath(fileName: String) -> String {
        "../\(directoryName)/\(fileName)"
    }

    /// Resolve a note-relative reference back to a file on disk. Absolute
    /// paths and URLs are returned untouched.
    static func resolve(_ reference: String, for store: NoteStore) -> URL? {
        if let url = URL(string: reference), url.scheme != nil { return url }
        // The reference came out of a markdown link, where spaces and
        // parentheses are percent-escaped. Decode only when the literal path
        // isn't already a file — a name can legitimately contain "%20".
        func resolved(_ path: String) -> URL {
            path.hasPrefix("/")
                ? URL(fileURLWithPath: path)
                : URL(fileURLWithPath: path, relativeTo: store.activeURL).standardizedFileURL
        }
        let literal = resolved(reference)
        if FileManager.default.fileExists(atPath: literal.path) { return literal }
        guard let decoded = reference.removingPercentEncoding, decoded != reference else { return literal }
        return resolved(decoded)
    }

    /// Write image data next to the notes and return the reference to insert.
    /// Returns nil when the data can't be written, so the caller can fall back
    /// to a normal paste rather than silently dropping the image.
    static func save(imageData: Data, fileExtension: String, for store: NoteStore, now: Date = Date()) -> String? {
        let directory = directory(for: store)
        let name = uniqueName(extension: fileExtension, in: directory, now: now)
        let destination = directory.appendingPathComponent(name)
        do {
            try imageData.write(to: destination, options: .atomic)
        } catch {
            return nil
        }
        return relativePath(fileName: name)
    }

    /// Copy a file the user dropped in, keeping its original name when that
    /// name is still free.
    static func copy(fileAt source: URL, for store: NoteStore, now: Date = Date()) -> String? {
        let directory = directory(for: store)
        var name = source.lastPathComponent
        if name.isEmpty || FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = uniqueName(extension: source.pathExtension.isEmpty ? "dat" : source.pathExtension,
                              in: directory, now: now)
        }
        do {
            try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(name))
        } catch {
            return nil
        }
        return relativePath(fileName: name)
    }

    /// Markdown for an image reference, or a plain link for anything else —
    /// an `![](…)` pointing at a PDF renders as a broken image in Obsidian.
    static func markdown(for reference: String, isImage: Bool) -> String {
        let name = (reference as NSString).lastPathComponent
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let destination = linkDestination(reference)
        return isImage ? "![\(name)](\(destination))" : "[\(name)](\(destination))"
    }

    /// A bare space or paren in the destination stops it being a link at
    /// all — here and in Obsidian. Dropped files keep their original name,
    /// so we can't assume it's clean.
    static func linkDestination(_ reference: String) -> String {
        reference.addingPercentEncoding(withAllowedCharacters: destinationAllowed) ?? reference
    }

    private static let destinationAllowed = CharacterSet.urlPathAllowed
        .subtracting(CharacterSet(charactersIn: "()"))

    /// Handle a paste that carries a file or an image. Returns the markdown to
    /// insert, or nil when the pasteboard holds nothing worth saving — in
    /// which case the caller should paste normally.
    static func handlePaste(_ pasteboard: NSPasteboard, for store: NoteStore) -> String? {
        // A dragged or copied file: keep the original, including its name.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let fileURL = urls.first(where: { $0.isFileURL }) {
            guard let reference = copy(fileAt: fileURL, for: store) else { return nil }
            return markdown(for: reference, isImage: isImageExtension(fileURL.pathExtension))
        }

        // Cells and styled text that a program also copies as a picture of themselves: the text
        // is what was meant. A picture alone, or a file, is pasted as one.
        // A browser's "Copy Image" also puts the picture's address there, which is no text.
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty, !isOnlyAURL(text) {
            return nil
        }

        // Raw image data — a screenshot, or a copy out of another app. Prefer
        // PNG, which is lossless and what macOS screenshots already are.
        guard pasteboard.canReadObject(forClasses: [NSImage.self], options: nil) else { return nil }
        if let png = pasteboard.data(forType: .png),
           let reference = save(imageData: png, fileExtension: "png", for: store) {
            return markdown(for: reference, isImage: true)
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
           let reference = save(imageData: png, fileExtension: "png", for: store) {
            return markdown(for: reference, isImage: true)
        }
        return nil
    }

    private static func isOnlyAURL(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isWhitespace }), let url = URL(string: text) else { return false }
        return url.scheme != nil && url.host != nil
    }

    static func isImageExtension(_ ext: String) -> Bool {
        guard let type = UTType(filenameExtension: ext.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    /// Timestamped names read well in a file listing and sort chronologically.
    /// A counter breaks ties within the same second.
    private static func uniqueName(extension ext: String, in directory: URL, now: Date) -> String {
        let stamp = nameFormatter.string(from: now)
        let fm = FileManager.default
        var candidate = "\(stamp).\(ext)"
        var counter = 2
        while fm.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = "\(stamp)-\(counter).\(ext)"
            counter += 1
        }
        return candidate
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
