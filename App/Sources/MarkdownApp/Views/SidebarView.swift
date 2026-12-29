import ComponentKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VaultKit
import VaultUI

/// The sidebar: where notes live. All Notes and the notes folder with its folders, connected GitHub repositories,
/// the projects the v57 apps share (on the Mac and Windows; a project's folder joins once the user grants it), and
/// files opened on their own. Choosing a place lists its notes right under its row (`PlaceNotes`), and the note picked
/// there shows beside it. The kit's sidebar: a card per kind of place, the search results while searching, and the bar
/// at the bottom (search, new note and folder, the sidebar toggle).
struct SidebarView: View {
  /// The split's columns, for the bar's sidebar toggle (nil on iPhone, where the note is pushed).
  var columnVisibility: Binding<NavigationSplitViewVisibility>?
  /// On iPhone: the column shown; a pick shows the note column, also for the note already shown before going back.
  /// A binding, not a closure: a closure compares unequal on every update of the window, which built the sidebar again.
  @Binding var compactColumn: NavigationSplitViewColumn
  @State private var list = NoteListModel()
  /// The window's account (Personal outside a `VaultAccountScope`, as in the screenshot demo).
  @Environment(\.vault) private var windowVault
  @Environment(FolderLibrary.self) private var library
  /// What a dropped folder that isn't a project holds, offered to the vault; `offeredFolders` are the folders as
  /// dropped (with their access), added once the sheet makes them projects.
  @State private var importOffer: VaultImportOffer?
  @State private var offeredFolders: [URL] = []
  @Environment(Navigator.self) private var navigator
  @Environment(NotesLocation.self) private var notes
  @Environment(FileActions.self) private var actions
  @Environment(RepositoryStore.self) private var repositories
  @Environment(WindowState.self) private var window
  @Environment(\.modelContext) private var context
  @Query(sort: \SidebarFolder.addedAt) private var folders: [SidebarFolder]
  @State private var isDropTargeted = false
  @State private var allNotesCount: Int?
  @State private var showsNotesMenu = false
  /// iPhone and iPad have no Settings window: the notes menu opens Privacy.
  @State private var showsPrivacy = false
  @State private var showsInterface = false
  @KitStorage(NoteSort.key, store: ScreenshotDemo.settings) private var sortsByTitle = false
  #if os(macOS) || os(Windows)
    @Environment(NotePreferences.self) private var preferences
    /// The shared project whose folders and notes the sidebar shows (a vault project id, "" for none): the window's.
    @SceneStorage("sidebar.project") private var pickedProject = ""
    /// The project groups closed in the shared projects section (vault group ids).
    @KitStorage("CollapsedProjectGroups", store: ScreenshotDemo.settings) private var collapsedGroups = KitIDSet()
    /// The shared projects and groups removed from the list (vault ids): Markdown's own, the other apps keep them.
    /// Adding a project's folder again brings it back.
    @KitStorage("RemovedProjects", store: ScreenshotDemo.settings) private var removedProjects = KitIDSet()
  #endif
  #if os(Windows)
    /// Choose Notes Folder… shows the system's folder picker.
    @State private var isChoosingNotesFolder = false
  #endif

