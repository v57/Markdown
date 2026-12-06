import ComponentKit
import SwiftData
import SwiftUI

/// The notes of the place chosen in the sidebar (`Navigator.item`), loaded for the rows under it (`PlaceNotes`), and
/// the notes that match the sidebar's search line.
@Observable final class NoteListModel {
  /// The listed notes, newest first; nil until the first load.
  var summaries: [NoteSummary]?
  /// The item `summaries` belong to.
  var loadedItem: LibraryItem?
  /// The notes that match the search line; nil while it is empty.
  var results: [SearchResult]?
}

/// The notes of the place chosen in the sidebar, right under its row as the tree's next level: pinned first, then
/// newest first (or by title), each with its first and second line. A place without notes offers a new one where the app
/// can write. `SidebarView` loads them into the `NoteListModel` in the environment; rows put this after a place's row,
/// one indent level deeper (`kitRowIndent`).
struct PlaceNotes: View {
  let item: LibraryItem
  @Environment(NoteListModel.self) private var model
  @Environment(FileActions.self) private var actions
  @Environment(Navigator.self) private var navigator
  @Environment(NotePreferences.self) private var preferences
  @KitStorage(NoteSort.key, store: ScreenshotDemo.settings) private var sortsByTitle = false

  var body: some View {
    if navigator.item == item, model.loadedItem == item, let summaries = model.summaries {
      if summaries.isEmpty {
        EmptyPlaceRow(item: item)
      } else {
        ForEach(NoteSort.sorted(summaries, pinned: preferences.pinned, byTitle: sortsByTitle)) { note in
          NoteRow(note: note, isPinned: preferences.isPinned(note.url))
            .renamesInPlace(note.url, actions: actions)
            .draggable(note.url)
        }
      }
    }
  }
}

/// The files opened on their own, right in their section: each with its first and second line, pinned first, then
/// newest first (or by title). Always listed, unlike a place's notes: the section holds nothing else, so it is the
/// place and no row stands before them.
struct OpenedFilesSection: View {
  let files: [URL]
  @State private var summaries: [NoteSummary]?
  @Environment(FolderLibrary.self) private var library
  @Environment(NotePreferences.self) private var preferences
  @KitStorage(NoteSort.key, store: ScreenshotDemo.settings) private var sortsByTitle = false

  private struct Key: Equatable {
    var files: [URL]
    var generation: Int
    var savedEdits: Int
  }

  var body: some View {
    KitSection("Files", meta: String(localized: "opened on their own"), systemImage: "doc.on.doc", hue: .gray) {
      ForEach(NoteSort.sorted(listed, pinned: preferences.pinned, byTitle: sortsByTitle)) { note in
        NoteRow(note: note, isPinned: preferences.isPinned(note.url))
          .draggable(note.url)
      }
    }
    .task(id: Key(files: files, generation: library.generation, savedEdits: library.savedEdits)) {
      let files = files
      let loaded = await Task.detached(priority: .userInitiated) { NoteSummaries.load(files) }.value
      if !Task.isCancelled, summaries != loaded { summaries = loaded }
    }
  }

  /// The loaded rows; until then (and for a file added since) the file's name.
  private var listed: [NoteSummary] {
    let loaded = (summaries ?? []).filter { files.contains($0.url) }
    let known = Set(loaded.map(\.url))
    return loaded
      + files.filter { !known.contains($0) }.map {
        NoteSummary(
          url: $0, modified: .distantPast, title: $0.deletingPathExtension().lastPathComponent, subtitle: nil)
      }
  }
}

/// How the sidebar orders a place's notes: pinned first, then by date edited (newest first) or by title.
enum NoteSort {
  static let key = "noteListSortsByTitle"

  static func sorted(_ notes: [NoteSummary], pinned: Set<URL>, byTitle: Bool) -> [NoteSummary] {
    var notes = notes
    if byTitle { notes.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
    return notes.filter { pinned.contains($0.url) } + notes.filter { !pinned.contains($0.url) }
  }
}

/// A place without notes: a row that starts one where the app can write.
private struct EmptyPlaceRow: View {
  let item: LibraryItem
  @Environment(FolderLibrary.self) private var library
  @Environment(Navigator.self) private var navigator
  @Environment(NotesLocation.self) private var notes
  @Environment(FileActions.self) private var actions
  @Query(sort: \SidebarFolder.addedAt) private var folders: [SidebarFolder]

  var body: some View {
    if item != .openedFiles, let dir = newNoteDirectory {
      SidebarRow("New Note", subtitle: "No notes here yet.", systemImage: "square.and.pencil")
        .action { actions.newNote(in: dir) }
    } else {
      SidebarRow(
        "No Notes", subtitle: item == .openedFiles ? "Files you open from \(KitDesktop.fileManagerName) appear here." : nil,
        systemImage: "note.text", hue: .gray)
    }
  }

