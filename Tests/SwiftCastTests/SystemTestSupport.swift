import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

// Fakes for the system tests: every system dependency (screens, input sources, hotkeys,
// pasteboard, workspace, Accessibility, the menu bar) is replaced, and no window goes on screen.

// MARK: - Plugins and the model

/// A plugin whose rows, view and needs are set by the test.
@MainActor
final class SystemFakePlugin: LauncherPlugin {
    let id: String
    let name: String
    let summary = ""
    let icon = ResultIcon.symbol("star")
    let sectionTitle: String
    let resultLimit = 5
    var viewTitle: String?
    var defaultViewShortcut: Shortcut?
    var permissions: [PermissionNeed] = []
    /// Rows for any non-empty query.
    var rows: [ResultItem] = []
    private(set) var panelShows = 0

    init(id: String, viewTitle: String? = nil, defaultViewShortcut: Shortcut? = nil) {
        self.id = id
        name = id
        sectionTitle = id
        self.viewTitle = viewTitle
        self.defaultViewShortcut = defaultViewShortcut
    }

    func results(for query: String) -> [ResultItem] { query.isEmpty ? [] : rows }
    func panelDidShow() { panelShows += 1 }
}

/// A `UserDefaults` suite of its own, removed when released.
final class SystemTestDefaults {
    let suiteName = "SwiftCastSystemTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

/// Everything the launcher is built from, on an in-memory database and a throwaway defaults suite.
@MainActor
struct SystemWorld {
    let suite = SystemTestDefaults()
    let settings: AppSettings
    let state: LocalState
    let host: PluginHost
    let model: LauncherViewModel

    init(plugins: [any LauncherPlugin], disabled: Set<String> = [], effects: any EffectPerforming = SystemNoEffects()) {
        let database = SwiftCastPluginKit.Database.inMemory(schema: AppDatabase.schema)
        settings = AppSettings(defaults: suite.defaults)
        settings.disabledPlugins = disabled
        state = LocalState(database: database)
        let usage = UsageStore(database: database)
        host = PluginHost(plugins: plugins, disabledIDs: disabled, usage: usage)
        model = LauncherViewModel(host: host, history: QueryHistory(database: database), usage: usage,
                                  stats: UsageStats(database: database), effects: effects)
    }
}

@MainActor
struct SystemNoEffects: EffectPerforming {
    func perform(_ effect: Effect) {}
}

/// What fakes did, in order, across fakes.
@MainActor
final class SystemEventLog {
    private(set) var events: [String] = []
    func append(_ event: String) { events.append(event) }
    func clear() { events = [] }
}

// MARK: - Panel

/// A launcher panel that never goes on screen: ordering it in or making it key only flips
/// simulated flags, which `isVisible` and `isKeyWindow` report.
final class SystemOffscreenPanel: LauncherPanel {
    private(set) var simulatedShows = 0
    private(set) var orderOuts = 0
    var simulatedVisible = false
    /// Whether the panel reports itself key, for focus routing. It never really is.
    var simulatedKey = false
    /// While the first responder changes the panel reports itself not key, so text views
    /// taking focus don't activate their input context with the system.
    private var changingResponder = false

    override var isVisible: Bool { simulatedVisible }
    override var isKeyWindow: Bool { simulatedKey && !changingResponder }
    /// No real screen, so placement only ever measures against the fake displays.
    override var screen: NSScreen? { nil }
    var isReallyVisible: Bool { super.isVisible }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        changingResponder = true
        defer { changingResponder = false }
        return super.makeFirstResponder(responder)
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { orderOut(nil) } else { simulateShow() }
    }

    override func orderFront(_ sender: Any?) { simulateShow() }
    override func orderFrontRegardless() { simulateShow() }
    override func makeKeyAndOrderFront(_ sender: Any?) { simulateShow() }
    override func makeKey() {}
    override func makeMain() {}

    override func orderOut(_ sender: Any?) {
        orderOuts += 1
        simulatedVisible = false
        simulatedKey = false
    }

