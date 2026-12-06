// TextKit (AppKit, UIKit): the editors' layout and rendering. Elsewhere the portable editor draws with SwiftUI.
#if canImport(AppKit) || canImport(UIKit)
import Foundation

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

/// One row of a table too wide for its natural grid, drawn with its cells wrapped inside columns that fit the
/// editor (`.markdownTableRow` over the row's line).
///
/// WHY — a grid row is one line of text whose cells are moved onto their columns with kerns (`TableColumnLayout`), so a
/// cell can never wrap, and a table wider than the editor used to fall back to its raw Markdown. A wrapped row keeps
/// the same characters in the storage, laid out as ONE clipped line fragment as tall as the row and never drawn as
/// glyphs; the layout manager draws each cell's text itself, wrapped to its column, from the ranges kept here.
public final class MarkdownTableRow: NSObject {
  /// The row's index in its table (0 = the header). Part of equality, so two rows alike never merge into one run.
  public let index: Int
  /// Each column's trimmed cell content, relative to the start of the row's line (length 0: an empty cell).
  public let cells: [NSRange]
  /// Where each column's content starts, from the table's left edge.
  public let columns: [CGFloat]
  /// The width each column's content wraps to.
  public let widths: [CGFloat]
  /// Each column's alignment.
  public let alignments: [NSTextAlignment]
  /// The row's height: its tallest cell and the padding above and below.
  public let height: CGFloat
  /// The table's width (the trailing grid line).
  public let tableWidth: CGFloat

  public init(
    index: Int, cells: [NSRange], columns: [CGFloat], widths: [CGFloat], alignments: [NSTextAlignment],
    height: CGFloat, tableWidth: CGFloat
  ) {
    self.index = index
    self.cells = cells
    self.columns = columns
    self.widths = widths
    self.alignments = alignments
    self.height = height
    self.tableWidth = tableWidth
  }

  public override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? MarkdownTableRow else { return false }
    return index == other.index && cells == other.cells && columns == other.columns && widths == other.widths
      && alignments == other.alignments && height == other.height && tableWidth == other.tableWidth
  }

  public override var hash: Int {
    var hasher = Hasher()
    hasher.combine(index)
    hasher.combine(cells.count)
    hasher.combine(height)
    return hasher.finalize()
  }
}

/// The text and geometry of wrapped table cells, shared by the parser (which sizes the rows) and the layout manager
/// (which draws them): both must build the same string to agree on a row's height.
public enum MarkdownTableCells {
  /// Space above and below a row's text.
  public static let rowPadding: CGFloat = 5
  /// No column is squeezed below this while there is room.
  public static let minimumColumnWidth: CGFloat = 48

  #if canImport(AppKit)
    private static let drawing: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
  #else
    private static let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
  #endif

  /// A cell as it is drawn: `range` of `attributed` without its hidden Markdown marks and alignment kerns, wrapping
  /// by word. A link keeps its color and its URL (`.markdownTableLink`, never `.link`, which draws the system's style).
  public static func displayString(
    _ range: NSRange, in attributed: NSAttributedString, alignment: NSTextAlignment = .natural,
    codeFill: PlatformColor? = nil
  ) -> NSAttributedString {
    guard range.length > 0, NSMaxRange(range) <= attributed.length else { return NSAttributedString() }
    let cell = NSMutableAttributedString(attributedString: attributed.attributedSubstring(from: range))
    var hidden: [NSRange] = []
    cell.enumerateAttribute(.markdownSyntax, in: NSRange(location: 0, length: cell.length)) { value, run, _ in
      if value != nil { hidden.append(run) }
    }
    for run in hidden.reversed() { cell.deleteCharacters(in: run) }
    let whole = NSRange(location: 0, length: cell.length)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.alignment = alignment
    cell.addAttribute(.paragraphStyle, value: paragraph, range: whole)
    cell.removeAttribute(.kern, range: whole)
    if let codeFill {
      cell.enumerateAttribute(.markdownInlineCode, in: whole) { value, run, _ in
        if value != nil { cell.addAttribute(.backgroundColor, value: codeFill, range: run) }
      }
    }
    return cell
  }

  /// The height `cell` takes wrapped to `width`.
  public static func height(of cell: NSAttributedString, width: CGFloat) -> CGFloat {
    guard cell.length > 0 else { return 0 }
    let bounds = cell.boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude), options: drawing, context: nil)
    return ceil(bounds.height)
  }

  /// Draws `cell` wrapped inside `rect` (a flipped context, as both text views have).
  public static func draw(_ cell: NSAttributedString, in rect: CGRect) {
    guard cell.length > 0 else { return }
    cell.draw(with: rect, options: drawing, context: nil)
  }

  /// The link under `point` in `cell` drawn in `rect`, if any.
  public static func link(in cell: NSAttributedString, drawnIn rect: CGRect, at point: CGPoint) -> URL? {
    guard cell.length > 0, rect.contains(point) else { return nil }
    let storage = NSTextStorage(attributedString: cell)
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: rect.width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
    let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
    let glyph = layout.glyphIndex(for: local, in: container)
    guard glyph < layout.numberOfGlyphs,
      layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local)
    else { return nil }
    let value = storage.attribute(.markdownTableLink, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil)
    return (value as? URL) ?? (value as? String).flatMap { URL(string: $0) }
  }

  /// Column widths that fit `available`, as a browser lays a table out: every column gets at least its `minimum`
  /// (its longest word, so words stay whole where they can), and what is left goes to the columns in proportion to
  /// how much more their `natural` width asks for. When even the minimums don't fit, they shrink in proportion.
  public static func fittedWidths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat) -> [CGFloat] {
    guard natural.count == minimum.count, !natural.isEmpty, available > 0 else { return natural }
    if natural.reduce(0, +) <= available { return natural }
    // A point over the measured word: the cell's own layout rounds, and a word a hair wider than its column breaks.
    let floors = zip(natural, minimum).map { ceil(min($0, max($1, min($0, minimumColumnWidth)))) + 1 }
    let floorTotal = floors.reduce(0, +)
    if floorTotal >= available {
      return floors.map { floor($0 * available / floorTotal) }
    }
    // A column whose floor is past its natural width (the point added above) wants nothing more; a negative want
    // took room away from it, and `AtlasCore` broke as "AtlasCor / e" in a column a point too narrow.
    let wants = zip(natural, floors).map { max($0 - $1, 0) }
    let wantTotal = wants.reduce(0, +)
    guard wantTotal > 0 else { return floors }
    let extra = available - floorTotal
    return zip(floors, wants).map { floor($0 + extra * $1 / wantTotal) }
  }
}
#endif
