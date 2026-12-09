import Foundation
import Testing
@testable import DiveColorCorrector

struct GalleryTests {
    @Test(arguments: [
        (0, GalleryBottomState.editSelectedDisabled),
        (1, .editSelected),
        (2, .correct(2)),
        (30, .correct(30)),
        (31, .maximumReached),
    ])
    func bottomButtonFollowsSpecTable(count: Int, expected: GalleryBottomState) {
        #expect(GalleryBottomState(selectedCount: count) == expected)
    }

    @Test func selectionStopsAtThirtyAndShowsHint() {
        var selection = GallerySelection()
        selection.begin(with: "0")
        for i in 1..<30 { #expect(selection.toggle("\(i)") == .added) }
        #expect(selection.count == 30)
        #expect(selection.bottomState == .correct(30))
        #expect(selection.toggle("30") == .limitReached)
        #expect(selection.count == 30)
        #expect(selection.limitHintVisible)
        // Снятие отметки убирает подсказку и снова позволяет добавлять.
        #expect(selection.toggle("5") == .removed)
        #expect(!selection.limitHintVisible)
        #expect(selection.toggle("30") == .added)
    }

    @Test func longPressEntersModeAndDeselectingAllExits() {
        var selection = GallerySelection()
        #expect(!selection.isActive)
        #expect(selection.bottomState == .editSelectedDisabled)
        selection.begin(with: "a")
        #expect(selection.isActive)
        #expect(selection.bottomState == .editSelected)
        selection.toggle("b")
        #expect(selection.bottomState == .correct(2))
        selection.toggle("a")
        selection.toggle("b")
        #expect(!selection.isActive)
    }

    @Test func cancelClearsSelection() {
        var selection = GallerySelection()
        selection.begin(with: "a")
        selection.toggle("b")
        selection.cancel()
        #expect(!selection.isActive)
        #expect(selection.count == 0)
    }

    @Test func removedAssetsLeaveSelection() {
        var selection = GallerySelection()
        selection.begin(with: "a")
        selection.toggle("b")
        selection.retain(["b"])
        #expect(selection.ids == ["b"])
        selection.retain([])
        #expect(!selection.isActive)
    }

    @Test func densityCyclesThreeFourTwoAndIsRemembered() throws {
        #expect(GridDensity.three.next == .four)
        #expect(GridDensity.four.next == .two)
        #expect(GridDensity.two.next == .three)
        let defaults = try #require(UserDefaults(suiteName: "GalleryTests.\(UUID().uuidString)"))
        #expect(GridDensity.stored(in: defaults) == .three)
        GridDensity.four.store(in: defaults)
        #expect(GridDensity.stored(in: defaults) == .four)
    }

    @Test(arguments: [(13.0, "0:13"), (188.0, "3:08"), (3725.0, "1:02:05"), (0.4, "0:00"), (59.6, "1:00")])
    func videoDurationBadge(seconds: Double, text: String) {
        #expect(DurationText.string(seconds) == text)
    }
}
