import SwiftUI
import Testing
@testable import MPVLauncher

@Suite("Recent list selection")
struct RecentListSelectionTests {
    private let first = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/first.mkv"])
    private let second = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/second.mkv"])
    private let third = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/third.mkv"])

    private var launches: [MPVLaunchPersistence.RecentLaunch] { [first, second, third] }

    @Test("The launcher starts without a row and either arrow selects the newest")
    func noRowStart() {
        for direction in [MoveCommandDirection.up, .down] {
            var selection = RecentListSelection(start: .noRow, launches: launches)
            #expect(selection.launch == nil)
            selection.move(direction, in: launches)
            #expect(selection.launch == first)
        }
    }

    @Test("Moving stops at both ends of the list")
    func movementClamps() {
        var selection = RecentListSelection(start: .firstRow, launches: launches)
        #expect(selection.launch == first)
        selection.move(.up, in: launches)
        #expect(selection.launch == first)
        selection.move(.down, in: launches)
        selection.move(.down, in: launches)
        selection.move(.down, in: launches)
        #expect(selection.launch == third)
    }

    @Test("Removing the selected row selects the row that takes its place")
    func removingSelectedRow() {
        var selection = RecentListSelection(start: .noRow, launches: launches)
        selection.move(.down, in: launches)
        selection.didRemove(first, at: 0, remaining: [second, third])
        #expect(selection.launch == second)
        selection.didRemove(second, at: 0, remaining: [third])
        #expect(selection.launch == third)
        selection.didRemove(third, at: 0, remaining: [])
        #expect(selection.launch == nil)
    }

    @Test("Removing another row with the mouse doesn't create a launcher selection")
    func removingUnselectedRow() {
        var selection = RecentListSelection(start: .noRow, launches: launches)
        selection.didRemove(second, at: 1, remaining: [first, third])
        #expect(selection.launch == nil)
    }

    @Test("The history page selection follows a removed row")
    func historyPageRemoval() {
        var selection = RecentListSelection(start: .firstRow, launches: launches)
        selection.didRemove(third, at: 2, remaining: [first, second])
        #expect(selection.launch == second)
    }

    @Test("A selection that leaves history falls back to the list's starting state")
    func reconcilesMissingSelection() {
        var launcher = RecentListSelection(start: .noRow, launches: launches)
        launcher.move(.down, in: launches)
        launcher.reconcile(with: [second, third])
        #expect(launcher.launch == nil)

        var page = RecentListSelection(start: .firstRow, launches: launches)
        page.reconcile(with: [second, third])
        #expect(page.launch == second)
    }
}