    private func simulateShow() {
        simulatedShows += 1
        simulatedVisible = true
    }

    func expectNeverReallyShown(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!isReallyVisible, "the panel went on screen", sourceLocation: sourceLocation)
        #expect(!NSApp.isActive, "the test activated the app", sourceLocation: sourceLocation)
    }
}

/// Screens for placement: a 1440×900 one with a 25pt menu bar, and optionally a larger one
/// to its right.
@MainActor
final class SystemFakeDisplays {
    static let primary = LauncherPanel.Display(
        frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
        visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
    static let secondary = LauncherPanel.Display(
        frame: NSRect(x: 1440, y: 0, width: 2560, height: 1440),
        visibleFrame: NSRect(x: 1440, y: 0, width: 2560, height: 1415))

    var all: [LauncherPanel.Display] = [primary]
    var mouse = NSPoint(x: 700, y: 400)

    var displays: LauncherPanel.Displays {
        LauncherPanel.Displays(
            all: { [weak self] in self?.all ?? [] },
            main: { Self.primary },
            mouseLocation: { [weak self] in self?.mouse ?? .zero })
    }
}

/// An offscreen panel on `displays`, with an empty content view unless given one.
@MainActor
func makeOffscreenPanel(hosting content: NSView? = nil, displays: SystemFakeDisplays) -> SystemOffscreenPanel {
    _ = NSApplication.shared
    let content = content ?? NSView(frame: NSRect(origin: .zero, size: LauncherViewController.windowSize))
    let panel = SystemOffscreenPanel(content: content)
    panel.displays = displays.displays
    panel.snapFeedback = {}
    return panel
}

/// Where the search capsule is with the panel where it is.
@MainActor
struct CapsuleGeometry {
    let panel: LauncherPanel
    var midX: CGFloat { panel.frame.midX }
    var top: CGFloat { panel.frame.maxY - LauncherViewController.margin }
    var bottom: CGFloat { top - LauncherViewController.capsuleHeight }
    var left: CGFloat { panel.frame.minX + LauncherViewController.margin }
    var right: CGFloat { panel.frame.maxX - LauncherViewController.margin }
}

func isClose(_ a: Double, _ b: Double, tolerance: Double = 1e-9) -> Bool {
    abs(a - b) <= tolerance
}

// MARK: - Input sources

/// Keyboard input sources: which is current, and what was switched to and back.
@MainActor
final class SystemFakeInputSources {
    var currentID: String? = "com.apple.keylayout.ABC"
    private(set) var selectedThroughContext: [String] = []
    private(set) var reselected: [String] = []

    var system: InputSourceSwitcher.System {
        InputSourceSwitcher.System(
            current: { [weak self] in
                guard let self, let id = currentID else { return nil }
                return (id, { [weak self] in
                    self?.reselected.append(id)
                    self?.currentID = id
                })
            },
            select: { [weak self] id, _ in
                self?.selectedThroughContext.append(id)
                self?.currentID = id
            })
    }
}

// MARK: - Panel controller

/// A `PanelController` on an offscreen panel, with a clock, fades and deferred work the test
/// drives by hand.
@MainActor
final class SystemPanelRig {
    let world: SystemWorld
    let displays = SystemFakeDisplays()
    let inputSources = SystemFakeInputSources()
    let log: SystemEventLog
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private(set) var pendingFades: [() -> Void] = []
    private var laterWork: [@MainActor @Sendable () -> Void] = []
    private(set) var controller: PanelController!

    var panel: SystemOffscreenPanel { controller.panel as! SystemOffscreenPanel }
    var model: LauncherViewModel { world.model }
    var settings: AppSettings { world.settings }

    init(world: SystemWorld, log: SystemEventLog = SystemEventLog()) {
        self.world = world
        self.log = log
        controller = makeController()
    }

