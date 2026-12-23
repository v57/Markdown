// How the Markdown source looks while it's edited where TextKit is missing: headings in their sizes, bold and italic
// text, code in its colors, and the syntax itself dimmed, as in the TextKit editors. On Android it's their live preview:
// away from the caret the marks are gone, and bullets, checkboxes, pictures, rules and lined-up tables show instead.
#if !canImport(AppKit) && !canImport(UIKit)
  import CodeHighlighting
  import Foundation
  import Markdown
  import SwiftUI

  enum PortableMarkdownHighlighter {
    /// Longer documents stay plain: each edit parses the whole text again.
    static let limit = 120_000

    static func runs(_ text: String, metrics: MarkdownMetrics, isDark: Bool, resolver: MarkdownURLResolver) -> [TextEditorRun] {
      guard text.utf8.count <= limit else { return [] }
      let document = Document(parsing: text, options: [.disableSmartOpts])
      let columns = MarkdownInlineColumns(document: document, lines: text.components(separatedBy: "\n"))
      var walker = Walker(text: text, metrics: metrics, isDark: isDark, resolver: resolver, columns: columns)
      walker.visit(document)
      walker.showHTML()
      return walker.runs
    }

    private struct Walker: MarkupWalker {
      let text: NSString
      let metrics: MarkdownMetrics
      let isDark: Bool
      let resolver: MarkdownURLResolver
      let columns: MarkdownInlineColumns
      var runs: [TextEditorRun] = []
      private var lines: Lines
      private var quotes = 0
      /// Where each quoted line's text starts, after its ">" marks
      private var quoted: [Int: Int] = [:]
      private var level = -1
      /// Where the text of the list item around starts, in points, and the line its marker is on
      private var item: (indent: CGFloat, line: Int)?
      private var tags: [MarkdownHTML.Tag] = []

      init(text: String, metrics: MarkdownMetrics, isDark: Bool, resolver: MarkdownURLResolver, columns: MarkdownInlineColumns) {
        self.columns = columns
        self.text = text as NSString
        self.metrics = metrics
        self.isDark = isDark
        self.resolver = resolver
        lines = Lines(text)
      }

      private static let syntax = SwiftUI.Color.primary.opacity(0.3)
      private static let line = SwiftUI.Color.primary.opacity(0.2)
      private var codeGround: SwiftUI.Color { .primary.opacity(isDark ? 0.1 : 0.06) }

      // Only Android's text editor draws previews; elsewhere the marks stay, dimmed.
      #if os(Android)
        private static let previews = true
      #else
        private static let previews = false
      #endif

      private func range(_ markup: Markup) -> Range<Int>? {
        guard let source = markup.range else { return nil }
        let isInline = markup is InlineMarkup
        func offset(_ location: SourceLocation) -> Int {
          lines.offset(line: location.line, column: isInline ? columns.column(location.column, line: location.line) : location.column)
        }
        let start = offset(source.lowerBound), end = offset(source.upperBound)
        return start < end ? start..<end : nil
      }

      /// The line at `offset`, without its end.
      private func line(at offset: Int) -> Range<Int> {
        var start = 0, end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: min(offset, text.length), length: 0))
        return start..<end
      }

      /// The lines `range` is on, without their ends.
      private func lines(in range: Range<Int>) -> [Range<Int>] {
        var found: [Range<Int>] = []
        var start = range.lowerBound
        while start < range.upperBound {
          var next = 0
          text.getLineStart(nil, end: &next, contentsEnd: nil, for: NSRange(location: start, length: 0))
          found.append(line(at: start))
          guard next > start else { break }
          start = next
        }
        return found
      }

      private func block(_ range: Range<Int>) -> Range<Int> {
        line(at: range.lowerBound).lowerBound..<line(at: max(range.lowerBound, range.upperBound - 1)).upperBound
      }

      private func isSpace(_ offset: Int) -> Bool { [0x20, 0x09].contains(text.character(at: offset)) }

      private func skipSpaces(_ offset: Int, to end: Int) -> Int {
        var offset = offset
        while offset < end, isSpace(offset) { offset += 1 }
        return offset
      }

      private func start(of line: Range<Int>) -> Int { quoted[line.lowerBound] ?? line.lowerBound }

      private mutating func dim(_ range: Range<Int>) {
        if !range.isEmpty { runs.append(TextEditorRun(range: range, color: Self.syntax)) }
      }

      /// What stands for `range` while the caret isn't in `block` (nil: in its line).
      private mutating func show(
        _ preview: TextEditorPreview, for range: Range<Int>, color: SwiftUI.Color? = nil, background: SwiftUI.Color? = nil,
        block: Range<Int>? = nil, always: Bool = false
      ) {
        guard Self.previews, !range.isEmpty else { return }
        runs.append(TextEditorRun(
          range: range, color: color, background: background, preview: preview, shows: always ? .always : .preview,
          block: always ? nil : block ?? self.block(range)))
      }

      private mutating func hide(_ range: Range<Int>, block: Range<Int>? = nil) {
        guard Self.previews else { return }
        for line in lines(in: range) { show(.hidden, for: range.clamped(to: line), block: block) }
      }

      /// A mark: dimmed in the source, hidden in the preview.
      private mutating func mark(_ range: Range<Int>, block: Range<Int>? = nil) {
        dim(range)
        hide(range, block: block)
      }

      /// Marks what's in `outer` before the first child and after the last: the marks around them.
      private mutating func markAround(_ markup: Markup, in outer: Range<Int>) {
        let children = markup.children.compactMap { range($0) }
        guard let first = children.first, let last = children.last else { return dim(outer) }
        let block = block(outer)
        if outer.lowerBound < first.lowerBound { mark(outer.lowerBound..<min(first.lowerBound, outer.upperBound), block: block) }
        if last.upperBound < outer.upperBound { mark(max(last.upperBound, outer.lowerBound)..<outer.upperBound, block: block) }
      }

      mutating func visitHeading(_ heading: Heading) {
        if let range = range(heading) {
          let size = metrics.headingSizes[max(1, min(heading.level, metrics.headingSizes.count)) - 1]
          runs.append(TextEditorRun(range: range, isBold: true, scale: size / metrics.bodyFontSize))
          markAround(heading, in: range)
        }
        descendInto(heading)
      }

      mutating func visitParagraph(_ paragraph: Paragraph) {
        // The rest of a list item's text starts where its first line does.
        if let item, let range = range(paragraph) {
          for line in lines(in: range) where line.lowerBound != item.line {
            hide(start(of: line)..<skipSpaces(start(of: line), to: line.upperBound), block: line)
            show(.indent(first: item.indent, rest: item.indent), for: line)
          }
        }
        descendInto(paragraph)
      }

      mutating func visitStrong(_ strong: Strong) {
        if let range = range(strong) {
          runs.append(TextEditorRun(range: range, isBold: true))
          markAround(strong, in: range)
        }
        descendInto(strong)
      }

      mutating func visitEmphasis(_ emphasis: Emphasis) {
        if let range = range(emphasis) {
          runs.append(TextEditorRun(range: range, isItalic: true))
          markAround(emphasis, in: range)
        }
        descendInto(emphasis)
      }

      mutating func visitStrikethrough(_ strikethrough: Strikethrough) {
        if let range = range(strikethrough) {
          runs.append(TextEditorRun(range: range, isStruckThrough: true))
          markAround(strikethrough, in: range)
        }
        descendInto(strikethrough)
      }

      mutating func visitInlineCode(_ code: InlineCode) {
        guard let range = range(code) else { return }
        runs.append(TextEditorRun(range: range, background: codeGround, isMonospaced: true, scale: 0.95))
        var ticks = 0
        while ticks < range.count / 2, text.character(at: range.lowerBound + ticks) == 0x60 { ticks += 1 }
        mark(range.lowerBound..<(range.lowerBound + ticks))
        mark((range.upperBound - ticks)..<range.upperBound)
      }

      mutating func visitLink(_ link: Markdown.Link) {
        if let range = range(link) {
          runs.append(TextEditorRun(range: range, color: .accentColor))
          // "[text](address)": the text stays in the link's color.
          if text.character(at: range.lowerBound) == 0x5B { markAround(link, in: range) }
        }
        descendInto(link)
      }

      mutating func visitImage(_ image: Markdown.Image) {
        guard let range = range(image) else { return }
        if let source = image.source, let url = resolver.resolveImage(source), url.isFileURL,
          FileManager.default.fileExists(atPath: url.path), lines(in: range).count == 1
        {
          dim(range)
          return show(.image(path: url.path), for: range)
        }
        markAround(image, in: range)
        descendInto(image)
      }

      mutating func visitCodeBlock(_ block: CodeBlock) {
        guard let range = range(block) else { return }
        runs.append(TextEditorRun(range: range, background: Self.previews ? nil : codeGround, isMonospaced: true, scale: 0.95))
        let whole = self.block(range)
        show(.indent(first: metrics.codeChromeInset, rest: metrics.codeChromeInset), for: whole, always: true)
        let first = text.lineRange(for: NSRange(location: range.lowerBound, length: 0))
        let opening = text.substring(with: NSRange(location: range.lowerBound, length: max(0, NSMaxRange(first) - range.lowerBound)))
        guard opening.hasPrefix("```") || opening.hasPrefix("~~~") else {
          return show(.ground(cornerRadius: metrics.codeBlockCornerRadius, copies: range), for: whole, background: codeGround, always: true)
        }
        dim(range.lowerBound..<min(NSMaxRange(first), range.upperBound))
        // The fences leave only the language's name.
        var fence = range.lowerBound
        while fence < range.upperBound, text.character(at: fence) == text.character(at: range.lowerBound) { fence += 1 }
        hide(range.lowerBound..<fence, block: whole)
        let head = line(at: range.lowerBound)
        if skipSpaces(fence, to: head.upperBound) == head.upperBound { show(.height(8), for: head, block: whole) }
        let last = text.lineRange(for: NSRange(location: range.upperBound - 1, length: 0))
        let closing = text.substring(with: last).trimmingCharacters(in: .whitespacesAndNewlines)
        let isClosed = last.location > range.lowerBound && closing.count >= 3 && closing.allSatisfy { $0 == opening.first }
        if isClosed {
          mark(max(last.location, range.lowerBound)..<range.upperBound, block: whole)
          show(.height(8), for: line(at: last.location), block: whole)
        }
        let start = NSMaxRange(first), end = isClosed ? last.location : range.upperBound
        show(
          .ground(cornerRadius: metrics.codeBlockCornerRadius, copies: start < end - 1 ? start..<(isClosed ? end - 1 : end) : nil),
          for: whole, background: codeGround, always: true)
        guard start < end, let language = block.language else { return }
        let scheme = CodeColorScheme.systemAware(isDark: isDark)
        for token in CodeHighlighter.tokens(in: text.substring(with: NSRange(location: start, length: end - start)), language: language)
        where token.kind != .plainText {
          let lower = start + token.range.location
          runs.append(TextEditorRun(range: lower..<(lower + token.range.length), color: Self.color(scheme.color(for: token.kind))))
        }
      }

      mutating func visitBlockQuote(_ quote: BlockQuote) {
        guard let range = range(quote) else { return descendInto(quote) }
        runs.append(TextEditorRun(range: range, color: .secondary))
        for line in lines(in: range) {
          show(.indent(first: metrics.quoteIndent, rest: metrics.quoteIndent), for: line, color: .secondary.opacity(0.4), always: true)
          let mark = skipSpaces(max(start(of: line), line == self.line(at: range.lowerBound) ? range.lowerBound : 0), to: line.upperBound)
          guard mark < line.upperBound, text.character(at: mark) == 0x3E else { continue }
          let end = mark + 1 < line.upperBound && text.character(at: mark + 1) == 0x20 ? mark + 2 : mark + 1
          self.mark(start(of: line)..<end, block: line)
          quoted[line.lowerBound] = end
        }
        descendInto(quote)
      }

      mutating func visitUnorderedList(_ list: UnorderedList) { nest(list) }
      mutating func visitOrderedList(_ list: OrderedList) { nest(list) }

      private mutating func nest(_ list: some ListItemContainer) {
        level += 1
        descendInto(list)
        level -= 1
      }

      mutating func visitListItem(_ item: Markdown.ListItem) {
        guard let range = range(item) else { return descendInto(item) }
        // The marker, to the first space: "-", "12."
        var end = range.lowerBound
        while end < range.upperBound, text.character(at: end) != 0x20, text.character(at: end) != 0x0A { end += 1 }
        runs.append(TextEditorRun(range: range.lowerBound..<end, color: .red))
        if item.checkbox == .checked { runs.append(TextEditorRun(range: end..<range.upperBound, color: .secondary)) }

        let line = line(at: range.lowerBound)
        let before = start(of: line)
        // The space before the marker goes with it, unless another marker is there ("- - a").
        let start = skipSpaces(before, to: range.lowerBound) == range.lowerBound ? min(before, range.lowerBound) : range.lowerBound
        var content = skipSpaces(end, to: min(end + 4, line.upperBound))
        let indent = start == range.lowerBound && before != start ? 0 : metrics.listIndentPerLevel * CGFloat(level)
        let width: CGFloat
        if let checkbox = item.checkbox, content + 3 <= line.upperBound {
          width = metrics.listMarkerWidthTask
          let box = content + 1
          content = skipSpaces(content + 3, to: min(content + 4, line.upperBound))
          show(
            .checkbox(isOn: checkbox == .checked, target: box..<(box + 1), toggled: checkbox == .checked ? " " : "x", indent: indent, mark: width),
            for: start..<content, color: checkbox == .checked ? .accentColor : .secondary)
        } else {
          let marker = text.substring(with: NSRange(location: range.lowerBound, length: end - range.lowerBound))
          let isBullet = marker.count == 1
          width = isBullet ? metrics.listMarkerWidthBullet : metrics.listMarkerWidthOrdered
          show(.text(isBullet ? "\u{2022}" : marker, indent: indent, mark: width), for: start..<content, color: .red)
        }
        show(.indent(first: 0, rest: indent + width), for: line)
        let around = self.item
        self.item = (indent + width, line.lowerBound)
        descendInto(item)
        self.item = around
      }

      mutating func visitTable(_ table: Markdown.Table) {
        guard let range = range(table) else { return }
        // The source's columns line up only in a fixed width.
        guard Self.previews else {
          runs.append(TextEditorRun(range: range, isMonospaced: true, scale: 0.95))
          return descendInto(table)
        }
        let whole = block(range)
        runs.append(TextEditorRun(range: range, isMonospaced: true, scale: 0.95, shows: .source, block: whole))
        for (index, line) in lines(in: range).enumerated() {
          if index == 1 {
            dim(line)
            show(.rule, for: start(of: line)..<line.upperBound, color: Self.line, block: whole)
            show(.height(9), for: line, block: whole)
            continue
          }
          if index == 0 { runs.append(TextEditorRun(range: line, isBold: true)) }
          let cells = cells(in: start(of: line)..<line.upperBound)
          var end = start(of: line)
          for (column, cell) in cells.enumerated() where column < table.columnAlignments.count {
            let alignment: TextAlignment =
              switch table.columnAlignments[column] {
              case .center?: .center
              case .right?: .trailing
              default: .leading
              }
            dim(end..<cell.lowerBound)
            show(.column(column, alignment: alignment), for: end..<cell.lowerBound, block: whole)
            end = cell.upperBound
          }
          mark(end..<line.upperBound, block: whole)
        }
        descendInto(table)
      }

      /// The texts between a row's bars, without the space around them.
      private func cells(in row: Range<Int>) -> [Range<Int>] {
        var bars: [Int] = []
        var offset = row.lowerBound
        while offset < row.upperBound {
          switch text.character(at: offset) {
          case 0x5C: offset += 1
          case 0x7C: bars.append(offset)
          default: break
          }
          offset += 1
        }
        let first = skipSpaces(row.lowerBound, to: row.upperBound)
        if bars.first != first { bars.insert(row.lowerBound - 1, at: 0) }
        if skipSpaces(bars[bars.count - 1] + 1, to: row.upperBound) < row.upperBound { bars.append(row.upperBound) }
        return zip(bars, bars.dropFirst()).map { bar, next in
          let start = skipSpaces(bar + 1, to: next)
          var end = next
          while end > start, isSpace(end - 1) { end -= 1 }
          return start..<end
        }
      }

      mutating func visitThematicBreak(_ rule: ThematicBreak) {
        guard let range = range(rule) else { return }
        dim(range)
        show(.rule, for: range.clamped(to: line(at: range.lowerBound)), color: Self.line)
      }

      mutating func visitHTMLBlock(_ html: HTMLBlock) { collect(html) }
      mutating func visitInlineHTML(_ html: InlineHTML) { collect(html) }

      private mutating func collect(_ html: Markup) {
        guard let range = range(html) else { return }
        let source = text.substring(with: NSRange(location: range.lowerBound, length: range.count))
        tags += MarkdownHTML.tags(in: source, base: range.lowerBound)
        guard Self.previews, html is HTMLBlock else { return }
        for entity in MarkdownHTML.entities(in: source, base: range.lowerBound) {
          guard let scalar = Unicode.Scalar(entity.codeUnit), let range = Range(entity.range) else { continue }
          show(.text(String(Character(scalar)), indent: 0, mark: 0), for: range)
        }
      }

      /// The HTML a README carries: its tags hidden, and what they mean for the text, the pictures and the lines.
      mutating func showHTML() {
        var open: [(tag: MarkdownHTML.Tag, end: Int)] = []
        var sources: [MarkdownHTML.Tag]?
        var shown: Set<Int> = []  // lines with a picture or a rule
        var hidden: [Int: (line: Range<Int>, count: Int)] = [:]
        for tag in tags {
          guard let range = Range(tag.range) else { continue }
          dim(range)
          let line = line(at: range.lowerBound)
          switch tag.name {
          case "img":
            let source = sources.flatMap { MarkdownHTML.pictureSource($0, isDark: isDark) } ?? tag.attributes["src"]
            shown.insert(line.lowerBound)
            if range.upperBound <= line.upperBound, let source, let url = resolver.resolveImage(source), url.isFileURL,
              FileManager.default.fileExists(atPath: url.path)
            {
              let width = MarkdownHTML.dimension(tag.attributes["width"]), height = MarkdownHTML.dimension(tag.attributes["height"])
              show(.image(path: url.path, width: width.points, height: height.points, fraction: width.fraction), for: range)
            } else if range.upperBound <= line.upperBound, let alt = tag.attributes["alt"], !alt.isEmpty {
              show(.text(alt, indent: 0, mark: 0), for: range, color: .secondary)
            } else {
              hide(range)
            }
            continue
          case "hr" where range.upperBound <= line.upperBound:
            shown.insert(line.lowerBound)
            show(.rule, for: range, color: Self.line)
            continue
          case "picture": sources = tag.isClosing ? nil : []
          case "source": sources?.append(tag)
          default: break
          }
          for line in lines(in: range) {
            let part = range.clamped(to: line)
            // A tag's own line shows it; a comment is one mark.
            show(.hidden, for: part, block: tag.isComment ? block(range) : line)
            hidden[line.lowerBound, default: (line, 0)].count += part.count
          }
          guard !tag.isSelfClosing else { continue }
          guard tag.isClosing else {
            open.append((tag, range.upperBound))
            continue
          }
          guard let index = open.lastIndex(where: { $0.tag.name == tag.name }) else { continue }
          let (start, end) = open[index]
          open.removeSubrange(index...)
          if end < range.lowerBound { style(end..<range.lowerBound, by: start) }
        }
        // Lines with nothing left on them take no room.
        for (start, entry) in hidden where !shown.contains(start) {
          let line = text.substring(with: NSRange(location: entry.line.lowerBound, length: entry.line.count))
          if line.utf16.reduce(0, { $0 + ($1 == 0x20 || $1 == 0x09 ? 1 : 0) }) >= entry.line.count - entry.count { show(.height(1), for: entry.line) }
        }
        tags = []
      }

      private mutating func style(_ range: Range<Int>, by tag: MarkdownHTML.Tag) {
        switch tag.name {
        case "b", "strong", "th", "summary": runs.append(TextEditorRun(range: range, isBold: true))
        case "i", "em": runs.append(TextEditorRun(range: range, isItalic: true))
        case "del", "s", "strike": runs.append(TextEditorRun(range: range, isStruckThrough: true))
        case "code", "kbd", "samp", "tt": runs.append(TextEditorRun(range: range, background: codeGround, isMonospaced: true, scale: 0.95))
        case "a": if tag.attributes["href"] != nil { runs.append(TextEditorRun(range: range, color: .accentColor)) }
        case "h1", "h2", "h3", "h4", "h5", "h6":
          let size = metrics.headingSizes[min(Int(tag.name.dropFirst()) ?? 1, metrics.headingSizes.count) - 1]
          runs.append(TextEditorRun(range: range, isBold: true, scale: size / metrics.bodyFontSize))
        default: break
        }
        let align = tag.name == "center" ? "center" : tag.attributes["align"]?.lowercased()
        guard align == "center" || align == "right" else { return }
        for line in lines(in: range) { show(.aligned(align == "center" ? .center : .trailing), for: line, always: true) }
      }

      private static func color(_ hex: UInt32) -> SwiftUI.Color {
        SwiftUI.Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
      }
    }

    /// UTF-16 offsets of cmark's positions: a line, and the column in its UTF-8 bytes, both from 1.
    private struct Lines {
      /// Where each line starts, in UTF-8 and UTF-16
      private var starts: [(utf8: Int, utf16: Int)] = [(0, 0)]
      private let utf8: [UInt8]
      private var end = 0

      init(_ text: String) {
        utf8 = Array(text.utf8)
        for (index, byte) in utf8.enumerated() {
          end += Self.units(byte)
          if byte == 0x0A || byte == 0x0D && !(index + 1 < utf8.count && utf8[index + 1] == 0x0A) { starts.append((index + 1, end)) }
        }
      }

      /// The UTF-16 units the character starting with `byte` takes; its other bytes take none.
      private static func units(_ byte: UInt8) -> Int { byte < 0x80 || byte >= 0xC0 && byte < 0xF0 ? 1 : byte >= 0xF0 ? 2 : 0 }

      func offset(line: Int, column: Int) -> Int {
        guard line >= 1 else { return 0 }
        guard line <= starts.count else { return end }
        let start = starts[line - 1]
        var offset = start.utf16
        for index in start.utf8..<max(start.utf8, min(start.utf8 + column - 1, utf8.count)) { offset += Self.units(utf8[index]) }
        return offset
      }
    }
  }
#endif
