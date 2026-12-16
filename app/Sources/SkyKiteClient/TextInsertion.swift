import Foundation

/// AX ranges are UTF-16 offsets. Never guess a caret or overwrite an entire
/// field when the selection is unavailable. A failed write can be a timeout.
enum TextInsertion {
    static func replacing(_ before: String, range: NSRange, with text: String) -> String? {
        let count = before.utf16.count
        guard range.location >= 0, range.location <= count,
              range.length >= 0, range.length <= count - range.location,
              let selection = Range(range, in: before),
              (selection.lowerBound == before.endIndex || before.indices.contains(selection.lowerBound)),
              (selection.upperBound == before.endIndex || before.indices.contains(selection.upperBound)) else { return nil }
        return before.replacingCharacters(in: selection, with: text)
    }

    static func verify(expected: String, write: () -> Bool, read: () -> String?) -> Bool {
        guard write() else { return false }
        return read() == expected
    }
}
