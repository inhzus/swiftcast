import Foundation
import SwiftCastPluginKit
import Testing
@testable import SnippetPlugin

@MainActor
final class EmptyViewMessageTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)")

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func plugin(schema: String) throws -> SnippetPlugin {
        SnippetPlugin(database: try Database(url: folder.appending(path: "snippets.db"), schema: schema))
    }

    @Test func leavesTheDefaultWhenSnippetsLoad() throws {
        let plugin = try plugin(schema: SnippetPlugin.schema)
        #expect(plugin.emptyViewMessage(for: nil) == nil)
    }

    @Test func saysSnippetsCouldNotLoadWhenUnavailable() throws {
        let plugin = try plugin(schema: SnippetStoreTests.unreadableSchema)
        #expect(plugin.emptyViewMessage(for: nil) == "Couldn’t load snippets")
    }
}
