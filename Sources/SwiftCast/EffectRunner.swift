import AppKit
import ApplicationServices
import SwiftCastCore
import SwiftCastPluginKit

/// Carries out the effects plugins ask for.
@MainActor
struct EffectRunner: EffectPerforming {
    /// How long to wait before sending ⌘V, so the panel has faded out (0.1 s) and ordered out
    /// and the keystroke reaches the user's app instead.
    static let pasteDelay: TimeInterval = 0.15

    /// What effects do to the system; tests substitute their own.
    @MainActor
    struct System {
        var openApplication: (URL) -> Void
        /// Opens a file or URL in its default app; false when it couldn't.
        var open: (URL) -> Bool
        var revealInFinder: (URL) -> Void
        /// Replaces the general pasteboard's contents with text.
        var writeString: (String) -> Void
        /// Replaces the general pasteboard's contents with PNG data.
        var writePNG: (Data) -> Void
        var readFile: (URL) throws -> Data
        /// Whether SwiftCast may post keystrokes, asking the user for access when it may not.
        var requestAccessibility: () -> Bool
        /// Runs work after a delay, on the main actor.
        var after: (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> Void
        /// Posts ⌘V to the app in front.
        var postPaste: @MainActor @Sendable () -> Void

        static var live: System {
            System(
                openApplication: { url in
                    NSWorkspace.shared.openApplication(
                        at: url,
                        configuration: NSWorkspace.OpenConfiguration()
                    ) { _, error in
                        if let error { Log.error("can't open \(url.path) (\(error))", category: "effects") }
                    }
                },
                open: { NSWorkspace.shared.open($0) },
                revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                writeString: { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                },
                writePNG: { data in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setData(data, forType: .png)
                },
                readFile: { try Data(contentsOf: $0) },
                requestAccessibility: {
                    // The value of `kAXTrustedCheckOptionPrompt`, a global var Swift 6 won't read.
                    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                    return AXIsProcessTrustedWithOptions(options)
                },
                after: { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
                },
                postPaste: {
                    let source = CGEventSource(stateID: .combinedSessionState)
                    let vKey: CGKeyCode = 9  // kVK_ANSI_V
                    for keyDown in [true, false] {
                        let event = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: keyDown)
                        event?.flags = .maskCommand
                        event?.post(tap: .cghidEventTap)
                    }
                }
            )
        }
    }

    private let system: System

    init(system: System = .live) {
        self.system = system
    }

    func perform(_ effect: Effect) {
        switch effect {
        case .openApplication(let url):
            let name = url.deletingPathExtension().lastPathComponent
            Log.info("opening \(name)", category: "effects")
            system.openApplication(url)
        case .open(let url):
            if !system.open(url) {
                // Only the scheme or the path: a web URL can carry what the user typed.
                Log.error("can't open \(url.isFileURL ? url.path : "a \(url.scheme ?? "") URL")", category: "effects")
            }
        case .revealInFinder(let url):
            system.revealInFinder(url)
        case .copy(let text):
            system.writeString(text)
        case .copyImage(let url):
            copyImage(url)
        case .paste(let text):
            system.writeString(text)
            pasteIntoFrontApp()
        case .pasteImage(let url):
            if copyImage(url) { pasteIntoFrontApp() }
        case .openView, .openSubview:
            break  // handled by `LauncherViewModel`
        case .custom:
            break  // handled by the plugin, in `didPerform`
        }
    }

    @discardableResult
    private func copyImage(_ url: URL) -> Bool {
        let data: Data
        do {
            data = try system.readFile(url)
        } catch {
            Log.error("can't read image \(url.lastPathComponent) to copy (\(error))", category: "effects")
            return false
        }
        system.writePNG(data)
        return true
    }

    /// Sends ⌘V to the app in front once the panel is gone. The panel never activates
    /// SwiftCast, so that's the app the user was in. Posting keystrokes needs Accessibility
    /// access; without it this asks for it, and what was copied stays on the pasteboard.
    private func pasteIntoFrontApp() {
        guard system.requestAccessibility() else {
            Log.info("no Accessibility access; copied without pasting", category: "effects")
            return
        }
        system.after(Self.pasteDelay, system.postPaste)
    }
}