  /// The listed folder when the app can write there, otherwise the notes folder.
  private var newNoteDirectory: URL? {
    if case .folder(let dir) = item, FolderLibrary.isDirectory(dir),
      library.root(of: dir, roots: library.roots(folders)) != nil
    {
      return dir
    }
    return notes.url
  }
}

/// A note's context menu: pin, rename, encrypt, show, share, and remove or delete.
struct NoteMenu: View {
  let url: URL
  /// Rename… renames in the note's sidebar row (a place's notes) instead of the Rename prompt (search results).
  var renamesInPlace = false
  @Environment(FolderLibrary.self) private var library
  @Environment(Navigator.self) private var navigator
  @Environment(FileActions.self) private var actions
  @Environment(NotePreferences.self) private var preferences
  @Environment(\.modelContext) private var context
  @Query(sort: \SidebarFolder.addedAt) private var folders: [SidebarFolder]

  var body: some View {
    Button(preferences.isPinned(url) ? "Unpin Note" : "Pin Note", systemImage: preferences.isPinned(url) ? "pin.slash" : "pin") {
      withAnimation { preferences.togglePin(url) }
    }
    Divider()
    if isDeletable {
      Button("Rename…", systemImage: "pencil") { actions.beginRename(url, inPlace: renamesInPlace) }
      if actions.canToggleEncryption(url) {
        let encrypted = NoteFiles.isEncrypted(url)
        Button(encrypted ? "Decrypt Note" : "Encrypt Note", systemImage: encrypted ? "lock.open" : "lock") {
          actions.setEncrypted(url, !encrypted)
        }
        .kitMenuPreview(encryptionPreview(encrypted))
      }
    }
    #if os(macOS) || os(Windows)
      KitOpenWithRow.file(url)
    #endif
    KitMenuShare(items: [url])
    Divider()
    if let folder = folders.first(where: { $0.isFile && $0.path == url.path }) {
      Button("Remove from List", systemImage: "minus.circle") {
        remove(folder, library: library, navigator: navigator, context: context)
      }
    } else if isDeletable {
      #if os(macOS) || os(Windows)
        Button("Move to Trash", systemImage: "trash", role: .destructive) { actions.delete(url) }
      #else
        Button("Delete…", systemImage: "trash", role: .destructive) { actions.delete(url) }
      #endif
    }
  }

  /// Anything inside a root, but not a root itself.
  private var isDeletable: Bool {
    let roots = library.roots(folders)
    return library.root(of: url, roots: roots) != nil && !roots.contains(url)
  }
}

/// What Encrypt Note and Decrypt Note do, in the menu's preview panel.
func encryptionPreview(_ encrypted: Bool) -> String {
  encrypted ? String(localized: "Takes the encryption off this note, so it’s saved as plain text.") : String(localized: "Saves this note encrypted.")
}

extension KitOpenWithRow {
  /// Open With for a note or a file: Code, then the file manager. An encrypted note leaves Code out, which would show
  /// it scrambled.
  @MainActor static func file(_ url: URL) -> KitOpenWithRow {
    let name = url.lastPathComponent
    return KitOpenWithRow([
      NoteFiles.isEncrypted(url)
        ? nil : .app("dev.v57.code", name: "Code", opening: [url], preview: "Opens \(name) in Code."),
      .fileManager(revealing: [url], preview: "Shows \(name) in \(KitDesktop.fileManagerName)."),
    ])
  }
}

/// What a right click on several selected notes does to all of them: pin, encrypt, show, share and trash. Notes the app
/// can't change (a file opened on its own) stay out of what changes them.
struct NotesMenu: View {
  let urls: [URL]
  /// Runs after an action that changes the notes (they may be renamed or gone): the selection is over.
  var didChange: () -> Void
  @Environment(FolderLibrary.self) private var library
  @Environment(FileActions.self) private var actions
  @Environment(NotePreferences.self) private var preferences
  @Query(sort: \SidebarFolder.addedAt) private var folders: [SidebarFolder]

  var body: some View {
    let pins = urls.allSatisfy(preferences.isPinned)
    Button(pins ? "Unpin \(count)" : "Pin \(count)", systemImage: pins ? "pin.slash" : "pin") {
      withAnimation { preferences.setPinned(urls, !pins) }
    }
    let changeable = urls.filter(isDeletable)
    let encryptable = changeable.filter(actions.canToggleEncryption)
    if !encryptable.isEmpty {
      Divider()
      if encryptable.contains(where: { !NoteFiles.isEncrypted($0) }) {
        Button("Encrypt \(count)", systemImage: "lock") { setEncrypted(encryptable, true) }
      }
      if encryptable.contains(where: NoteFiles.isEncrypted) {
        Button("Decrypt \(count)", systemImage: "lock.open") { setEncrypted(encryptable, false) }
      }
    }
    #if os(macOS) || os(Windows)
      Button("Show in \(KitDesktop.fileManagerName)", systemImage: "folder") { KitDesktop.reveal(urls) }
    #endif
    KitMenuShare(items: urls)
    if !changeable.isEmpty {
      Divider()
      #if os(macOS) || os(Windows)
        Button("Move \(changeable.count) to Trash", systemImage: "trash", role: .destructive) { trash(changeable) }
      #else
        Button("Delete \(changeable.count)…", systemImage: "trash", role: .destructive) { trash(changeable) }
      #endif
    }
  }