  var body: some View {
    @Bindable var window = window
    NotesSidebar(columnVisibility: columnVisibility, compactColumn: $compactColumn, isDeletable: isDeletable) {
      // The window's account, while there is more than Personal.
      VaultAccountPicker(meta: allNotesCount.map { String(localized: "\($0) notes") })
      // While the search line holds text, its results stand in for the places: after them they were out of sight,
      // under the keyboard the search line had brought up on an iPhone.
      if window.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
        RecentNotesSection()
        // A place with many folders keeps its title in view while they scroll by.
        notesSection.kitSticky()
        if !repositories.repositories.isEmpty { GitHubSection().kitSticky() }
        #if os(macOS) || os(Windows)
          projectsSection.kitSticky()
        #endif
        if !openedFiles.isEmpty { filesSection }
      }
      NoteSearchSection()
    } bottomBar: {
      Button("New Note", systemImage: "square.and.pencil") { newNote() }
        .disabled(notes.url == nil)
        .kitHelp("New Note", shortcut: "⌘N")
      Button("New Folder", systemImage: "folder.badge.plus") { newFolder() }
        .disabled(notes.url == nil)
        .kitHelp("New Folder", shortcut: "⇧⌘N")
    }
    .environment(list)
    // Files dropped anywhere on the sidebar join it (and a shared project's folder, its access).
    .kitDropTarget(isDropTargeted, cornerRadius: KitMetrics.radiusCard)
    .dropDestination(for: URL.self) { urls, _ in
      add(urls.filter(\.isFileURL))
    } isTargeted: { isDropTargeted = $0 }
    #if os(Windows)
      .fileImporter(isPresented: $isChoosingNotesFolder, allowedContentTypes: [.folder]) { result in
        if case .success(let folder) = result { notes.choose(folder) }
      }
    #endif
    .task(id: CountKey(root: notes.url, generation: library.generation)) {
      await countAllNotes()
      if !Task.isCancelled { window.hasCountedNotes = true }
    }
    .modifier(PlaceNotesLoader(list: list, folders: folders))
    .modifier(NoteSearchLoader(list: list, folders: folders))
    .kitSheet(isPresented: $window.isConnectingGitHub) { GitHubConnectView() }
    .kitInterfaceSheet(isPresented: $showsInterface)
    .kitSheet(isPresented: $showsPrivacy) {
      KitSheet(title: "Privacy", systemImage: "hand.raised", hue: .blue, onClose: { showsPrivacy = false }) {
        VaultICloudCard()
      }
    }
    .kitNotice(
      repositories.message?.title ?? "",
      message: Binding(get: { repositories.message?.text }, set: { if $0 == nil { repositories.message = nil } }),
      systemImage: "arrow.triangle.branch", hue: .purple)
    .kitNotice("Couldn’t Add Folder", message: Bindable(library).lastError)
    #if os(macOS) || os(Windows)
      // A place inside a shared project (picked, or reached by a link, Quick Open or search) shows that project.
      .modifier(PlaceFollower(follow: follow))
    #endif
    // A dropped folder that isn't a project: offered as one, with what else it holds (`FolderLibrary.notProjects`).
    .onChange(of: library.notProjects) { _, folders in offer(folders) }
    .kitSheet(item: $importOffer) { offer in
      VaultImportSheet(offer, vault: windowVault ?? .shared, app: "Markdown") { added in addOffered(added) }
    }
    .navigationTitle("Markdown")
    // The bottom bar has the toggle; the note's Show Sidebar button brings it back.
    .toolbar(removing: .sidebarToggle)
  }

  // MARK: - Sections

  /// All Notes, the notes folder itself (notes not in a folder) and its folders.
  private var notesSection: some View {
    KitSection(
      storageName, meta: notesMeta, systemImage: notes.isICloud ? "icloud" : "doc.text", hue: .blue
    ) {
      if let root = notes.url {
        let _ = library.generation
        SidebarRow("All Notes", systemImage: "note.text") {
          Text("\(allNotesCount ?? 0)")
        }
        .place(.allNotes)
        PlaceNotes(item: .allNotes).kitRowIndent(1)
        FileTreeRow(node: FileNode(url: root, isDirectory: true), isRoot: true, title: "Notes", showsChildren: false)
        ForEach(library.children(of: root).filter(\.isDirectory)) { child in
          FileTreeRow(node: child)
        }
        // With no notes yet (on iPhone the welcome isn't the first screen), something to try right here.
        if allNotesCount == 0 {
          SectionEmptyActions("Each note is a Markdown file. Start with a few to read and edit.") {
            Button("Add Sample Notes", systemImage: "text.book.closed") { window.perform?(.sampleNotes) }
            Button("Connect GitHub Repository…", systemImage: "arrow.triangle.branch") {
              window.isConnectingGitHub = true
            }
          }
        }
      } else {
        EmptyState(systemImage: "doc.text", title: "Loading Notes", status: .working)
      }
    } accessory: {
      HStack(spacing: 2) {
        // The bottom bar is full on a narrow sidebar (search, where the notes are, New Note, New Folder, the toggle).
        Button("Quick Open…", systemImage: "text.magnifyingglass") { window.isQuickOpenShown = true }
          .labelStyle(.iconOnly)
          .kitHelp("Quick Open…", shortcut: "⌘K", meta: "Find a note by its name or by what it says")
        notesMenu
      }
    }
    .headerHelp(
      storageName,
      meta: notes.isICloud
        ? "Notes are files in \(notes.url?.lastPathComponent ?? "Notes") and sync through iCloud, encrypted."
        : "Notes are plain files on this \(KitDevice.nameInSentence).")
  }

  private var notesMeta: [String] {
    let count = allNotesCount.map { String(localized: "\($0) notes") }
    return [count ?? "", notes.isICloud ? "iCloud" : String(localized: "plain files")]
  }

  /// New notes and folders, how notes are sorted, and (on the Mac) where the notes are as files.
  private var notesMenu: some View {
    Button("Add", systemImage: "plus") { showsNotesMenu = true }
      .labelStyle(.iconOnly)
      .kitHelp("Add", meta: "A note, a folder or a GitHub repository")
      .kitMenu(isPresented: $showsNotesMenu) {
        Button("New Note", systemImage: "square.and.pencil") { newNote() }
        Button("New Folder", systemImage: "folder.badge.plus") { newFolder() }
        Button("Add Sample Notes", systemImage: "text.book.closed") { window.perform?(.sampleNotes) }
        Button("Connect GitHub Repository…", systemImage: "arrow.triangle.branch") { window.isConnectingGitHub = true }
        KitMenuSection("Sort Notes By") {
          KitMenuOptions(selection: $sortsByTitle, options: [("Date Edited", false), ("Title", true)])
        }
        #if os(macOS) || os(Windows)
          if let folder = notes.url {
            Divider()
            Button("Show Notes Folder in \(KitDesktop.fileManagerName)", systemImage: "folder") {
              KitDesktop.reveal([folder])
            }
            Button("Choose Notes Folder…", systemImage: "folder.badge.gearshape") { chooseNotesFolder() }
              .kitMenuPreview("Picks the folder your notes are kept in.")
          }
        #elseif os(iOS) || os(Android)
          Divider()
          Button("Privacy…", systemImage: "hand.raised") { showsPrivacy = true }
        #endif
        #if !os(macOS)
          Button("Sounds & Motion…", systemImage: "speaker.wave.2") { showsInterface = true }
        #endif
      }
      .disabled(notes.url == nil)
  }

  private var filesSection: some View {
    OpenedFilesSection(files: openedFiles.compactMap { library.url(for: $0) })
  }

  private var storageName: LocalizedStringKey { "On My \(KitDevice.name)" }

  private var openedFiles: [SidebarFolder] { folders.filter(\.isFile) }

  // MARK: - All Notes

  private struct CountKey: Equatable {
    var root: URL?
    var generation: Int
  }

  private func countAllNotes() async {
    guard let root = notes.url else { return }
    let count = await Task.detached(priority: .utility) {
      NoteSummaries.allNotes(in: root).count
    }.value
    guard !Task.isCancelled else { return }
    allNotesCount = count
  }

  // MARK: - Actions

  /// A new note in the listed folder, otherwise in the notes folder.
  private func newNote() {
    guard let dir = newItemDirectory else { return }
    if navigator.item == nil || navigator.item == .openedFiles { navigator.item = .folder(dir) }
    actions.newNote(in: dir)
  }

  /// The listed folder when the app can write there, otherwise the notes folder.
  private var newItemDirectory: URL? {
    if case .folder(let dir) = navigator.item, FolderLibrary.isDirectory(dir),
      library.root(of: dir, roots: library.roots(folders)) != nil
    {
      return dir
    }
    return notes.url
  }

  /// Where a new folder goes: the listed folder, otherwise the notes folder.
  private func newFolder() {
    if case .folder(let dir) = navigator.item, FolderLibrary.isDirectory(dir),
      library.root(of: dir, roots: library.roots(folders)) != nil
    {
      actions.newFolder(in: dir)
    } else if let root = notes.url {
      actions.newFolder(in: root)
    }
  }

  /// Anything inside a root, but not a root itself (those are removed from the sidebar).
  private func isDeletable(_ url: URL) -> Bool {
    let roots = library.roots(folders)
    return library.root(of: url, roots: roots) != nil && !roots.contains(url)
  }

  /// Scans folders that aren't projects (inside their drop's access) and offers what the vault lacks; with nothing
  /// to offer, says why the folder isn't listed.
  private func offer(_ folders: [URL]) {
    // The screenshot demo's folders are made up, never the user's to add (on an iPad, Atlas Docs isn't a project).
    guard !folders.isEmpty, !ScreenshotDemo.isOn else { return }
    let store = (windowVault ?? .shared).store
    Task {
      let started = folders.map { $0.startAccessingSecurityScopedResource() }
      let offer = await VaultImportOffer.scan(folders, store: store)
      for (folder, started) in zip(folders, started) where started { folder.stopAccessingSecurityScopedResource() }
      if let offer {
        offeredFolders = folders
        importOffer = offer
      } else {
        library.lastError =
          "“\(folders[0].lastPathComponent)” isn’t one of your projects. Markdown shows the notes folder, connected GitHub repositories and the projects the v57 apps share."
      }
    }
  }

  /// The dropped folders the sheet just made projects join the sidebar, with the access the drop gave.
  private func addOffered(_ added: [URL]) {
    let paths = Set(added.map { FolderLibrary.canonical($0).path })
    let folders = offeredFolders.filter { paths.contains(FolderLibrary.canonical($0).path) }
    offeredFolders = []
    guard !folders.isEmpty else { return }
    library.projectPaths.formUnion(folders.map { FolderLibrary.canonical($0).path })
    add(folders)
  }

  /// Adds dropped files (and a shared project's folder) and shows the first.
  @discardableResult
  private func add(_ urls: [URL]) -> Bool {
    let added = library.add(urls, existing: folders, context: context)
    #if os(macOS) || os(Windows)
      restoreProjects(at: added)
    #endif
    if let first = added.first { navigator.open(first) }
    return !added.isEmpty
  }

  #if os(macOS) || os(Windows)
    /// Picks the folder the notes are kept in as files (the sandbox needs the user's pick).
    private func chooseNotesFolder() {
      #if os(Windows)
        isChoosingNotesFolder = true
      #else
        Task {
          guard
            let folder = await KitDesktop.chooseFolders(
              prompt: String(localized: "Use for Notes"),
              message: String(localized: "Your notes are written to this folder as Markdown files and stay in sync with it."),
              canCreateDirectories: true
            ).first
          else { return }
          notes.choose(folder)
        }
      #endif
    }

    /// The projects the v57 apps share (added in Code, Git and the others, through the vault): VaultUI's projects
    /// section, folded away by default once a project is picked (a project can hold many files), the picked project's
    /// folders and notes in its section under it. The sandbox only opens a folder the user picks, so picking a
    /// project the app has never opened shows an open panel on it, once. Which groups are closed, and which projects are
    /// removed from the list, are Markdown's own.
    @ViewBuilder private var projectsSection: some View {
      let tree = listedProjects(SidebarProjects.tree(windowVault ?? .shared))
      if !tree.isEmpty {
        VaultProjectsSection(
          tree,
          selection: Binding(
            get: { pickedProject.isEmpty || sidebarFolder(id: pickedProject, in: tree) == nil ? nil : pickedProject },
            set: { id in if let project = id.flatMap({ tree.node(id: $0)?.project }) { pick(project) } }),
          layout: .folding, sort: .recent, key: "sidebarProjects", collapsedGroups: $collapsedGroups.ids
        ) { project in
          if let folder = sidebarFolder(of: project) { ProjectFolderRows(folder: folder) { closeProject(folder) } }
        } menu: {
          EmptyView()
        }
        .recent { preferences.projectsOpened[$0.id] }
        .rowMenu { project in
          if let folder = sidebarFolder(of: project) {
            ProjectFolderMenu(folder: folder) { closeProject(folder) }
          } else {
            Button("Open in Markdown…", systemImage: "folder.badge.plus") { addProject(project) }
          }
        }
        .removable { ids in
          removeProjects(ids, closing: ids.compactMap { tree.node(id: $0)?.project })
        }
        .animation(.kit, value: Self.ids(tree.roots))
      }
    }

    /// The shared projects without the ones removed from the list, alone or with a group they are in.
    private func listedProjects(_ tree: VaultProjectTree) -> VaultProjectTree {
      let removed = removedProjects.ids
      guard !removed.isEmpty else { return tree }
      return tree.filter { project in
        !removed.contains(project.id) && !tree.ancestors(of: project.id).contains { removed.contains($0.id) }
      }
    }

    /// Removes projects and groups (vault ids) from the list, and closes the open ones among `projects`.
    private func removeProjects(_ ids: [String], closing projects: [VaultProject]) {
      for folder in projects.compactMap(sidebarFolder(of:)) { closeProject(folder) }
      removedProjects.ids.formUnion(ids)
    }

    /// Brings back the removed projects whose folders were just added, with the groups they are in.
    private func restoreProjects(at urls: [URL]) {
      guard !removedProjects.ids.isEmpty else { return }
      let tree = SidebarProjects.tree(windowVault ?? .shared)
      let paths = Set(urls.map { FolderLibrary.canonical($0).path })
      for project in tree.projects() {
        guard let url = SidebarProjects.url(of: project), paths.contains(FolderLibrary.canonical(url).path) else {
          continue
        }
        removedProjects.ids.subtract([project.id] + tree.ancestors(of: project.id).map(\.id))
      }
    }

    /// The sidebar folder that gives the app the project's folder, once the user picked it.
    private func sidebarFolder(of project: VaultProject) -> SidebarFolder? {
      guard let url = SidebarProjects.url(of: project) else { return nil }
      let path = FolderLibrary.canonical(url).path
      return folders.first { !$0.isFile && $0.path == path }
    }

    private func sidebarFolder(id: String, in tree: VaultProjectTree) -> SidebarFolder? {
      tree.node(id: id)?.project.flatMap(sidebarFolder(of:))
    }

    /// Shows a project: its folder's notes, once the app may open it; otherwise asks for the folder first.
    private func pick(_ project: VaultProject) {
      guard let folder = sidebarFolder(of: project), let url = library.url(for: folder) else {
        addProject(project)
        return
      }
      pickedProject = project.id
      preferences.openedProject(project.id)
      navigator.choose(
        .folder(url), notesFolder: notes.url, openedFiles: Set(folders.filter(\.isFile).map(\.path)))
    }

    /// The project whose folder holds `folder` becomes the shown one.
    private func follow(_ folder: URL) {
      let tree = listedProjects(SidebarProjects.tree(windowVault ?? .shared))
      let path = FolderLibrary.canonical(folder).path
      let project = tree.projects().first { project in
        guard let url = SidebarProjects.url(of: project) else { return false }
        let root = FolderLibrary.canonical(url).path
        return path == root || path.hasPrefix(root + "/")
      }
      guard let project, project.id != pickedProject else { return }
      pickedProject = project.id
      preferences.openedProject(project.id)
    }

    /// Takes the project's folder out of the sidebar (the project stays listed; picking it opens it again, with the
    /// access the user granted).
    private func closeProject(_ folder: SidebarFolder) {
      remove(folder, library: library, navigator: navigator, context: context)
    }

    /// Every group and project id in the tree, for the list's animation.
    private static func ids(_ nodes: [VaultProjectTree.Node]) -> [String] {
      nodes.flatMap { [$0.id] + ids($0.children) }
    }

    private func addProject(_ project: VaultProject) {
      guard let url = SidebarProjects.url(of: project) else { return }
      // The demo's projects are in its own temporary folder (or `--add-folder`'s), without asking.
      if ScreenshotDemo.isOn, !ScreenshotDemo.flag("--asks-for-folders") {
        if add([url]) { follow(url) }
        return
      }
      // Without the sandbox the folder opens as it is. In it, the access the user gave this folder or one around it;
      // else the open panel, on the folder with every project: choosing that one opens them all from now on.
      let projects = SidebarProjects.tree(windowVault ?? .shared).projects().compactMap(SidebarProjects.url(of:))
      Task {
        guard let opened = await VaultFolderAccess.request(url, name: project.name, among: projects, grants: library.grants)
        else { return }
        if add([opened]) { follow(opened) }
      }
    }
  #endif
}

