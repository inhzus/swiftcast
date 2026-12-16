import AppKit
import SwiftCastCore
import SwiftCastPluginKit

/// Shows and hides the launcher panel: bringing back the last search on a quick reopen,
/// opening it on a plugin's view, fading it out, and prewarming it at launch.
@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    /// The user asked for Settings from the panel (⌘,).
    var onSettings: () -> Void = {}

    /// What the controller needs from the system; tests substitute their own.
    @MainActor
    struct Environment {
        var makePanel: (NSView) -> LauncherPanel = { LauncherPanel(content: $0) }
        var inputSource: InputSourceSwitcher.System = .live
        var now: () -> Date = { Date() }
        /// Fades the launcher out and then calls the completion, unless it was shown again.
        var fadeOut: (LauncherViewController, @escaping () -> Void) -> Void = { $0.animateOut(completion: $1) }
        /// Runs work on a later pass of the main run loop.
        var later: (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
            DispatchQueue.main.async { work() }
        }
    }

    private let settings: AppSettings
    private let state: LocalState
    private let host: PluginHost
    private let model: LauncherViewModel
    let launcher: LauncherViewController
    let panel: LauncherPanel
    private let inputSource: InputSourceSwitcher
    private let environment: Environment
    /// When the panel was last hidden; a reopen soon after brings back the last search.
    private var lastHidden: Date?
    /// The panel is fading out; it's still visible until that finishes.
    private(set) var isHiding = false

    init(settings: AppSettings, state: LocalState, host: PluginHost, model: LauncherViewModel,
         environment: Environment = Environment()) {
        self.settings = settings
        self.state = state
        self.host = host
        self.model = model
        self.environment = environment
        inputSource = InputSourceSwitcher(system: environment.inputSource)
        launcher = LauncherViewController(model: model)
        panel = environment.makePanel(launcher.view)
        panel.searchField = launcher.searchField
        panel.previewTextView = launcher.previewTextView
        super.init()
        model.onDismiss = { [weak self] in self?.hide() }
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }
        panel.onSettings = { [weak self] in
            self?.hide()
            self?.onSettings()
        }
        panel.placement = state.value(LauncherPlacement.self, forKey: StateKey.launcherPlacement) ?? .default
        panel.onPlacementChange = { [weak self] in self?.state.setValue($0, forKey: StateKey.launcherPlacement) }
    }

    private enum StateKey {
        /// Where the launcher opens, as moved by dragging its search capsule.
        static let launcherPlacement = "launcherPlacement"
        /// The input source (its TIS ID) the launcher was last closed with, for `.lastUsed`.
        static let lastLauncherInputSource = "lastLauncherInputSource"
    }

    private var isShowing: Bool { panel.isVisible && !isHiding }

    func toggle() {
        if isShowing { hide() } else { show() }
    }

    /// A plugin view's hotkey: opens the panel on that view, or closes the panel when it's
    /// already showing it.
    func toggleView(_ plugin: any LauncherPlugin) {
        if isShowing {
            if model.openView?.id == plugin.id && model.openViewID == nil { hide() } else { model.open(plugin) }
        } else {
            show(view: plugin)
        }
    }

    /// Shows the panel: with `view`, that plugin's view; otherwise the search, brought back
    /// from last time when the panel closed recently.
    func show(view: (any LauncherPlugin)? = nil) {
        // Reset and lay out before ordering front, so the first frame shown is already correct.
        let interval = settings.restoreInterval
        let now = environment.now()
        let restoring = view == nil && interval > 0
            && lastHidden.map { now.timeIntervalSince($0) < interval } == true
        launcher.prepareForShow(restoring: restoring)
        if let view { model.open(view) }
        PerfLog.measure("layout") { panel.contentView?.layoutSubtreeIfNeeded() }
        panel.positionOnActiveScreen()
        // A non-activating panel can become key without activating the app, which skips an
        // activation round trip through the window server.
        isHiding = false
        PerfLog.measure("orderFront") { panel.makeKeyAndOrderFront(nil) }
        let preferredSource: String?? = switch settings.launcherInputSource {
        case .unchanged: nil
        case .lastUsed: .some(state.string(StateKey.lastLauncherInputSource))
        case .fixed(let id): .some(id)
        }
        if let preferredSource {
            inputSource.begin(preferredID: preferredSource, in: launcher.searchField.currentEditor()?.inputContext)
        }
        launcher.animateIn()
        environment.later { [weak self] in
            for plugin in self?.host.enabledPlugins ?? [] { plugin.panelDidShow() }
        }
    }

    /// Fades the panel out, then orders it out. `lastHidden` is taken now, so the restore
    /// window starts when the user dismissed the panel.
    func hide() {
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        lastHidden = environment.now()
        // Now rather than after the fade, so the user's app gets its source back at once.
        if settings.launcherInputSource == .lastUsed {
            if let used = inputSource.end(restoringUnlessChanged: false) {
                state.set(used, forKey: StateKey.lastLauncherInputSource)
            }
        } else {
            inputSource.end(restoringUnlessChanged: true)
        }
        environment.fadeOut(launcher) { [weak self] in
            self?.panel.orderOut(nil)
            self?.isHiding = false
            self?.launcher.panelDidHide()
        }
    }

    /// Runs the panel through one invisible show/type/draw cycle, so the first real open
    /// doesn't pay for one-time setup (window and layers, field editor and text input,
    /// text layout, row contents): about 55–75 ms to open and 15–30 ms for the first key.
    func prewarm() {
        guard !panel.isVisible else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()  // not key: doesn't take focus from the user's app
        launcher.prewarm()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.display()
        CATransaction.flush()
        environment.later { [weak self] in
            guard let self, !panel.isKeyWindow else { return }
            panel.orderOut(nil)
            panel.alphaValue = 1
            launcher.prepareForShow(restoring: false)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}
