import CoreGraphics
import ScuttleIDs
import Testing
@testable import scuttle

struct DisplayChangeTests {
    private func display(_ uuid: DisplayID, main: Bool = false, spaces: [SpaceID] = [10, 20], current: SpaceID = 10,
                         visible: CGRect = .zero) -> Display {
        Display(uuid: uuid, id: 0, frame: .zero, visibleArea: visible, isMain: main, spaces: spaces.map(Space.desktop),
                currentSpaceID: current)
    }

    @Test func `A switch of Space is told from displays coming and going`() {
        let switched = DisplayChange(before: [display("a", main: true)], now: [display("a", main: true, current: 20)])
        #expect(switched.onlySwitchedSpaces)
        #expect(switched.shown == [20])
        #expect(!switched.displaysChanged)
        #expect(!switched.keepsWhatIsShown)

        let plugged = DisplayChange(before: [display("a", main: true)],
                                    now: [display("a"), display("b", main: true, spaces: [30], current: 30)])
        #expect(plugged.connected == ["b"])
        #expect(plugged.disconnected.isEmpty)
        #expect(plugged.mainChanged)
        #expect(!plugged.onlySwitchedSpaces)
    }

    @Test func `The Dock's area changing keeps what is shown and switches nothing`() {
        let change = DisplayChange(before: [display("a")], now: [display("a", visible: CGRect(x: 0, y: 0, width: 1, height: 1))])
        #expect(change.keepsWhatIsShown)
        #expect(change.onlySwitchedSpaces)
        #expect(change.shown.isEmpty)
    }

    @Test func `The Spaces a switch passes through are not the one to go back to`() {
        var snapshot = [display("a", spaces: [10, 20, 30], current: 10)]
        var target: SpaceID? = 30
        let model = DisplayModel(readSnapshot: { snapshot }, switchTarget: { _ in target })
        model.reconcile()
        for space: SpaceID in [20, 30] {
            snapshot = [display("a", spaces: [10, 20, 30], current: space)]
            model.reconcile()
        }
        target = nil
        model.reconcile()
        #expect(model.previousSpace(on: snapshot[0]) == nil, "nowhere was settled on before the switch began")
        snapshot = [display("a", spaces: [10, 20, 30], current: 20)]
        model.reconcile()
        #expect(model.previousSpace(on: snapshot[0]) == 30)
    }

    @Test func `An observer called from within another's re-read is told of everything since it last looked`() {
        var snapshot = [display("a", current: 10)]
        let model = DisplayModel(readSnapshot: { snapshot })
        model.reconcile()
        var first: [[SpaceID]] = [], second: [[SpaceID]] = []
        model.observe { model in
            first.append(model.change.shown)
            // As a hook that runs a command does: the displays are read again before the next observer is called.
            if snapshot[0].currentSpaceID == 20 {
                snapshot = [self.display("a", spaces: [10, 20, 30], current: 30)]
                model.reconcile()
            }
        }
        model.observe { second.append($0.change.shown) }
        snapshot = [display("a", current: 20)]
        model.reconcile()
        #expect(first == [[20], [30]])
        #expect(second == [[30], []], "10 to 30 in one step, then nothing new for the outer call")
    }
}