/// The kit's sidebar around the places, with the selection: the shown note, or several notes selected together. A view
/// of its own: making the selection's `Binding(get:set:)` reads it at once, so in `SidebarView`'s body every new note
/// built the whole sidebar again. Here the places come in built and stay the same value when only the selection changes.
private struct NotesSidebar<Content: View, BottomBar: View>: View {
  var columnVisibility: Binding<NavigationSplitViewVisibility>?
  @Binding var compactColumn: NavigationSplitViewColumn
  /// Anything inside a root, but not a root itself (those are removed from the sidebar).
  let isDeletable: (URL) -> Bool
  let content: Content
  let bottomBar: BottomBar
  @Environment(Navigator.self) private var navigator
  @Environment(NotesLocation.self) private var notes
  @Environment(FileActions.self) private var actions
  @Environment(WindowState.self) private var window
  @Environment(RepositoryStore.self) private var repositories
  @Environment(\.modelContext) private var context
  /// The notes selected together (⌘-click, ⇧-click, ⇧↑↓) while more than one is; the shown note stays as it was.
  @State private var selectedNotes: Set<URL> = []

  init(
    columnVisibility: Binding<NavigationSplitViewVisibility>?, compactColumn: Binding<NavigationSplitViewColumn>,
    isDeletable: @escaping (URL) -> Bool, @ViewBuilder content: () -> Content, @ViewBuilder bottomBar: () -> BottomBar
  ) {
    self.columnVisibility = columnVisibility
    _compactColumn = compactColumn
    self.isDeletable = isDeletable
    self.content = content()
    self.bottomBar = bottomBar()
  }

