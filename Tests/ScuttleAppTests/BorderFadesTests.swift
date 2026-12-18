import ScuttleIDs
import Testing
@testable import scuttle

struct BorderFadesTests {
    private let a = WindowID(1), b = WindowID(2)

    @Test func aWindowDrawnAtNoOpacityIsFadedUntilItCanBeSeen() {
        var fades = BorderFades()
        let shown = fades.note([a: 0, b: 1], of: [a, b])
        #expect(shown.faded == [a])
        #expect(shown.back.isEmpty)
        #expect(fades.isFaded(a))
        #expect(!fades.isFaded(b))

        let appeared = fades.note([a: 1, b: 1], of: [a, b])
        #expect(appeared.faded.isEmpty)
        #expect(appeared.back == [a])
        #expect(!fades.isFaded(a))
    }

    /// The opacities AppKit gave a window on the frames after it was ordered out, 16 ms apart.
    @Test func aWindowFadingOutIsFadedOnceItIsFaint() {
        var fades = BorderFades()
        var news: [[WindowID]] = []
        for alpha in [1, 0.79, 0.53, 0.33, 0.2, 0.11, 0.065, 0.037, 0.011] {
            news.append(fades.note([a: alpha], of: [a]).faded)
        }
        #expect(news == [[], [], [], [], [], [], [a], [], []])
    }

    @Test func aTranslucentWindowKeepsItsBorder() {
        var fades = BorderFades()
        #expect(fades.note([a: 0.3], of: [a]).faded.isEmpty)
        #expect(!fades.isFaded(a))
    }

    @Test func aWindowThatIsGoneOrForgottenIsNoLongerWatched() {
        var fades = BorderFades()
        _ = fades.note([a: 0, b: 0], of: [a, b])
        let gone = fades.note([b: 0], of: [a, b])
        #expect(gone.faded.isEmpty && gone.back.isEmpty)
        #expect(fades.faded == [b])
        fades.forget(b)
        #expect(fades.faded.isEmpty)
    }
}