  private var count: String { String(localized: "\(urls.count) Notes") }

  private func setEncrypted(_ urls: [URL], _ encrypted: Bool) {
    for url in urls { actions.setEncrypted(url, encrypted) }
    didChange()
  }

  private func trash(_ urls: [URL]) {
    actions.delete(urls)
    didChange()
  }

  /// Anything inside a root, but not a root itself.
  private func isDeletable(_ url: URL) -> Bool {
    let roots = library.roots(folders)
    return library.root(of: url, roots: roots) != nil && !roots.contains(url)
  }
}

/// The notes that match the sidebar's search line, above the places while it holds text.
struct NoteSearchSection: View {
  @Environment(NoteListModel.self) private var model
  @Environment(WindowState.self) private var window

  var body: some View {
    if !window.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty, let results = model.results {
      KitSection(
        "Search", meta: results.isEmpty ? String(localized: "No results") : String(localized: "\(results.count) results"),
        systemImage: "magnifyingglass", status: results.isEmpty ? .failed : .idle
      ) {
        ForEach(results) { result in
          SidebarRow(value: result.url, result.title) { EmptyView() }
            .subtitle {
              VStack(alignment: .leading, spacing: 1) {
                if let snippet = result.snippet { Text(snippet).foregroundStyle(.kitSecondary) }
                Text(result.location).foregroundStyle(.kitTertiary)
              }
            }
        }
      }
    }
  }
}

// MARK: - Loading

extension NoteListModel {
  /// Lists the notes of `item`: a folder's own, the files opened on their own, or every note in the notes folder.
  func load(_ item: LibraryItem?, library: FolderLibrary, notes: NotesLocation, folders: [SidebarFolder]) async {
    guard let item else {
      summaries = []
      loadedItem = nil
      return
    }
    let urls: [URL]
    switch item {
    case .folder(let dir):
      urls = library.children(of: dir).filter { !$0.isDirectory }.map(\.url)
    case .openedFiles:
      urls = folders.filter(\.isFile).compactMap { library.url(for: $0) }
    case .allNotes:
      guard let root = notes.url else { return }
      urls = await Task.detached(priority: .userInitiated) { NoteSummaries.allNotes(in: root) }.value
    }
    let loaded = await Task.detached(priority: .userInitiated) { NoteSummaries.load(urls) }.value
    guard !Task.isCancelled else { return }
    // Set only when they differ: each set builds the place's rows again (a reload or a save often finds them the same).
    if summaries != loaded { summaries = loaded }
    if loadedItem != item { loadedItem = item }
  }

  /// Searches every note a moment after typing pauses (the task restarts per keystroke).
  func search(_ query: String, scope: SearchScope) async {
    let query = query.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else {
      results = nil
      return
    }
    try? await Task.sleep(for: .milliseconds(250))
    guard !Task.isCancelled else { return }
    let found = await scope.search(query)
    guard !Task.isCancelled else { return }
    results = found
  }
}

/// A note in the sidebar, as Shell shows one: its first line (a pin when pinned), then its second line.
private struct NoteRow: View {
  let note: NoteSummary
  let isPinned: Bool

  var body: some View {
    SidebarRow(value: note.url, note.title, subtitle: note.subtitle) { EmptyView() }
      .titleAccessory {
        if isPinned {
          Image(systemName: "pin.fill")
            .imageScale(.small)
            .foregroundStyle(Hue.orange.fill)
            .kitFont(.caption)
            .accessibilityLabel("Pinned")
        }
      }
  }
}

/// Loads the names the sidebar gives `urls` (`NoteSummaries.titles`: a note's first line, else its file name) into
/// `titles`, off the main thread, and again when the library reloads or a note is saved: lists of notes that only
/// know their files (Recent, the welcome, Quick Open) name them as the sidebar does.
private struct NoteTitlesLoader: ViewModifier {
  let urls: [URL]
  @Binding var titles: [URL: String]
  @Environment(FolderLibrary.self) private var library

  private struct Key: Equatable {
    var urls: [URL]
    var generation: Int
    var savedEdits: Int
  }

  func body(content: Content) -> some View {
    content.task(id: Key(urls: urls, generation: library.generation, savedEdits: library.savedEdits)) {
      let urls = urls
      let loaded = await Task.detached(priority: .userInitiated) { NoteSummaries.titles(of: urls) }.value
      if !Task.isCancelled, loaded != titles { titles = loaded }
    }
  }
}

extension View {
  /// Names `urls` as the sidebar does, in `titles` (see `NoteTitlesLoader`); until loaded a note goes by its file name.
  func noteTitles(of urls: [URL], into titles: Binding<[URL: String]>) -> some View {
    modifier(NoteTitlesLoader(urls: urls, titles: titles))
  }
}
