import ComponentKit
import MarkdownKit
import SwiftUI
import VaultKit
import VaultUI

#if (os(macOS) && DIRECT_DISTRIBUTION) || os(Windows)
  import UpdateKit
#endif

/// The app, all of it but its entry point (App/Sources/MarkdownEditor/MarkdownMain.swift).
public struct MarkdownApp: App {
  #if (os(macOS) && DIRECT_DISTRIBUTION) || os(Windows)
    /// Updates for the direct download from GitHub Releases (Markdown.dmg, built by
    /// Scripts/release.sh; App Store builds leave this out): checked daily once the user
    /// turns on automatic checks (never before). The sandbox keeps the app from replacing
    /// itself, so the update window hands the download to the browser.
    private let updater = AppUpdater(github: "v57/Markdown", assetName: "Markdown.dmg", accent: .blue)
  #endif

  // macOS CLI harness: run headless probes before the UI launches. The app
  // target defaults to MainActor isolation, so the @MainActor SelfTest/
  // SmokeTest calls are direct. --selftest/--smoke exit before any window.
  // On iOS there is no CLI (the harness lives in the AppKit-only MarkdownKit stack),
  // so the init body compiles to nothing there.
  public init() {
    // The downloaded translation of the app's language (Settings ▸ Languages), before any text shows.
    KitLanguages.start(sources: ["Markdown", "MarkdownKit", "ComponentKit", "VaultUI", "GitHubUI"])
    #if os(macOS)
      // A build without the sandbox takes over what a sandboxed one kept in its container (settings, the sidebar
      // store, the notes folder), once, before anything reads them.
      if !ScreenshotDemo.isOn { AppSandbox.carryOverContainer() }
      if CommandLine.arguments.contains("--selftest") {
        SelfTest.runAndExit()  // Never
      }
      if CommandLine.arguments.contains("--smoke") {
        SmokeTest.schedule()  // quits after 3 s, prints SMOKE OK
      }
      if CommandLine.arguments.contains("--typingprobe") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { SelfTest.typingProbe() }
      }
    #endif
    #if (os(macOS) && DIRECT_DISTRIBUTION) || os(Windows)
      updater.start()
    #endif
    // Notes sync through the vault (iCloud, encrypted, shared with Shell); never the screenshot demo's.
    if ScreenshotDemo.isOn {
      ScreenshotDemo.prepareVault()
      ScreenshotDemo.write()
    } else {
      Vault.shared.startSync()
      VaultInterface.follow()
    }
    ScreenshotDemo.prepareCapture()
  }

  /// The probes drive the live sample editor, so they get it instead of the library UI.
  private static var runsProbes: Bool {
    #if os(macOS)
      ["--smoke", "--typingprobe"].contains { CommandLine.arguments.contains($0) }
    #else
      false
    #endif
  }

  public var body: some Scene {
    WindowGroup("Markdown", id: MarkdownCommands.mainWindow) {
      Group {
        if Self.runsProbes {
          MarkdownEditorView()
        } else {
          // Each window shows one vault account, with its own sidebar store (AccountStorage).
          MarkdownWindow()
        }
      }
      // A minimum window size only makes sense where windows are freely resizable.
      // On iOS the scene is the screen (or a Split View/Slide Over column), and a
      // 480 pt minimum on a narrower iPhone centers the oversized content, shifting
      // it left by half the overflow and pushing toolbars past the right edge.
      #if os(macOS) || os(visionOS) || os(Windows)
        .kitWindowMinimum(width: 640, height: 400)
      #endif
      .kitLanguages()
      .componentKit(accent: .blue)
    }
    .defaultSize(width: 1280, height: 800)
    .commands { MarkdownCommands() }
    #if os(macOS) || os(Windows)
      .commands {
        TextEditingCommands()  // standard Edit menu so ⌘C/V/X/Z work
        #if DIRECT_DISTRIBUTION || os(Windows)
          UpdaterCommands(updater: updater)
        #endif
      }
    #endif
    #if os(macOS)
      Settings {
        MarkdownSettings()
          .kitLanguages()
          .componentKit(accent: .blue)
      }
      .windowStyle(.hiddenTitleBar)
    #endif
  }
}
