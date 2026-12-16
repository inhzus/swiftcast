import AppKit
import SwiftCastPluginKit
import SwiftUI

/// A button that shows a shortcut and, once clicked, records the next key combination.
struct ShortcutRecorder: NSViewRepresentable {
    /// `nil` shows a prompt to record one.
    var shortcut: Shortcut?
    /// Called with a valid recorded shortcut.
    var onRecord: (Shortcut) -> Void
    /// Called when recording starts and stops, so the global hotkey can step aside meanwhile.
    var onRecordingChange: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onRecord = onRecord
        button.onRecordingChange = onRecordingChange
        button.shortcut = shortcut
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onRecord = onRecord
        button.onRecordingChange = onRecordingChange
        button.shortcut = shortcut
    }
}

final class RecorderButton: NSButton {
    var onRecord: (Shortcut) -> Void = { _ in }
    var onRecordingChange: (Bool) -> Void = { _ in }
    var shortcut: Shortcut? = .default {
        didSet { if shortcut != oldValue { updateTitle() } }
    }

    private(set) var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            hint = nil
            updateTitle()
            onRecordingChange(isRecording)
        }
    }
    /// Shown in place of the prompt after an unusable combination.
    private(set) var hint: String?
    /// Observers that stop recording when the window loses key status or closes, which
    /// doesn't always take first responder status away from the button. Removed when the
    /// button leaves its window; SwiftUI takes it out of the window before freeing it, and
    /// should one outlive it anyway, it only holds the button weakly, so it does nothing.
    private var windowObservers: [NSObjectProtocol] = []

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        setContentHuggingPriority(.required, for: .horizontal)
        updateTitle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var acceptsFirstResponder: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: max(super.intrinsicContentSize.width, 140), height: super.intrinsicContentSize.height)
    }

    @objc private func toggleRecording() {
        if isRecording {
            isRecording = false
        } else {
            window?.makeFirstResponder(self)
            isRecording = true
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { isRecording = false }
        removeWindowObservers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        guard let window else { return }
        // Clicking another app or closing Settings leaves the button first responder, so
        // without this the hotkeys would stay released until it's clicked again.
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopRecording() }
            })
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    private func removeWindowObservers() {
        for observer in windowObservers { NotificationCenter.default.removeObserver(observer) }
        windowObservers = []
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return super.keyDown(with: event) }
        record(event)
    }

    // ⌘ combinations arrive here rather than in `keyDown`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        record(event)
        return true
    }

    private func record(_ event: NSEvent) {
        let candidate = Shortcut(event: event)
        if candidate.keyCode == Self.escapeKeyCode, candidate.modifiers == 0 {  // Esc cancels
            isRecording = false
        } else if candidate.isValid {
            isRecording = false
            onRecord(candidate)
        } else {
            hint = Self.modifierHint
            updateTitle()
        }
    }

    static let escapeKeyCode = 53
    static let modifierHint = "Add ⌘, ⌥ or ⌃"
    static let recordingPrompt = "Type shortcut…"
    static let emptyTitle = "Record Shortcut"

    private func updateTitle() {
        title = isRecording ? (hint ?? Self.recordingPrompt) : shortcut?.displayString ?? Self.emptyTitle
        invalidateIntrinsicContentSize()
    }
}