  var body: some View {
    @Bindable var window = window
    KitSidebar(
      selection: noteSelection, searchText: $window.searchQuery, searchPrompt: "Search Notes",
      columnVisibility: columnVisibility
    ) {
      content
    } bottomBar: {
      bottomBar
    }
    .selectionContextMenu { (urls: Set<URL>) in noteMenu(urls) }
    .status { Label(storageStatus, systemImage: notes.isICloud ? "icloud" : KitDevice.systemImage).labelStyle(.titleOnly) }
    .activity(activities)
    #if os(macOS) || os(Windows)
      .onDeleteCommand {
        let urls = noteSelection.wrappedValue.filter(isDeletable)
        if urls.count == 1 { actions.delete(urls[urls.startIndex]) } else if !urls.isEmpty { deleteSelected(Array(urls)) }
      }
    #endif
    // Showing another note (a link, Quick Open, a new note) ends a selection of several.
    .onChange(of: navigator.selection) { selectedNotes = [] }
  }

  /// Where the notes are, at the start of the bottom bar.
  private var storageStatus: String { notes.isICloud ? "iCloud" : String(localized: "On This \(KitDevice.name)") }

  /// What the app is doing now, above the bottom bar: a note whose edit isn't on disk, notes changed here and on
  /// GitHub that wait to be merged, a repository pulling or pushing, and changes not pushed yet. All from what the
  /// window already knows (`WindowState.saveFailure`, `RepositoryStore`); nothing here contacts GitHub.
  private var activities: [SidebarActivity] {
    var lines: [SidebarActivity] = []
    if let failure = window.saveFailure {
      lines.append(
        SidebarActivity(
          id: "save", String(localized: "Couldn’t Save"), detail: FileActions.shownName(failure.file),
          systemImage: "doc.text", hue: .red, status: .failed(failure.message)
        ) { show(failure.file) })
    }
    for repository in repositories.repositories {
      let directory = repositories.directory(for: repository)
      for path in repositories.conflictCopies[repository.fullName] ?? [] {
        let copy = directory.appendingPathComponent(path)
        lines.append(
          SidebarActivity(
            id: "conflict:\(copy.path)", FileActions.shownName(copy),
            detail: String(localized: "Changed here and on GitHub"), systemImage: "arrow.triangle.merge", hue: .yellow,
            status: .failed(nil)
          ) { show(copy) })
      }
    }
    // A repository being connected isn't in the list yet: its line has nowhere to go.
    for (name, activity) in repositories.activity.sorted(by: { $0.key < $1.key }) {
      let repository = repositories.repositories.first { $0.fullName == name }
      lines.append(
        SidebarActivity(
          id: "sync:\(name)", String(localized: String.LocalizationValue(activity)), detail: name,
          systemImage: "arrow.triangle.branch", hue: .purple, status: .working,
          action: repository.map { repository in { list(repository) } }))
    }
    for repository in repositories.repositories where repositories.activity[repository.fullName] == nil {
      guard let count = repositories.changeCounts[repository.fullName], count > 0 else { continue }
      lines.append(
        SidebarActivity(
          id: "changes:\(repository.fullName)", String(localized: "\(count) changes to push"),
          detail: repository.fullName, systemImage: "arrow.up", hue: .purple, status: .paused()
        ) { list(repository) })
    }
    return lines
  }

