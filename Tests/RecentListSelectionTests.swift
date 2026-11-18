import SwiftUI
import Testing
@testable import MPVLauncher

@Suite("Recent list selection")
struct RecentListSelectionTests {
    private let first = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/first.mkv"])
    private let second = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/second.mkv"])
    private let third = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/third.mkv"])

    private var launches: [MPVLaunchPersistence.RecentLaunch] { [first, second, third] }

    @Test("The list starts without a row and either arrow selects the newest")
    func noRowStart() {
        for direction in [MoveCommandDirection.up, .down] {
            var selection = RecentListSelection()
            #expect(selection.launch == nil)
            selection.move(direction, in: launches)
            #expect(selection.launch == first)
        }
    }

    @Test("Moving stops at both ends of the list")
    func movementClamps() {
        var selection = RecentListSelection()
        selection.move(.down, in: launches)
        selection.move(.up, in: launches)
        #expect(selection.launch == first)
        selection.move(.down, in: launches)
        selection.move(.down, in: launches)
        selection.move(.down, in: launches)
        #expect(selection.launch == third)
    }

    @Test("Removing the selected row selects the row that takes its place")
    func removingSelectedRow() {
        var selection = RecentListSelection()
        selection.move(.down, in: launches)
        selection.didRemove(first, at: 0, remaining: [second, third])
        #expect(selection.launch == second)
        selection.didRemove(second, at: 0, remaining: [third])
        #expect(selection.launch == third)
        selection.didRemove(third, at: 0, remaining: [])
        #expect(selection.launch == nil)
    }

    @Test("Removing another row with the mouse doesn't create a selection")
    func removingUnselectedRow() {
        var selection = RecentListSelection()
        selection.didRemove(second, at: 1, remaining: [first, third])
        #expect(selection.launch == nil)
    }

    @Test("A selection that leaves history is cleared")
    func reconcilesMissingSelection() {
        var selection = RecentListSelection()
        selection.move(.down, in: launches)
        selection.reconcile(with: [first, second])
        #expect(selection.launch == first)
        selection.reconcile(with: [second, third])
        #expect(selection.launch == nil)
    }
}
