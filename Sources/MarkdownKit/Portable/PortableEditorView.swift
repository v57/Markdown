// The editor where TextKit is missing (Windows, Linux, Android on v57/SwiftUI): the Markdown source in a text editor, with
// the formatting commands, and the rendered document (drawn with SwiftUI from swift-markdown's tree) when read-only.
#if !canImport(AppKit) && !canImport(UIKit)
  import CodeHighlighting
  import Markdown
  import SwiftUI

  /// What `MarkdownEditorCommands` drives here: the portable editor's formatting.
  @MainActor final class EditorTextView {
    var isReadOnly = false
    var formatter: ((MarkdownFormat) -> Void)?
    func apply(_ format: MarkdownFormat) { formatter?(format) }
    var focuser: (() -> Void)?
    func takeFocus() { focuser?() }
  }

  public struct MarkdownEditorView: View {
    public var metrics: MarkdownMetrics
    public var text: String?
    public var onChange: @MainActor (String) -> Void
    public var resolver: MarkdownURLResolver
    public var isReadOnly: Bool
    public var anchor: String?
    public var onOpenURL: (@MainActor (URL) -> Bool)?
    public var startsEditing: Bool
    public var commands: MarkdownEditorCommands?
    var loadsRemoteImages = false
    var onRemoteImagesBlocked: (@MainActor (Bool) -> Void)?
    var barInsets = EdgeInsets()

    @State private var draft = ""
    @State private var loaded = false
    @State private var selection: TextSelection?
    @State private var editor = EditorTextView()
    #if os(Android)
      @State private var webPictures = PortableWebPictures()
    #endif
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The metrics at the system's font size
    private var sized: MarkdownMetrics {
      #if os(Android)
        metrics.scaled(toBodyFontSize: (metrics.bodyFontSize * typeSize._scale).rounded())
      #else
        metrics
      #endif
    }

    // Only Android's text editor shows sizes and weights yet; elsewhere the source stays in a fixed width.
    #if os(Android)
      private static let fontDesign = Font.Design.default
      private static let fontGrowth: CGFloat = 0
    #else
      private static let fontDesign = Font.Design.monospaced
      private static let fontGrowth: CGFloat = 1
    #endif

    public init(
      metrics: MarkdownMetrics = .standard,
      text: String? = nil,
      resolver: MarkdownURLResolver = .absoluteOnly,
      isReadOnly: Bool = false,
      anchor: String? = nil,
      onChange: @escaping @MainActor (String) -> Void = { _ in },
      onOpenURL: (@MainActor (URL) -> Bool)? = nil,
      startsEditing: Bool = false,
      commands: MarkdownEditorCommands? = nil
    ) {
      self.metrics = metrics
      self.text = text
      self.resolver = resolver
      self.isReadOnly = isReadOnly
      self.anchor = anchor
      self.onChange = onChange
      self.onOpenURL = onOpenURL
      self.startsEditing = startsEditing
      self.commands = commands
    }

    /// Whether images from the web load (security audit M1): off unless the host turns it on, for instance from its
    /// "Load images" bar. `onBlocked` hears whether the document holds web images that didn't load.
    public func remoteImages(loads: Bool, onBlocked: (@MainActor (Bool) -> Void)? = nil) -> Self {
      var copy = self
      copy.loadsRemoteImages = loads
      copy.onRemoteImagesBlocked = onBlocked
      return copy
    }

    /// The heights of the host's bars (a GeometryReader's `safeAreaInsets` around an editor that ignores the safe area),
    /// as on Apple platforms. Here the text stays between them instead of scrolling under them.
    public func underBars(_ insets: EdgeInsets) -> Self {
      var copy = self
      copy.barInsets = insets
      return copy
    }

    /// Kept for the same calls as on Apple platforms. Here nothing asks: a link `MarkdownLinkPolicy` doesn't open at
    /// once (another scheme, a file that isn't Markdown, a program) doesn't open.
    public func onConfirmLink(_ action: @escaping @MainActor (MarkdownLinkRequest) -> Void) -> Self { self }

    /// The resolver, with web images resolving to nothing (their alt text shows) unless they may load.
    private var imageResolver: MarkdownURLResolver {
      guard !loadsRemoteImages else { return resolver }
      var blocking = resolver
      let resolveImage = resolver.resolveImage
      blocking.resolveImage = { source in
        guard let url = resolveImage(source) else { return nil }
        let scheme = url.scheme?.lowercased()
        return scheme == "file" || scheme == "data" ? url : nil
      }
      return blocking
    }

    /// What the source's look depends on besides the text.
    private func highlightingID(_ metrics: MarkdownMetrics) -> [CGFloat] {
      var id = [metrics.bodyFontSize, colorScheme == .dark ? 1 : 0]
      #if os(Android)
        id += [CGFloat(webPictures.version), loadsRemoteImages ? 1 : 0]
      #endif
      return id
    }

    /// The resolver of the source being edited: web images are the files they were loaded into, once they may load.
    private func editingResolver(_ text: String) -> MarkdownURLResolver {
      #if os(Android)
        guard loadsRemoteImages else { return resolver }
        webPictures.text = text
        var loading = resolver
        let resolveImage = resolver.resolveImage, pictures = webPictures
        loading.resolveImage = { source in
          guard let url = resolveImage(source), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return resolveImage(source)
          }
          // The text is styled on the main thread.
          return MainActor.assumeIsolated { pictures.file(for: url, written: source) }
        }
        return loading
      #else
        return resolver
      #endif
    }

    /// Whether the text holds an image from the web (a Markdown image or an `<img>` with an http(s) source).
    static func hasRemoteImage(_ text: String) -> Bool {
      text.range(of: #"!\[[^\]]*\]\(\s*<?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
        || text.range(of: #"<img[^>]+src\s*=\s*["']?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private func reportRemoteImages() {
      onRemoteImagesBlocked?(!loadsRemoteImages && Self.hasRemoteImage(draft))
    }

    public var body: some View {
      let metrics = sized
      Group {
        if isReadOnly {
          MarkdownDocumentView(markdown: draft, metrics: metrics, resolver: imageResolver, anchor: anchor)
        } else {
          TextEditor(text: Binding { draft } set: { typed($0) }, selection: $selection)
            .font(.system(size: metrics.bodyFontSize + Self.fontGrowth, design: Self.fontDesign))
            .lineSpacing(metrics.bodyLineSpacing)
            .textEditorStyle(.plain)
            .textEditorHighlighting(highlightingID(metrics)) { [metrics, isDark = colorScheme == .dark] in
              PortableMarkdownHighlighter.runs($0, metrics: metrics, isDark: isDark, resolver: editingResolver($0))
            }
            .focused($focused)
            .padding(.horizontal, metrics.textContainerInsetWidth)
            .padding(.vertical, metrics.textContainerInsetHeight)
        }
      }
      .padding(.top, barInsets.top)
      .padding(.bottom, barInsets.bottom)
      .environment(\.openURL, OpenURLAction { url in
        if onOpenURL?(url) == true { return .handled }
        return MarkdownLinkPolicy.action(for: url) == .open ? .systemAction : .discarded
      })
      .onAppear {
        if !loaded {
          draft = text ?? SampleDocument.text
          loaded = true
        }
        configure()
        if startsEditing && !isReadOnly { focused = true }
      }
      .onChange(of: text) { _, new in
        if let new, new != draft { draft = new }
      }
      .onChange(of: draft) { _, new in
        if loaded, new != text { onChange(new) }
        reportRemoteImages()
      }
      .onChange(of: loadsRemoteImages) { _, _ in reportRemoteImages() }
      .onChange(of: isReadOnly) { _, _ in configure() }
    }

    private func configure() {
      editor.isReadOnly = isReadOnly
      editor.formatter = { format in apply(format) }
      commands?.textView = editor
      editor.focuser = { focused = true }
    }

    private func typed(_ new: String) {
      if !continueBlock(typing: new) { draft = new }
    }

    /// Return in a list item or a quote starts the next one; in one with nothing but its marker it ends the block, as in
    /// the TextKit editors. Whether it changed the text.
    private func continueBlock(typing new: String) -> Bool {
      let before = draft as NSString, after = new as NSString
      // The caret is still where the line break went.
      guard after.length == before.length + 1, case .selection(let range)? = selection?.indices, range.isEmpty else { return false }
      let caret = range.lowerBound.utf16Offset(in: draft)
      guard caret < after.length, after.character(at: caret) == 0x0A, before.substring(to: caret) == after.substring(to: caret),
        before.substring(from: caret) == after.substring(from: caret + 1)
      else { return false }
      let line = before.lineRange(for: NSRange(location: caret, length: 0))
      let content = before.substring(with: line).trimmingCharacters(in: .newlines)
      guard let next = MarkdownParser.listContinuation(for: content) ?? MarkdownParser.quoteContinuation(for: content),
        // Before the text, the line moves down as it is.
        caret - line.location >= min((next.marker as NSString).length, (content as NSString).length)
      else { return false }
      let end: Int
      if next.empty {
        draft = before.replacingCharacters(in: NSRange(location: line.location, length: (content as NSString).length), with: "")
        end = line.location
      } else {
        draft = after.replacingCharacters(in: NSRange(location: caret + 1, length: 0), with: next.marker)
        end = caret + 1 + (next.marker as NSString).length
      }
      let index = draft.utf16.index(draft.utf16.startIndex, offsetBy: end)
      selection = TextSelection(range: index..<index)
      return true
    }

    /// Applies a formatting command to the selection (the caret: the end of the text without one).
    private func apply(_ format: MarkdownFormat) {
      let utf16 = draft.utf16
      var range = NSRange(location: utf16.count, length: 0)
      if case .selection(let selected)? = selection?.indices,
        let lower = selected.lowerBound.samePosition(in: utf16), let upper = selected.upperBound.samePosition(in: utf16)
      {
        range = NSRange(location: utf16.distance(from: utf16.startIndex, to: lower), length: utf16.distance(from: lower, to: upper))
      }
      let edit = MarkdownFormatting.edit(applying: format, to: draft, selection: range)
      let updated = (draft as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
      draft = updated
      let start = updated.utf16.index(updated.utf16.startIndex, offsetBy: min(edit.selection.location, updated.utf16.count))
      let end = updated.utf16.index(start, offsetBy: min(edit.selection.length, updated.utf16.distance(from: start, to: updated.utf16.endIndex)))
      selection = TextSelection(range: start..<end)
      focused = true
    }
  }

  // MARK: - Rendering

  /// A Markdown document drawn with SwiftUI: headings, paragraphs with inline styles and links, lists and task
  /// lists, quotes, highlighted code, tables, images and rules.
  struct MarkdownDocumentView: View {
    var markdown: String
    var metrics: MarkdownMetrics
    var resolver: MarkdownURLResolver
    var anchor: String?

    var body: some View {
      let document = Document(parsing: markdown, options: [.parseBlockDirectives])
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: metrics.bodyParagraphSpacing + 4) {
            ForEach(Self.blocks(of: document), id: \.id) { item in
              MarkdownBlockView(block: item.block, metrics: metrics, resolver: resolver, isCentered: item.isCentered)
                .frame(maxWidth: .infinity, alignment: item.isCentered ? .center : .leading)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, metrics.textContainerInsetWidth)
          .padding(.vertical, metrics.textContainerInsetHeight)
        }
        .onAppear { scroll(proxy) }
        .onChange(of: anchor) { _, _ in scroll(proxy) }
      }
    }

    private struct Item { var id: Int, block: Markup, isCentered: Bool }

    /// The blocks, and which are in a `<div align="center">` that opened in an HTML block before them.
    private static func blocks(of document: Document) -> [Item] {
      var around: [Bool] = []
      return document.children.enumerated().map { index, block in
        defer {
          if let html = block as? HTMLBlock {
            for tag in MarkdownHTML.tags(in: html.rawHTML) where ["div", "p", "center"].contains(tag.name) {
              if tag.isClosing { _ = around.popLast() } else { around.append(MarkdownRow.isCentered(tag) ?? around.last ?? false) }
            }
          }
        }
        return Item(id: index, block: block, isCentered: around.last ?? false)
      }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
      guard let anchor else { return }
      DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) }
    }
  }

  struct MarkdownBlockView: View {
    let block: Markup
    let metrics: MarkdownMetrics
    let resolver: MarkdownURLResolver
    var depth = 0
    var isCentered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      content
    }

    @ViewBuilder private var content: some View {
      if let heading = block as? Heading {
        let level = max(1, min(heading.level, metrics.headingSizes.count))
        rows(MarkdownRow.rows(of: heading.children, resolver: resolver, isDark: colorScheme == .dark, isCentered: isCentered))
          .font(.system(size: metrics.headingSizes[level - 1], weight: level <= 2 ? .bold : .semibold))
          .padding(.top, level <= 2 ? metrics.headingParagraphSpacingBefore / 2 : 2)
          .id(MarkdownParser.githubSlug(heading.plainText))
      } else if let paragraph = block as? Paragraph {
        paragraphView(paragraph)
      } else if let list = block as? UnorderedList {
        listView(Array(list.listItems), ordered: false, start: 1)
      } else if let list = block as? OrderedList {
        listView(Array(list.listItems), ordered: true, start: Int(list.startIndex))
      } else if let quote = block as? BlockQuote {
        HStack(alignment: .top, spacing: metrics.quoteIndent) {
          RoundedRectangle(cornerRadius: 1.5).fill(Color.secondary.opacity(0.4)).frame(width: 3)
          VStack(alignment: .leading, spacing: metrics.quoteParagraphSpacing) {
            ForEach(Array(quote.children.enumerated()), id: \.offset) { _, child in
              MarkdownBlockView(block: child, metrics: metrics, resolver: resolver, depth: depth)
            }
          }
          .foregroundStyle(.secondary)
        }
      } else if let code = block as? CodeBlock {
        MarkdownCodeView(code: code.code, language: code.language, metrics: metrics)
      } else if block is ThematicBreak {
        Divider().padding(.vertical, 4)
      } else if let table = block as? Markdown.Table {
        tableView(table)
      } else if let html = block as? HTMLBlock {
        rows(MarkdownRow.rows(ofHTML: html.rawHTML, resolver: resolver, isDark: colorScheme == .dark, isCentered: isCentered))
          .font(.system(size: metrics.bodyFontSize))
      } else {
        SwiftUI.Text(block.format()).font(.system(size: metrics.bodyFontSize))
      }
    }

    private func paragraphView(_ paragraph: Paragraph) -> some View {
      rows(MarkdownRow.rows(of: paragraph.children, resolver: resolver, isDark: colorScheme == .dark, isCentered: isCentered))
        .font(.system(size: metrics.bodyFontSize))
        .lineSpacing(metrics.bodyLineSpacing)
    }

    private func rows(_ rows: [MarkdownRow]) -> some View {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          MarkdownRowView(row: row, metrics: metrics, resolver: resolver)
            .frame(maxWidth: row.isCentered ? .infinity : nil, alignment: .center)
        }
      }
    }

    private func listView(_ items: [ListItem], ordered: Bool, start: Int) -> some View {
      VStack(alignment: .leading, spacing: metrics.listParagraphSpacing + 2) {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Group {
              if let checkbox = item.checkbox {
                SwiftUI.Image(systemName: checkbox == .checked ? "checkmark.square.fill" : "square")
                  .foregroundStyle(checkbox == .checked ? Color.accentColor : Color.secondary)
              } else if ordered {
                SwiftUI.Text("\(start + index).").monospacedDigit()
              } else {
                SwiftUI.Text(depth % 2 == 0 ? "•" : "◦")
              }
            }
            .font(.system(size: metrics.bodyFontSize))
            .frame(minWidth: ordered ? metrics.listMarkerWidthOrdered - 8 : metrics.listMarkerWidthBullet - 6, alignment: .trailing)
            VStack(alignment: .leading, spacing: metrics.listParagraphSpacing) {
              ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                MarkdownBlockView(block: child, metrics: metrics, resolver: resolver, depth: depth + 1)
              }
            }
          }
        }
      }
    }

    private func tableView(_ table: Markdown.Table) -> some View {
      let alignments = table.columnAlignments
      let header = Array(table.head.cells)
      let rows = table.body.rows.map { Array($0.cells) }
      func alignment(_ column: Int) -> HorizontalAlignment {
        switch column < alignments.count ? alignments[column] : nil {
        case .center?: .center
        case .right?: .trailing
        default: .leading
        }
      }
      return ScrollView(.horizontal) {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
          GridRow {
            ForEach(Array(header.enumerated()), id: \.offset) { column, cell in
              SwiftUI.Text(MarkdownInline.attributed(cell.children, resolver: resolver)).bold()
                .gridColumnAlignment(alignment(column))
            }
          }
          Divider()
          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            GridRow {
              ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                SwiftUI.Text(MarkdownInline.attributed(cell.children, resolver: resolver))
              }
            }
          }
        }
        .font(.system(size: metrics.bodyFontSize))
        .padding(.vertical, 4)
      }
    }
  }

  /// Inline Markdown as an attributed string: emphasis, strong, strikethrough and code as presentation intents,
  /// links resolved against the document.
  enum MarkdownInline {
    static func attributed(_ children: some Sequence<Markup>, resolver: MarkdownURLResolver) -> AttributedString {
      var result = AttributedString()
      for child in children { append(child, intent: [], link: nil, to: &result, resolver: resolver) }
      return result
    }

    private static func append(_ markup: Markup, intent: InlinePresentationIntent, link: URL?, to result: inout AttributedString, resolver: MarkdownURLResolver) {
      func piece(_ string: String, _ extra: InlinePresentationIntent = []) {
        var part = AttributedString(string)
        let combined = intent.union(extra)
        if !combined.isEmpty { part.inlinePresentationIntent = combined }
        if extra.contains(.code) { part.backgroundColor = Color.primary.opacity(0.08) }
        if let link { part.link = link }
        result += part
      }
      switch markup {
      case let text as Markdown.Text: piece(text.string)
      case let code as InlineCode: piece(code.code, .code)
      case is SoftBreak: piece(" ")
      case is LineBreak: piece("\n")
      case let html as InlineHTML: piece(MarkdownHTML.decodeEntities(html.rawHTML.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)))
      case let image as Markdown.Image: piece(image.plainText.isEmpty ? "🖼" : image.plainText)
      default:
        var inner = intent
        var innerLink = link
        if markup is Emphasis { inner.insert(.emphasized) }
        if markup is Strong { inner.insert(.stronglyEmphasized) }
        if markup is Strikethrough { inner.insert(.strikethrough) }
        if let linkNode = markup as? Markdown.Link, let destination = linkNode.destination {
          innerLink = resolver.resolveLink(destination)
        }
        for child in markup.children { append(child, intent: inner, link: innerLink, to: &result, resolver: resolver) }
      }
    }
  }

  /// A fenced code block, colored by CodeHighlighting.
  struct MarkdownCodeView: View {
    let code: String
    let language: String?
    let metrics: MarkdownMetrics
    @State private var copied = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          SwiftUI.Text(language ?? "")
          Spacer(minLength: 0)
          Button(copied > 0 ? "Copied" : "Copy") {
            Pasteboard.general.setString(source)
            copied += 1
          }
          .buttonStyle(.plain)
        }
        .font(.system(size: metrics.chromeFontSize, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding([.horizontal, .top], 10)
        ScrollView(.horizontal) {
          SwiftUI.Text(highlighted)
            .font(.system(size: metrics.codeFontSize - 1, design: .monospaced))
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 10)
        }
      }
      .task(id: copied) {
        guard copied > 0, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
        copied = 0
      }
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }

    private var source: String { code.hasSuffix("\n") ? String(code.dropLast()) : code }

    private var highlighted: AttributedString {
      var result = AttributedString(source)
      guard let language, !language.isEmpty else { return result }
      let scheme = CodeColorScheme.systemAware(isDark: colorScheme == .dark)
      for token in CodeHighlighter.tokens(in: source, language: language) {
        guard let range = Range(token.range, in: source), let attributed = Range(range, in: result) else { continue }
        let rgb = scheme.color(for: token.kind)
        result[attributed].foregroundColor = Color(
          red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
      }
      return result
    }
  }

  /// A line of a paragraph or of an HTML block: text, and pictures with what's around them.
  struct MarkdownRow {
    enum Piece {
      case text(AttributedString)
      case image(source: String, alt: String, width: String?, height: String?, link: URL?)
      case rule
    }

    var pieces: [Piece] = []
    var isCentered = false
    /// A heading in HTML: 1…6
    var heading: Int?

    static func isCentered(_ tag: MarkdownHTML.Tag) -> Bool? {
      tag.name == "center" ? true : tag.attributes["align"].map { $0.lowercased() == "center" }
    }

    static func rows(of children: some Sequence<Markup>, resolver: MarkdownURLResolver, isDark: Bool, isCentered: Bool) -> [MarkdownRow] {
      var reader = Reader(resolver: resolver, isDark: isDark, isCentered: isCentered)
      for child in children { reader.read(child) }
      return reader.finish()
    }

    static func rows(ofHTML html: String, resolver: MarkdownURLResolver, isDark: Bool, isCentered: Bool) -> [MarkdownRow] {
      var reader = Reader(resolver: resolver, isDark: isDark, isCentered: isCentered)
      reader.read(html: html)
      return reader.finish()
    }

    private struct Reader {
      let resolver: MarkdownURLResolver
      let isDark: Bool
      private var rows: [MarkdownRow] = []
      private var row = MarkdownRow()
      private var intent: InlinePresentationIntent = []
      private var links: [URL?] = []
      private var centered: [Bool]
      private var sources: [MarkdownHTML.Tag]?
      private var hidden = 0

      init(resolver: MarkdownURLResolver, isDark: Bool, isCentered: Bool) {
        self.resolver = resolver
        self.isDark = isDark
        centered = [isCentered]
        row.isCentered = isCentered
      }

      mutating func finish() -> [MarkdownRow] {
        endRow()
        return rows
      }

      private mutating func endRow() {
        // The space at a row's ends isn't shown.
        while case .text(var last)? = row.pieces.last {
          while let character = last.characters.last, character.isWhitespace { last.characters.removeLast() }
          row.pieces.removeLast()
          if !last.characters.isEmpty {
            row.pieces.append(.text(last))
            break
          }
        }
        if !row.pieces.isEmpty { rows.append(row) }
        row = MarkdownRow(isCentered: centered.last ?? false)
      }

      private mutating func add(_ string: String, _ extra: InlinePresentationIntent = []) {
        guard hidden == 0 else { return }
        var string = string
        let isStart: Bool = switch row.pieces.last { case nil, .image?, .rule?: true; case .text?: false }
        if isStart { string = String(string.drop { $0.isWhitespace }) }
        guard !string.isEmpty else { return }
        var part = AttributedString(string)
        let combined = intent.union(extra)
        if !combined.isEmpty { part.inlinePresentationIntent = combined }
        if combined.contains(.code) { part.backgroundColor = Color.primary.opacity(0.08) }
        if let link = links.last ?? nil { part.link = link }
        if case .text(let before)? = row.pieces.last {
          row.pieces[row.pieces.count - 1] = .text(before + part)
        } else {
          row.pieces.append(.text(part))
        }
      }

      mutating func read(_ markup: Markup) {
        switch markup {
        case let text as Markdown.Text: add(text.string)
        case let code as InlineCode: add(code.code, .code)
        case is SoftBreak: add(" ")
        case is LineBreak: endRow()
        case let html as InlineHTML: read(html: html.rawHTML)
        case let image as Markdown.Image:
          row.pieces.append(.image(source: image.source ?? "", alt: image.plainText, width: nil, height: nil, link: links.last ?? nil))
        default:
          let around = intent
          if markup is Emphasis { intent.insert(.emphasized) }
          if markup is Strong { intent.insert(.stronglyEmphasized) }
          if markup is Strikethrough { intent.insert(.strikethrough) }
          let link = markup as? Markdown.Link
          if let destination = link?.destination { links.append(resolver.resolveLink(destination)) }
          for child in markup.children { read(child) }
          if link?.destination != nil { links.removeLast() }
          intent = around
        }
      }

      mutating func read(html: String) {
        let text = html as NSString
        var offset = 0
        func words(_ range: NSRange) -> String {
          MarkdownHTML.decodeEntities(text.substring(with: range).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression))
        }
        for tag in MarkdownHTML.tags(in: html) {
          add(words(NSRange(location: offset, length: tag.range.location - offset)))
          offset = NSMaxRange(tag.range)
          read(tag)
        }
        add(words(NSRange(location: offset, length: text.length - offset)))
      }

      private mutating func read(_ tag: MarkdownHTML.Tag) {
        func toggle(_ value: InlinePresentationIntent) { if tag.isClosing { intent.remove(value) } else { intent.insert(value) } }
        switch tag.name {
        case "br": endRow()
        case "hr":
          endRow()
          row.pieces.append(.rule)
          endRow()
        case "b", "strong", "th", "summary": toggle(.stronglyEmphasized)
        case "i", "em": toggle(.emphasized)
        case "del", "s", "strike": toggle(.strikethrough)
        case "code", "kbd", "tt", "samp": toggle(.code)
        case "a":
          if tag.isClosing { _ = links.popLast() } else { links.append(tag.attributes["href"].flatMap { resolver.resolveLink($0) }) }
        case "picture": sources = tag.isClosing ? nil : []
        case "source": sources?.append(tag)
        case "img":
          let source = sources.flatMap { MarkdownHTML.pictureSource($0, isDark: isDark) } ?? tag.attributes["src"]
          guard hidden == 0, let source else { return }
          row.pieces.append(.image(
            source: source, alt: tag.attributes["alt"] ?? "", width: tag.attributes["width"], height: tag.attributes["height"], link: links.last ?? nil))
        case "style", "script", "title": hidden = max(0, hidden + (tag.isClosing ? -1 : 1))
        case "td": if tag.isClosing { add("  ") }
        case "p", "div", "center", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "details", "blockquote", "pre":
          endRow()
          if ["p", "div", "center"].contains(tag.name) || tag.name.first == "h" {
            if tag.isClosing {
              if centered.count > 1 { centered.removeLast() }
            } else {
              centered.append(MarkdownRow.isCentered(tag) ?? centered.last ?? false)
            }
            row.isCentered = centered.last ?? false
          }
          if !tag.isClosing, tag.name.first == "h" { row.heading = Int(tag.name.dropFirst()) }
          if !tag.isClosing, tag.name == "li" { add("\u{2022} ") }
        default: break
        }
        if tag.name == "summary", tag.isClosing { endRow() }
      }
    }
  }

  struct MarkdownRowView: View {
    let row: MarkdownRow
    let metrics: MarkdownMetrics
    let resolver: MarkdownURLResolver

    var body: some View {
      if row.pieces.count == 1 {
        view(row.pieces[0])
      } else {
        // Badges and pictures side by side, on as many lines as they need.
        MarkdownFlow(spacing: 4, isCentered: row.isCentered) {
          ForEach(Array(row.pieces.enumerated()), id: \.offset) { _, piece in view(piece) }
        }
      }
    }

    @ViewBuilder private func view(_ piece: MarkdownRow.Piece) -> some View {
      switch piece {
      case .text(let text):
        // Nested, so that a heading in Markdown keeps the font around it.
        (row.heading.map { SwiftUI.Text(text).font(.system(size: metrics.headingSizes[max(1, min($0, 6)) - 1], weight: .bold)) } ?? SwiftUI.Text(text))
          .multilineTextAlignment(row.isCentered ? .center : .leading)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      case .image(let source, let alt, let width, let height, let link):
        let image = MarkdownImageView(source: source, alt: alt, resolver: resolver, width: width, height: height)
        if let link {
          SwiftUI.Link(destination: link) { image }.buttonStyle(.plain)
        } else {
          image
        }
      case .rule:
        Divider()
      }
    }
  }

  /// Views in lines as wide as there's room for.
  struct MarkdownFlow: Layout {
    var spacing: CGFloat
    var isCentered = false

    private func lines(_ subviews: Subviews, width: CGFloat) -> [(range: Range<Int>, size: CGSize)] {
      var lines: [(Range<Int>, CGSize)] = []
      var start = 0
      var size = CGSize.zero
      for index in subviews.indices {
        let next = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
        if index > start, size.width + spacing + next.width > width {
          lines.append((start..<index, size))
          start = index
          size = .zero
        }
        size = CGSize(width: size.width + (index > start ? spacing : 0) + next.width, height: max(size.height, next.height))
      }
      if start < subviews.count { lines.append((start..<subviews.count, size)) }
      return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let lines = lines(subviews, width: proposal.width ?? .infinity)
      return CGSize(
        width: lines.map(\.size.width).max() ?? 0,
        height: lines.map(\.size.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      var y = bounds.minY
      for line in lines(subviews, width: bounds.width + 0.5) {
        var x = isCentered ? bounds.midX - line.size.width / 2 : bounds.minX
        for index in line.range {
          let proposal = ProposedViewSize(width: bounds.width, height: nil)
          let size = subviews[index].sizeThatFits(proposal)
          subviews[index].place(at: CGPoint(x: x, y: y + (line.size.height - size.height) / 2), proposal: proposal)
          x += size.width + spacing
        }
        y += line.size.height + spacing
      }
    }
  }

  /// A view as wide as a part of the room there is.
  struct MarkdownFraction: Layout {
    var fraction: CGFloat

    private func offered(_ proposal: ProposedViewSize) -> ProposedViewSize {
      ProposedViewSize(width: proposal.width.map { $0 * fraction }, height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      subviews.first?.sizeThatFits(offered(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
      subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }

  /// An image from the document: a file next to it or a web image.
  struct MarkdownImageView: View {
    let source: String
    let alt: String
    let resolver: MarkdownURLResolver
    /// An `<img>`'s, in points or percent
    var width: String?
    var height: String?

    var body: some View {
      if let url = resolver.resolveImage(source) {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            picture(image)
          } else if phase.error != nil {
            missing
          } else {
            ProgressView()
          }
        }
      } else {
        missing
      }
    }

    private var missing: some View {
      Label(alt.isEmpty ? (source as NSString).lastPathComponent : alt, systemImage: "photo").foregroundStyle(.secondary)
    }

    @ViewBuilder private func picture(_ image: SwiftUI.Image) -> some View {
      let width = MarkdownHTML.dimension(width), height = MarkdownHTML.dimension(height)
      let fitted = image.resizable().aspectRatio(contentMode: .fit)
      if let fraction = width.fraction {
        MarkdownFraction(fraction: min(1, fraction)) { fitted }
      } else if let height = height.points {
        fitted.frame(height: height).frame(maxWidth: width.points)
      } else if let width = width.points {
        fitted.frame(maxWidth: width)
      } else {
        // As large as it is, or as fits.
        ViewThatFits(in: .horizontal) {
          image
          fitted
        }
      }
    }
  }

#endif
