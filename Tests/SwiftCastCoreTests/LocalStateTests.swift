import Foundation
import SwiftCastPluginKit
import Testing
@testable import SwiftCastCore

@MainActor
struct LocalStateTests {
    private struct Point: Codable, Equatable {
        var x: Double
        var y: Double
    }

    @Test func savesStringsAndCodableValues() {
        let state = LocalState(database: .inMemory(schema: AppDatabase.schema))
        #expect(state.string("source") == nil)
        state.set("com.apple.keylayout.ABC", forKey: "source")
        #expect(state.string("source") == "com.apple.keylayout.ABC")
        state.set(nil, forKey: "source")
        #expect(state.string("source") == nil)

        state.setValue(Point(x: 0.5, y: 0.2), forKey: "point")
        #expect(state.value(Point.self, forKey: "point") == Point(x: 0.5, y: 0.2))
        state.set("not json", forKey: "point")
        #expect(state.value(Point.self, forKey: "point") == nil)
    }
}
