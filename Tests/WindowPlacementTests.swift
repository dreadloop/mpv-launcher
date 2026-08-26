import Foundation
import Testing
@testable import MPVLauncher

@Suite("Launcher window placement")
struct WindowPlacementTests {
    private let windowFrame = NSRect(
        x: 120,
        y: 300,
        width: 340,
        height: 356
    )

    @Test("Origin centers on the visible-frame midpoint")
    func centersOnPrimaryScreen() {
        let origin = WindowPlacement.centeredOrigin(
            windowFrame: windowFrame,
            visibleFrame: NSRect(x: 0, y: 25, width: 1440, height: 900)
        )

        #expect(origin.x == 550)
        #expect(origin.y == 297)
    }

    @Test("Origin stays centered on a display with a non-zero origin")
    func centersOnSecondaryScreen() {
        let origin = WindowPlacement.centeredOrigin(
            windowFrame: windowFrame,
            visibleFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        )

        #expect(origin.x == -1130)
        #expect(origin.y == 349.5)
    }
}
