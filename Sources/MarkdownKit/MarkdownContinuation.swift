import Foundation

extension MarkdownParser {
  // MARK: - Smart-newline continuation for list items / quotes (used by the editors' Return)

  /// Given a line (without its trailing newline), returns the marker to prepend to
  /// the next line — ordered-list numbers are incremented, task checkboxes keep
  /// their state — or nil if the line is not a list item. `empty` is true when the
  /// line holds only the marker; the editor then removes the marker on Return
  /// (exits the list) instead of continuing it.
  public struct ListContinuation: Equatable {
    public let marker: String
    public let empty: Bool
  }

  public static func listContinuation(for line: String) -> ListContinuation? {
    // Task item FIRST: "- [x] text" also matches the plain bullet pattern below.
    if let m = match(line, pattern: "^([ \\t]*)([-*+])([ \\t]+)(\\[[ xX]\\])([ \\t]+)(.*)$") {
      let marker = m[1] + m[2] + m[3] + m[4] + m[5]
      return ListContinuation(
        marker: marker, empty: m[6].trimmingCharacters(in: .whitespaces).isEmpty)
    }
    if let m = match(line, pattern: "^([ \\t]*)(\\d+)([.)])([ \\t]+)(.*)$") {
      let n = Int(m[2]) ?? 0
      let marker = m[1] + String(n + 1) + m[3] + m[4]
      return ListContinuation(
        marker: marker, empty: m[5].trimmingCharacters(in: .whitespaces).isEmpty)
    }
    if let m = match(line, pattern: "^([ \\t]*)([-*+])([ \\t]+)(.*)$") {
      let marker = m[1] + m[2] + m[3]
      return ListContinuation(
        marker: marker, empty: m[4].trimmingCharacters(in: .whitespaces).isEmpty)
    }
    return nil
  }

  /// Given a line (without its trailing newline), returns the quote marker to
  /// prepend to the next line when the line is a blockquote ("> "), preserving
  /// any leading indentation. `empty` is true when the line holds only the quote
  /// marker ("> "); the editor then removes the marker on Return (exits the
  /// quote) instead of continuing it.
  public static func quoteContinuation(for line: String) -> ListContinuation? {
    if let m = match(line, pattern: "^([ \\t]*)(>+)([ \\t]*)(.*)$") {
      let marker = m[1] + m[2] + (m[3].isEmpty ? " " : m[3])
      return ListContinuation(
        marker: marker, empty: m[4].trimmingCharacters(in: .whitespaces).isEmpty)
    }
    return nil
  }
}