  /// Shows a note the card names (on iPhone, its column).
  private func show(_ url: URL) {
    navigator.open(url)
    compactColumn = .detail
  }

  /// Lists a repository's notes, as a tap on its row does.
  private func list(_ repository: RepositoryState) {
    let openedFiles = context.sidebarFolders().filter(\.isFile).map(\.path)
    navigator.choose(
      .folder(repositories.directory(for: repository)), notesFolder: notes.url, openedFiles: Set(openedFiles))
  }

  /// The sidebar's selection is the shown note (not a folder shown by its README), or several notes selected together;
  /// the places are rows that list their notes (`place(_:)`). One row selected shows it; several leave the shown note.
  private var noteSelection: Binding<Set<URL>> {
    Binding(
      get: {
        if selectedNotes.count > 1 { return selectedNotes }
        guard let selection = navigator.selection, !FolderLibrary.isDirectory(selection) else { return [] }
        return [selection]
      },
      set: { urls in
        guard urls.count == 1, let url = urls.first else {
          if urls.count > 1 { selectedNotes = urls }
          return
        }
        selectedNotes = []
        navigator.selection = url
        compactColumn = .detail
      })
  }

  /// A right click's menu: the note's own, or what acts on all of the notes selected together. Search results rename in
  /// the prompt (their rows don't rename in place).
  @ViewBuilder private func noteMenu(_ urls: Set<URL>) -> some View {
    if urls.count > 1 {
      NotesMenu(urls: urls.sorted { $0.path < $1.path }) { selectedNotes = [] }
    } else if let url = urls.first {
      NoteMenu(url: url, renamesInPlace: window.searchQuery.isEmpty)
    }
  }

  private func deleteSelected(_ urls: [URL]) {
    actions.delete(urls)
    selectedNotes = []
  }
}

/// Loads the chosen place's notes into the list, again after a reload. A modifier of its own, so choosing a place
/// updates only it (and the place rows): read in `SidebarView`'s body, it built every section again.
private struct PlaceNotesLoader: ViewModifier {
  let list: NoteListModel
  let folders: [SidebarFolder]
  @Environment(FolderLibrary.self) private var library
  @Environment(Navigator.self) private var navigator
  @Environment(NotesLocation.self) private var notes
  @Environment(WindowState.self) private var window

  private struct Key: Equatable {
    var item: LibraryItem?
    var generation: Int
    var savedEdits: Int
  }

