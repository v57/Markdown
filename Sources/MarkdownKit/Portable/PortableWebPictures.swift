// The web pictures of a document that is being edited (Android's live preview): the text editor draws pictures from
// files, so the ones the reader let load are kept as files for as long as the app runs.
#if os(Android)
  import Foundation
  import SwiftUI
  #if canImport(FoundationNetworking)
    import FoundationNetworking
  #endif

  @MainActor @Observable final class PortableWebPictures {
    /// Goes up as a picture arrives, for the text to be styled again.
    private(set) var version = 0
    /// The document's text: a picture loads once its address stays in it for a moment, not for each letter typed.
    @ObservationIgnored var text = ""

    @ObservationIgnored private static var files: [URL: URL] = [:]
    @ObservationIgnored private static var tried: Set<URL> = []
    private static let limit = 20 << 20

    /// No cookies, nothing kept on disk but the picture.
    private static let session: URLSession = {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.httpShouldSetCookies = false
      configuration.timeoutIntervalForRequest = 30
      return URLSession(configuration: configuration)
    }()

    /// Left from earlier runs.
    private static let folder: URL = {
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("web-pictures", isDirectory: true)
      try? FileManager.default.removeItem(at: folder)
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }()

    /// The file a web picture is in, or nil while it loads.
    func file(for url: URL, written source: String) -> URL? {
      if let file = Self.files[url] { return file }
      if Self.tried.insert(url).inserted { load(url, written: source) }
      return nil
    }

    private func load(_ url: URL, written source: String) {
      Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(700))
        guard let self, text.contains(source) || text.contains(source.replacingOccurrences(of: "&", with: "&amp;")) else {
          Self.tried.remove(url)
          return
        }
        guard let (data, response) = try? await Self.session.data(from: url), data.count <= Self.limit,
          (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true
        else { return }
        // An address says nothing about the picture's kind; the editor tells drawings by the file's name.
        let isDrawing = data.prefix(1024).range(of: Data("<svg".utf8)) != nil
        let file = Self.folder.appendingPathComponent(UUID().uuidString + (isDrawing ? ".svg" : ""))
        guard (try? data.write(to: file)) != nil else { return }
        Self.files[url] = file
        version += 1
      }
    }
  }
#endif
