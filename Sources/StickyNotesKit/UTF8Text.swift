import Foundation

enum UTF8Text {
    static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The text of UTF-8 bytes without a leading byte-order mark, or nil when the bytes are not
    /// UTF-8. `String(data:encoding:)` drops the mark on some macOS versions and keeps it on
    /// others, so the mark is removed here and the rest is decoded by the standard library.
    static func decode(_ data: Data) -> String? {
        let body = data.starts(with: byteOrderMark) ? data.dropFirst(byteOrderMark.count) : data[...]
        let text = String(decoding: body, as: UTF8.self)
        return text.utf8.elementsEqual(body) ? text : nil
    }
}