  func body(content: Content) -> some View {
    content.task(id: Key(item: navigator.item, generation: library.generation, savedEdits: library.savedEdits)) {
      let item = navigator.item
      await list.load(item, library: library, notes: notes, folders: folders)
      if !Task.isCancelled { window.loadedList = .some(item) }
    }
  }
}

/// Searches the notes as the search line changes. A modifier of its own, so a keystroke updates only it and the search
/// results (`NoteSearchSection`), not the whole sidebar.
private struct NoteSearchLoader: ViewModifier {
  let list: NoteListModel
  let folders: [SidebarFolder]
  @Environment(FolderLibrary.self) private var library
  @Environment(NotesLocation.self) private var notes
  @Environment(RepositoryStore.self) private var repositories
  @Environment(WindowState.self) private var window

  func body(content: Content) -> some View {
    content.task(id: window.searchQuery) {
      await list.search(
        window.searchQuery,
        scope: SearchScope(library: library, notes: notes, repositories: repositories, folders: folders))
    }
  }
}

#if os(macOS) || os(Windows)
  /// Runs `follow` with the folder of each place chosen (and the first one). A modifier of its own for the same reason as
  /// `PlaceNotesLoader`.
  private struct PlaceFollower: ViewModifier {
    let follow: (URL) -> Void
    @Environment(Navigator.self) private var navigator

    func body(content: Content) -> some View {
      content.onChange(of: navigator.item, initial: true) { _, item in
        if case .folder(let folder) = item { follow(folder) }
      }
    }
  }
#endif

/// The connected GitHub repositories. A view of its own: their activity (a pull, a push) and counts of local changes
/// (after every save in a repository) update only this section.
private struct GitHubSection: View {
  @Environment(RepositoryStore.self) private var repositories
  @Environment(WindowState.self) private var window
  @Environment(GitHubAuth.self) private var auth
  @Environment(Navigator.self) private var navigator

  var body: some View {
    let changes = repositories.changeCounts.values.reduce(0, +)
    let count = repositories.repositories.count
    KitSection(
      "GitHub",
      meta: [String(localized: "\(count) repositories"), changes == 0 ? "" : String(localized: "\(changes) to push")],
      systemImage: "arrow.triangle.branch", hue: .purple,
      status: repositories.activity.isEmpty ? .idle : .working
    ) {
      ForEach(repositories.repositories, id: \.fullName) { repository in
        RepositoryRow(repository: repository)
      }
    } accessory: {
      HStack(spacing: 2) {
        // The repository's own Pull (its row's menu), in reach without a long press. It contacts GitHub, so only on a tap.
        if let repository = listedRepository {
          Button("Pull \(repository.fullName)", systemImage: "arrow.down") {
            Task { await repositories.pull(repository, client: auth.api) }
          }
          .labelStyle(.iconOnly)
          .disabled(repositories.activity[repository.fullName] != nil)
          .kitHelp("Pull \(repository.fullName)", meta: "Gets GitHub’s latest")
        }
        Button("Connect GitHub Repository…", systemImage: "plus") { window.isConnectingGitHub = true }
          .labelStyle(.iconOnly)
          .kitHelp("Connect GitHub Repository…")
      }
    }
  }

  /// The repository whose notes are listed or shown, or the only one connected.
  private var listedRepository: RepositoryState? {
    if case .folder(let folder) = navigator.item, let repository = repositories.repository(containing: folder) {
      return repository
    }
    if let note = navigator.selection, let repository = repositories.repository(containing: note) { return repository }
    return repositories.repositories.count == 1 ? repositories.repositories.first : nil
  }
}

/// The notes opened last, at the top of the sidebar: the welcome's list (`NotePreferences.recents`, which follows
/// renames and leaves out notes that are gone), so there is one list of them. Hidden while there are none. A view of its
/// own: opening a note updates only it.
private struct RecentNotesSection: View {
  @Environment(NotePreferences.self) private var preferences
  @Environment(Navigator.self) private var navigator
  @Environment(FolderLibrary.self) private var library
  @Environment(WindowState.self) private var window
  @State private var titles: [URL: String] = [:]

  var body: some View {
    // `generation` drops a note deleted or moved away since.
    let _ = library.generation
    let recents = Array(preferences.existingRecents.prefix(5))
    Group {
      if !recents.isEmpty, window.searchQuery.isEmpty {
        section(recents)
      }
    }
    .noteTitles(of: recents, into: $titles)
  }

  private func section(_ recents: [URL]) -> some View {
    KitSection("Recent", systemImage: "clock", hue: .gray) {
      ForEach(recents, id: \.self) { url in
        // A note by the name the place below gives it (its first line), then its folder's.
        SidebarRow(
          titles[url] ?? FileActions.shownName(url), subtitle: url.deletingLastPathComponent().lastPathComponent,
          systemImage: "doc.text"
        )
        .isCurrent(navigator.selection == url)
        .action {
          library.reveal(url, roots: library.builtInRoots)
          navigator.open(url)
        }
      }
    }
  }
}

/// The rename prompt, the delete confirmation and file-operation errors, as the kit's sheets (over the window on the
/// Mac and iPad).
struct FileActionPrompts: ViewModifier {
  @Environment(FileActions.self) private var actions

