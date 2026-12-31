import Testing
@testable import HomeApp

/// 16a - White or color: a Matter light keeps its old hue and saturation while it shows a white,
/// so what changed last decides, not the values alone.
struct LightModeTrackerTests {
    // Book Shelf Left's stale color (hue 186, saturation 16), and 2700K as 370 mireds read back.
    private let staleHue = 186.0, staleSaturation = 16.0, warm = 2703

    @Test func aWhiteThisAppWroteStaysWhiteOnceReportedBack() {
        var tracker = LightModeTracker()
        // First read: the values alone say color (the old hue and saturation).
        #expect(tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: 4000) == .color)
        tracker.wrote(.white(kelvin: 2700), to: "a")
        // Not reported yet: as it was.
        #expect(tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: 4000) == .color)
        // Reported: 2700K, hue and saturation unchanged.
        #expect(tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: warm) == .white)
        // And on every later read of the same values.
        #expect(tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: warm) == .white)
    }

    @Test func aWhiteSetElsewhereIsWhiteWhenOnlyTheTemperatureMoves() {
        var tracker = LightModeTracker()
        _ = tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: 4000)
        #expect(tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: warm) == .white)
    }

    @Test func aColorSetElsewhereIsColorWhenOnlyHueAndSaturationMove() {
        var tracker = LightModeTracker(seen: ["a": .init(hue: staleHue, saturation: staleSaturation, kelvin: warm, white: true)])
        #expect(tracker.mode(for: "a", inferred: .color, hue: 0, saturation: 90, kelvin: warm) == .color)
    }

    @Test func aColorThisAppWroteIsColor() {
        var tracker = LightModeTracker(seen: ["a": .init(hue: staleHue, saturation: staleSaturation, kelvin: warm, white: true)])
        tracker.wrote(.color(hue: 215, saturation: 85), to: "a")
        #expect(tracker.mode(for: "a", inferred: .white, hue: 215, saturation: 85, kelvin: warm) == .color)
    }

    @Test func bothMovingOrNoHistoryFallsBackToTheValues() {
        var tracker = LightModeTracker(seen: ["a": .init(hue: staleHue, saturation: staleSaturation, kelvin: 4000, white: false)])
        #expect(tracker.mode(for: "a", inferred: .white, hue: 30, saturation: 60, kelvin: warm) == .white)
        #expect(tracker.mode(for: "b", inferred: .color, hue: 30, saturation: 60, kelvin: warm) == .color)
        #expect(tracker.mode(for: "c", inferred: .adaptive, hue: 30, saturation: 60, kelvin: warm) == .adaptive)
    }

    @Test func aWhiteLightCapturesAWhiteStep() {
        var tracker = LightModeTracker()
        tracker.wrote(.white(kelvin: 2700), to: "a")
        let mode = tracker.mode(for: "a", inferred: .color, hue: staleHue, saturation: staleSaturation, kelvin: warm)
        let color = LightColor(supportsColor: true, whiteRange: 2000...6500, hue: staleHue, saturation: staleSaturation,
                               kelvin: warm, mode: mode)
        #expect(color.choice == .white(kelvin: warm))
    }
}
