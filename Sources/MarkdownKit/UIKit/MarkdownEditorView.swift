#if canImport(UIKit)
  import SwiftUI
  import UIKit

  /// SwiftUI host adapter for the UIKit markdown editor. This is a thin
  /// `UIViewControllerRepresentable` wrapper around `MarkdownEditorViewController`
  /// (the actual editor is UIKit, not SwiftUI) — the iOS analogue of the macOS
  /// `MarkdownEditorView` (NSViewRepresentable) in the `MarkdownKit` module.
  public struct MarkdownEditorView: UIViewControllerRepresentable {
    /// Metrics used for this editor instance. Defaults to `MarkdownMetrics.standard`;
    /// pass a customized `MarkdownMetrics` to re-theme spacing/fonts/geometry.
    public var metrics: MarkdownMetrics
    /// Inflates the editor with this text on creation. `nil` (default) keeps the
    /// built-in sample document — a host that owns the content passes it explicitly.
    public var text: String?
    /// Called with the full document text after every user edit.
    public var onChange: @MainActor (String) -> Void
    /// Resolves relative image sources and links (see `MarkdownURLResolver`). Re-applied
    /// when its `documentURL` changes.
    public var resolver: MarkdownURLResolver
    /// Read-only viewer mode (see `EditorTextView.isReadOnly`).
    public var isReadOnly: Bool
    /// An in-page anchor (GitHub heading slug) to scroll to once the text is laid out;
    /// a new value scrolls again.
    public var anchor: String?
    /// Asked first when a link is activated; return true when handled.
    public var onOpenURL: (@MainActor (URL) -> Bool)?
    /// Puts the caret in the editor when it appears (a note just created): typing goes
    /// straight into it.
    public var startsEditing: Bool
    /// Formatting commands from the host (toolbar buttons, a Format menu) go to this editor.
    public var commands: MarkdownEditorCommands?
    var loadsRemoteImages = false
    var onRemoteImagesBlocked: (@MainActor (Bool) -> Void)?
    var confirmLink: (@MainActor (MarkdownLinkRequest) -> Void)?
    var barInsets: EdgeInsets?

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

    /// Runs the text under the host's bars: `insets` are their heights (a GeometryReader's `safeAreaInsets` around an
    /// editor that ignores the safe area). The text starts and ends inside them and scrolls under them; UIKit doesn't
    /// see SwiftUI's bars, so the host passes them.
    ///
    /// ```swift
    /// GeometryReader { proxy in MarkdownEditorView(text: text).underBars(proxy.safeAreaInsets) }
    ///   .ignoresSafeArea(.container, edges: .vertical)
    /// ```
    ///
    /// The keyboard is one of the bars: the editor runs under it too, the inset taking it in. The GeometryReader's
    /// bottom inset counts the keyboard, so an editor that kept out of it (SwiftUI's keyboard avoidance) was inset by
    /// the keyboard twice: on an iPhone the text had a strip of 86 points between the bars, and UIKit, keeping the
    /// caret's paragraph in it as the keyboard came and went or a line was typed, scrolled a three-line note's heading
    /// under the top bar.
    public func underBars(_ insets: EdgeInsets) -> some View {
      var copy = self
      copy.barInsets = insets
      return copy.ignoresSafeArea(.keyboard, edges: .bottom)
    }

    /// Asks the host before a link that needs the reader's go-ahead opens (`MarkdownLinkPolicy`); the host calls the
    /// request's `open()` on yes. Without it the editor asks with a system alert.
    public func onConfirmLink(_ action: @escaping @MainActor (MarkdownLinkRequest) -> Void) -> Self {
      var copy = self
      copy.confirmLink = action
      return copy
    }

    /// Applies the non-text configuration (cheap when unchanged).
    @MainActor private func configure(_ textView: EditorTextView, coordinator: Coordinator) {
      textView.onChange = onChange
      textView.onOpenURL = onOpenURL
      textView.onConfirmLink = confirmLink
      textView.onRemoteImagesBlocked = onRemoteImagesBlocked
      if textView.loadsRemoteImages != loadsRemoteImages { textView.loadsRemoteImages = loadsRemoteImages }
      commands?.textView = textView
      if textView.isReadOnly != isReadOnly { textView.isReadOnly = isReadOnly }
      if coordinator.resolvedDocument != resolver.documentURL || !coordinator.hasResolver {
        coordinator.hasResolver = true
        coordinator.resolvedDocument = resolver.documentURL
        textView.resolver = resolver
      }
    }

    @MainActor private func scrollToAnchorIfNeeded(_ textView: EditorTextView, coordinator: Coordinator) {
      guard let anchor, anchor != coordinator.appliedAnchor else { return }
      coordinator.appliedAnchor = anchor
      DispatchQueue.main.async { textView.scrollToAnchor(anchor) }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIViewController(context: Context) -> MarkdownEditorViewController {
      // Made with its text, resolver and mode: styled once, not as the sample and then again for each of them.
      let textView = EditorTextView(
        metrics: metrics, text: text ?? SampleDocument.text, resolver: resolver, isReadOnly: isReadOnly)
      let controller = MarkdownEditorViewController(metrics: metrics, textView: textView)
      context.coordinator.hasResolver = true
      context.coordinator.resolvedDocument = resolver.documentURL
      configure(textView, coordinator: context.coordinator)
      if let barInsets { controller.setBarInsets(top: barInsets.top, bottom: barInsets.bottom) }
      textView.selectedRange = NSRange(location: 0, length: 0)
      context.coordinator.appliedText = text
      scrollToAnchorIfNeeded(controller.textView, coordinator: context.coordinator)
      if startsEditing {
        DispatchQueue.main.async { controller.textView.becomeFirstResponder() }
      }
      return controller
    }

    /// Pushes a new `text` from the host into the editor and refreshes `onChange`. The
    /// text is applied only when the HOST changed it (compared with the value last
    /// applied), never just because it differs from the editor's contents — a host that
    /// passes its initial text and only listens to `onChange` would otherwise have every
    /// unrelated SwiftUI update roll the user's edits back.
    public func updateUIViewController(
      _ uiViewController: MarkdownEditorViewController, context: Context
    ) {
      let textView = uiViewController.textView
      configure(textView, coordinator: context.coordinator)
      if let barInsets { uiViewController.setBarInsets(top: barInsets.top, bottom: barInsets.bottom) }
      defer { scrollToAnchorIfNeeded(textView, coordinator: context.coordinator) }
      guard text != context.coordinator.appliedText else { return }
      context.coordinator.appliedText = text
      if let text, text != textView.text { textView.setText(text) }
    }

    @MainActor public final class Coordinator {
      /// The `text` value last pushed into the editor.
      var appliedText: String?
      var appliedAnchor: String?
      var resolvedDocument: URL?
      var hasResolver = false
    }
  }
#endif
