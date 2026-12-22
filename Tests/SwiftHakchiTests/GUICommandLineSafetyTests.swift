import Testing
@testable import SwiftHakchi

struct GUICommandLineSafetyTests {
    @Test func rejectsCommandsBeforeStartingTheGraphicalApp() {
        #expect(GUICommandLineSafety.isUnsupportedCommand(["app", "--prepare-snes-hakchi-startup"]))
        #expect(GUICommandLineSafety.isUnsupportedCommand(["app", "--check-packaged-resources"]))
        #expect(GUICommandLineSafety.isUnsupportedCommand(["app", "-psn_0_123", "--prepare-snes-hakchi-startup"]))
        #expect(!GUICommandLineSafety.isUnsupportedCommand(["app"]))
        #expect(!GUICommandLineSafety.isUnsupportedCommand(["app", "-psn_0_123"]))
    }
}