  func body(content: Content) -> some View {
    @Bindable var actions = actions
    content
      // A rename from the document's menu (or of a new folder); the sidebar rows' own menus rename in the row.
      .kitPrompt(
        "Rename",
        isPresented: Binding(
          get: { actions.renaming != nil && !actions.renamesInPlace }, set: { if !$0 { actions.renaming = nil } }),
        text: $actions.newName, message: actions.renaming.map { "“\(FileActions.shownName($0))”" },
        // A name as typed: no capital forced on its first letter, no corrections (M-005).
        field: KitPromptField("Name", systemImage: "doc.text", content: .verbatim), confirm: "Rename"
      ) { _ in
        actions.commitRename()
      }
      .kitConfirmation(
        "Delete “\(actions.deleting.map(FileActions.shownName) ?? "")”?",
        isPresented: Binding(get: { actions.deleting != nil }, set: { if !$0 { actions.deleting = nil } }),
        message: Self.deleteMessage, systemImage: "trash", confirm: "Delete"
      ) {
        actions.confirmDelete()
      }
      .kitConfirmation(
        "Delete \(actions.deletingSeveral.count) Notes?",
        isPresented: Binding(get: { !actions.deletingSeveral.isEmpty }, set: { if !$0 { actions.deletingSeveral = [] } }),
        message: Self.deleteSeveralMessage, systemImage: "trash", confirm: "Delete"
      ) {
        actions.confirmDeleteSeveral()
      }
      .kitNotice("Couldn’t Complete the Action", message: $actions.error)
  }

  /// What a delete does: on iPhone and iPad a note goes to Files' Recently Deleted (`FileActions.discard`), where it
  /// can be got back, so "can't be undone" wasn't true there.
  #if os(iOS)
    static var deleteMessage: LocalizedStringKey { "It goes to Recently Deleted in the Files app." }
    static var deleteSeveralMessage: LocalizedStringKey { "They go to Recently Deleted in the Files app." }
  #else
    static var deleteMessage: LocalizedStringKey { "This can’t be undone." }
    static var deleteSeveralMessage: LocalizedStringKey { "This can’t be undone." }
  #endif
}

extension View {
  /// Renames `url` in this sidebar row while a rename of it began from the row's menu (`beginRename(_:inPlace:)`).
  func renamesInPlace(_ url: URL, actions: FileActions) -> some View {
    kitRename(
      isRenaming: Binding(
        get: { actions.renamesInPlace && actions.renaming == url },
        set: { if !$0, actions.renaming == url { actions.renaming = nil } }),
      text: Binding(get: { actions.newName }, set: { actions.newName = $0 })
    ) {
      actions.commitRename()
    }
  }
}

/// A shared project the app opened, as the notes section shows the notes folder: its folder (the notes at its top
/// level), then its folders; a placeholder when the folder can no longer be reached.
private struct ProjectFolderRows: View {
  let folder: SidebarFolder
  let close: () -> Void
  @Environment(FolderLibrary.self) private var library

  var body: some View {
    if let url = library.url(for: folder) {
      let _ = library.generation
      Group {
        FileTreeRow(node: FileNode(url: url, isDirectory: true), isRoot: true, showsChildren: false)
        ForEach(library.children(of: url).filter(\.isDirectory)) { child in
          FileTreeRow(node: child)
        }
      }
      // On the folder and the folders inside it, whose own menus win.
      .kitContextMenu { menu(url) }
    } else {
      SidebarRow("\(folder.name)", subtitle: "Can’t be found", systemImage: "exclamationmark.triangle", hue: .yellow)
        .kitHelp(
          "\(folder.name)", meta: "\(folder.path) can’t be found. It may have been moved or deleted.",
          systemImage: "exclamationmark.triangle", hue: .yellow)
        .kitContextMenu { ProjectFolderMenu(folder: folder, close: close) }
    }
  }

  @ViewBuilder private func menu(_ url: URL) -> some View {
    #if os(macOS) || os(Windows)
      let name = url.lastPathComponent
      KitOpenWithRow([
        .app("dev.v57.code", name: "Code", opening: [url], preview: "Opens \(name) in Code."),
        .fileManager(revealing: [url], preview: "Shows the \(name) folder in \(KitDesktop.fileManagerName)."),
      ])
      Divider()
    #endif
    ProjectFolderMenu(folder: folder, close: close)
  }
}

/// What can be done with a shared project the app opened: on its row in the projects list (before VaultUI's Open With row)
/// and on its folder.
private struct ProjectFolderMenu: View {
  let folder: SidebarFolder
  let close: () -> Void
  @Environment(FolderLibrary.self) private var library
  @Environment(FileActions.self) private var actions

  var body: some View {
    if let url = library.url(for: folder) {
      Button("New Note", systemImage: "square.and.pencil") { actions.newNote(in: url) }
      Button("New Folder", systemImage: "folder.badge.plus") { actions.newFolder(in: url) }
      Divider()
      VaultOtherPlacesMenu(root: url)
    }
    Button("Reload", systemImage: "arrow.clockwise") { library.reload() }
      .kitMenuPreview("Reads every folder in the sidebar from disk again.")
    Divider()
    // The project stays listed; opening it again asks for the folder.
    Button("Close Project", systemImage: "xmark.circle") { close() }
      .kitMenuPreview("Closes \(folder.name). Its files stay.")
  }
}

/// A folder in the sidebar: expandable when it has subfolders, with the number of notes
/// in it. Notes dragged onto it move there (files from other apps are copied in).
struct FileTreeRow: View {
  let node: FileNode
  var isRoot = false
  /// Roots only: a count shown beside the name instead of the number of notes (a
  /// repository's local changes), and an operation in progress ("Pulling…").
  var badge: Int?
  var activity: String?
  /// Roots only: shown instead of the folder name ("owner/repository").
  var title: String?
  /// False for the notes folder, whose folders the sidebar lists beside it.
  var showsChildren = true
  var systemImage = "folder"
  /// Roots only: the PNG of the app icon of the vault's project in the folder, shown instead of the folder tile.
  var icon: Data?
  @Environment(FolderLibrary.self) private var library
  @Environment(FileActions.self) private var actions
  @Environment(Navigator.self) private var navigator
  @Environment(\.modelContext) private var context
  @State private var isDropTargeted = false
  /// How deep in the sidebar's tree the folder is (its root is 0): a project group's outline sets it, and each folder
  /// puts its notes and subfolders one level deeper.
  @Environment(\.kitRowIndentLevel) private var depth