    /// Another controller on the same settings, state and model, as after a relaunch.
    func makeController() -> PanelController {
        var environment = PanelController.Environment()
        environment.makePanel = { [displays] content in makeOffscreenPanel(hosting: content, displays: displays) }
        environment.inputSource = inputSources.system
        environment.now = { [weak self] in self?.now ?? .distantPast }
        environment.fadeOut = { [weak self] _, completion in
            self?.log.append("fade out")
            self?.pendingFades.append(completion)
        }
        environment.later = { [weak self] work in self?.laterWork.append(work) }
        return PanelController(settings: world.settings, state: world.state, host: world.host,
                               model: world.model, environment: environment)
    }

    /// Finishes the fade-outs started so far.
    func finishFades() {
        let fades = pendingFades
        pendingFades = []
        for fade in fades { fade() }
    }

    /// Runs the work deferred to a later run-loop pass.
    func runLater() {
        let work = laterWork
        laterWork = []
        for item in work { item() }
    }

    func advance(by seconds: TimeInterval) {
        now += seconds
    }
}

// MARK: - Hotkeys

/// Global hotkeys: which combinations are registered, which other apps hold, and pressing them.
@MainActor
final class SystemFakeHotKeys {
    final class Registration {
        let shortcut: Shortcut
        let action: () -> Void

        init(shortcut: Shortcut, action: @escaping () -> Void) {
            self.shortcut = shortcut
            self.action = action
        }
    }

    private struct Weak {
        weak var registration: Registration?
    }

    /// Combinations another app holds; registering them fails.
    var taken: [Shortcut] = []
    private var registrations: [Weak] = []
    private(set) var attempts: [Shortcut] = []

    /// The combinations registered now, oldest first.
    var active: [Shortcut] {
        registrations.compactMap { $0.registration?.shortcut }
    }

    var register: HotKeyController.Register {
        { [weak self] shortcut, action in
            guard let self else { return nil }
            attempts.append(shortcut)
            guard !taken.contains(shortcut), !active.contains(shortcut) else { return nil }
            let registration = Registration(shortcut: shortcut, action: action)
            registrations.removeAll { $0.registration == nil }
            registrations.append(Weak(registration: registration))
            return registration
        }
    }

    /// Presses `shortcut`, returning whether a registered hotkey took it.
    @discardableResult
    func press(_ shortcut: Shortcut) -> Bool {
        guard let registration = registrations.lazy.compactMap(\.registration).first(where: { $0.shortcut == shortcut })
        else { return false }
        registration.action()
        return true
    }
}

// MARK: - Effects

/// The system as `EffectRunner` sees it, logging what it's asked to do.
@MainActor
final class SystemFakeEffectSystem {
    let log: SystemEventLog
    var isTrusted = true
    var openSucceeds = true
    var files: [URL: Data] = [:]
    private(set) var scheduled: [(delay: TimeInterval, work: @MainActor @Sendable () -> Void)] = []

    init(log: SystemEventLog = SystemEventLog()) {
        self.log = log
    }

    struct MissingFile: Error {}

    var system: EffectRunner.System {
        let log = log
        return EffectRunner.System(
            openApplication: { log.append("open app \($0.lastPathComponent)") },
            open: { [weak self] url in
                log.append("open \(url.absoluteString)")
                return self?.openSucceeds ?? false
            },
            revealInFinder: { log.append("reveal \($0.lastPathComponent)") },
            writeString: { log.append("pasteboard string \($0)") },
            writePNG: { log.append("pasteboard png \($0.count) bytes") },
            readFile: { [weak self] url in
                guard let data = self?.files[url] else { throw MissingFile() }
                return data
            },
            requestAccessibility: { [weak self] in
                log.append("accessibility check")
                return self?.isTrusted ?? false
            },
            after: { [weak self] delay, work in
                log.append("schedule \(delay)")
                self?.scheduled.append((delay, work))
            },
            postPaste: { log.append("post ⌘V") })
    }

    /// Runs what was scheduled so far.
    func runScheduled() {
        let work = scheduled
        scheduled = []
        for item in work { item.work() }
    }
}

// MARK: - Events

@MainActor
func keyDownEvent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                  window: NSWindow) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
}
