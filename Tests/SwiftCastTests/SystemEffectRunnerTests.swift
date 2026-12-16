import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("System: effects and paste routing", .serialized)
struct SystemEffectRunnerTests {
    @Test("Copy text and image write to the pasteboard without checking Accessibility or pasting")
    func copyTextAndImage() {
        let fake = SystemFakeEffectSystem()
        let runner = EffectRunner(system: fake.system)
        let imageURL = URL(fileURLWithPath: "/tmp/clip.png")
        let missingURL = URL(fileURLWithPath: "/tmp/missing.png")
        fake.files[imageURL] = Data([1, 2, 3, 4])

        runner.perform(.copy("hello"))
        runner.perform(.copyImage(imageURL))
        runner.perform(.copyImage(missingURL))

        #expect(fake.log.events == [
            "pasteboard string hello",
            "pasteboard png 4 bytes",
        ])
        #expect(fake.scheduled.isEmpty)
    }

    @Test("Paste text writes to the pasteboard, checks Accessibility, schedules delay, then posts ⌘V")
    func pasteTextTrusted() {
        let fake = SystemFakeEffectSystem()
        fake.isTrusted = true
        let runner = EffectRunner(system: fake.system)

        runner.perform(.paste("hello"))
        #expect(fake.log.events == [
            "pasteboard string hello",
            "accessibility check",
            "schedule \(EffectRunner.pasteDelay)",
        ])
        #expect(fake.scheduled.count == 1)
        #expect(fake.scheduled[0].delay == EffectRunner.pasteDelay)

        fake.runScheduled()
        #expect(fake.log.events == [
            "pasteboard string hello",
            "accessibility check",
            "schedule \(EffectRunner.pasteDelay)",
            "post ⌘V",
        ])
    }

    @Test("Paste text without Accessibility still copies to the pasteboard without posting ⌘V")
    func pasteTextUntrusted() {
        let fake = SystemFakeEffectSystem()
        fake.isTrusted = false
        let runner = EffectRunner(system: fake.system)

        runner.perform(.paste("secret"))
        #expect(fake.log.events == [
            "pasteboard string secret",
            "accessibility check",
        ])
        #expect(fake.scheduled.isEmpty)
    }

    @Test("Paste image routes trusted, untrusted and missing-file cases")
    func pasteImageCases() {
        let fake = SystemFakeEffectSystem()
        let runner = EffectRunner(system: fake.system)
        let imageURL = URL(fileURLWithPath: "/tmp/shot.png")
        let missingURL = URL(fileURLWithPath: "/tmp/gone.png")
        fake.files[imageURL] = Data([9, 8, 7])

        // Trusted with an existing file copies PNG and schedules ⌘V.
        fake.isTrusted = true
        runner.perform(.pasteImage(imageURL))
        fake.runScheduled()
        #expect(fake.log.events == [
            "pasteboard png 3 bytes",
            "accessibility check",
            "schedule \(EffectRunner.pasteDelay)",
            "post ⌘V",
        ])

        // Untrusted still puts the PNG on the pasteboard without scheduling ⌘V.
        fake.log.clear()
        fake.isTrusted = false
        runner.perform(.pasteImage(imageURL))
        #expect(fake.log.events == [
            "pasteboard png 3 bytes",
            "accessibility check",
        ])
        #expect(fake.scheduled.isEmpty)

        // A missing image fails before touching the pasteboard or Accessibility.
        fake.log.clear()
        fake.isTrusted = true
        runner.perform(.pasteImage(missingURL))
        #expect(fake.log.events.isEmpty)
        #expect(fake.scheduled.isEmpty)
    }

    @Test("Workspace effects route to their system calls and view/custom effects are no-ops")
    func workspaceAndNoOpEffects() {
        let fake = SystemFakeEffectSystem()
        let runner = EffectRunner(system: fake.system)
        let appURL = URL(fileURLWithPath: "/Applications/Safari.app")
        let webURL = URL(string: "https://example.com")!
        let fileURL = URL(fileURLWithPath: "/tmp/Notes.txt")

        runner.perform(.openApplication(appURL))
        runner.perform(.open(webURL))
        fake.openSucceeds = false
        runner.perform(.open(webURL))
        runner.perform(.open(fileURL))
        runner.perform(.revealInFinder(fileURL))
        runner.perform(.openView)
        runner.perform(.openSubview(id: "form"))
        runner.perform(.custom("toggle"))

        #expect(fake.log.events == [
            "open app Safari.app",
            "open https://example.com",
            "open https://example.com",
            "open file:///tmp/Notes.txt",
            "reveal Notes.txt",
        ])
        #expect(fake.scheduled.isEmpty)
    }

    @Test("Running a paste action from the launcher starts hiding the panel before copying and posts ⌘V after fade")
    func launcherPasteAndKeepOpenRouting() {
        let log = SystemEventLog()
        let fake = SystemFakeEffectSystem(log: log)
        let plugin = SystemFakePlugin(id: "snippets")
        plugin.rows = [
            ResultItem(
                id: "s1",
                title: "Greeting",
                icon: .symbol("doc.on.clipboard"),
                actions: [
                    ResultAction("Paste", .paste("Hello!")),
                    ResultAction("Copy", .copy("Hello!")),
                ]
            ),
            ResultItem(
                id: "s2",
                title: "Keep Open",
                icon: .symbol("pin"),
                actions: [
                    ResultAction("Copy", .copy("Pinned"), keepsPanelOpen: true),
                ]
            ),
        ]
        let world = SystemWorld(plugins: [plugin], effects: EffectRunner(system: fake.system))
        let rig = SystemPanelRig(world: world, log: log)

        rig.controller.show()
        rig.model.userEdited("g")
        rig.model.performPrimary()

        #expect(rig.controller.isHiding)
        #expect(log.events == [
            "fade out",
            "pasteboard string Hello!",
            "accessibility check",
            "schedule \(EffectRunner.pasteDelay)",
        ])

        rig.finishFades()
        #expect(!rig.panel.isVisible)
        fake.runScheduled()
        #expect(log.events.last == "post ⌘V")

        // An action with keepsPanelOpen runs its copy effect without dismissing the panel.
        log.clear()
        rig.controller.show()
        rig.model.userEdited("g")
        rig.model.moveSelection(by: 1)
        #expect(rig.model.selectedItem?.result.id == "s2")
        rig.model.performPrimary()
        #expect(rig.panel.isVisible)
        #expect(!rig.controller.isHiding)
        #expect(log.events == ["pasteboard string Pinned"])
        #expect(fake.scheduled.isEmpty)
        rig.panel.expectNeverReallyShown()
    }
}