  var body: some View {
    // `generation` re-lists after a reload.
    let _ = library.generation
    let children = library.children(of: node.url)
    let subfolders = showsChildren ? children.filter(\.isDirectory) : []
    row(noteCount: children.count - children.filter(\.isDirectory).count, isExpandable: !subfolders.isEmpty)
    PlaceNotes(item: .folder(node.url)).kitRowIndent(depth + 1)
    if isExpanded.wrappedValue {
      ForEach(subfolders) { child in
        FileTreeRow(node: child).kitRowIndent(depth + 1)
      }
    }
  }

  private func row(noteCount: Int, isExpandable: Bool) -> some View {
    label(
      SidebarRow(title ?? node.name, isExpanded: isExpandable ? isExpanded : nil) {
        if let icon {
          Avatar(name: title ?? node.name, imageData: icon, kind: .thing, size: 18)
        } else {
          RowTile(systemImage: systemImage)
        }
      } trailing: {
        if let activity {
          LiveIcon(systemImage: "arrow.down", status: .working, size: 16)
            .kitHelp(activity, systemImage: "arrow.down", status: .working)
        } else {
          Text("\(badge ?? noteCount)")
        }
      }
      .place(.folder(node.url))
      .renamesInPlace(node.url, actions: actions)
    )
    .kitDropTarget(isDropTargeted)
    .dropDestination(for: URL.self) { urls, _ in drop(urls) } isTargeted: { isDropTargeted = $0 }
  }

  /// Notes and folders from the app's own folders move here, files from other apps are
  /// copied in. A shared project's folder from Finder opens in the sidebar instead (its access): the rows cover most
  /// of the sidebar, and dropping such a folder on the sidebar means opening it.
  private func drop(_ urls: [URL]) -> Bool {
    let folders = context.sidebarFolders()
    let roots = library.roots(folders)
    let urls = urls.filter(\.isFileURL)
    let newFolders = urls.filter {
      ($0.hasDirectoryPath || FolderLibrary.isDirectory($0)) && library.root(of: $0, roots: roots) == nil
    }
    let rest = urls.filter { !newFolders.contains($0) }
    var dropped = false
    if !newFolders.isEmpty {
      let added = library.add(newFolders, existing: folders, context: context)
      if let first = added.first { navigator.open(first) }
      dropped = !added.isEmpty
    }
    if !rest.isEmpty, actions.drop(rest, into: node.url, roots: roots) { dropped = true }
    return dropped
  }

  /// Roots keep their own menu (ProjectFolderRows, RepositoryRow); everything inside gets the folder one.
  @ViewBuilder private func label(_ label: some View) -> some View {
    if isRoot {
      label
    } else {
      label
        .draggable(node.url)
        .kitContextMenu { menu }
    }
  }

  @ViewBuilder private var menu: some View {
    Button("New Note", systemImage: "square.and.pencil") { actions.newNote(in: node.url) }
    Button("New Folder", systemImage: "folder.badge.plus") { actions.newFolder(in: node.url) }
    Divider()
    Button("Rename…", systemImage: "pencil") { actions.beginRename(node.url, inPlace: true) }
    #if os(macOS) || os(Windows)
      Button("Show in \(KitDesktop.fileManagerName)", systemImage: "folder") { KitDesktop.reveal([node.url]) }
    #endif
    Divider()
    #if os(macOS)
      Button("Move to Trash", systemImage: "trash", role: .destructive) { actions.delete(node.url) }
    #else
      Button("Delete…", systemImage: "trash", role: .destructive) { actions.delete(node.url) }
    #endif
  }

  /// Opens and closes the folder's subfolders (the row's disclosure chevron, ← →).
  private var isExpanded: Binding<Bool> {
    Binding(
      get: { library.expanded.contains(node.url) },
      set: { open in
        if open { library.expanded.insert(node.url) } else { library.expanded.remove(node.url) }
      })
  }
}

extension SidebarRow {
  /// A place: the current row while its notes are listed below it, and a click (a tap) lists them.
  func place(_ item: LibraryItem) -> some View { PlaceRow(row: self, item: item) }
}

private struct PlaceRow<Icon: View, Trailing: View>: View {
  let row: SidebarRow<Icon, Trailing>
  let item: LibraryItem
  @Environment(Navigator.self) private var navigator
  @Environment(NotesLocation.self) private var notes
  @Environment(\.modelContext) private var context

  var body: some View {
    row
      .isCurrent(navigator.item == item)
      .action {
        let openedFiles = context.sidebarFolders().filter(\.isFile).map(\.path)
        navigator.choose(item, notesFolder: notes.url, openedFiles: Set(openedFiles))
      }
  }
}

extension ModelContext {
  /// The sidebar's folders, oldest first, for a row's action: an `@Query` in every folder and place row fetched them
  /// for each row built, and built every row again whenever one of them changed.
  func sidebarFolders() -> [SidebarFolder] {
    (try? fetch(FetchDescriptor<SidebarFolder>(sortBy: [SortDescriptor(\.addedAt)]))) ?? []
  }
}

/// Removes a folder or an opened file from the sidebar (never from disk) and forgets what was shown from it.
@MainActor func remove(
  _ folder: SidebarFolder, library: FolderLibrary, navigator: Navigator, context: ModelContext
) {
  if let url = library.url(for: folder) { navigator.forget(under: url) }
  library.remove(folder, context: context)
}
