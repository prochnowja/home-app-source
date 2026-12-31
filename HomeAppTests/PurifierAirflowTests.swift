import CoreFoundation
import Testing
@testable import HomeApp

/// 17d - Purifier Airflow: only a purifier that's on, where it animates, moves; Reduce Motion keeps it still.
struct PurifierAirflowTests {
    @Test func onlyAPurifierThatsOnMoves() {
        #expect(DeviceSymbol.isPurifier("air.purifier.fill") && DeviceSymbol.isPurifier("air.purifier"))
        #expect(DeviceSymbol.moves(name: "air.purifier.fill", active: true, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.moves(name: "fan.fill", active: true, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.moves(name: "air.purifier.fill", active: false, animates: true, reduceMotion: false))
        #expect(!DeviceSymbol.moves(name: "air.purifier.fill", active: true, animates: false, reduceMotion: false), "still in Do rows")
        #expect(!DeviceSymbol.moves(name: "air.purifier.fill", active: true, animates: true, reduceMotion: true))
    }
}

/// 17d - Purifier Airflow, option A: each lane's wave drifts out and fades, the lanes in turn.
struct PurifierWavesTests {
    @Test func eachWaveDriftsOutAndFades() {
        let period = PurifierWaves.period
        for lane in 0..<3 {
            let begin = Double(lane) * PurifierWaves.stagger + 0.0001
            let start = PurifierWaves.wave(lane: lane, at: begin)
            let middle = PurifierWaves.wave(lane: lane, at: begin + period * 0.25)
            let end = PurifierWaves.wave(lane: lane, at: begin + period * 0.999)
            #expect(start.offset < 1 && start.opacity < 0.01, "starts at the line's end, unseen")
            #expect(middle.opacity > 0.85, "seen while it leaves")
            #expect(end.offset > middle.offset && end.offset <= PurifierWaves.drift && end.opacity < 0.01, "drifts out and fades")
            #expect(PurifierWaves.wave(lane: lane, at: begin + period).offset < 1, "repeats")
        }
        // The lanes go in turn, not together.
        #expect(PurifierWaves.wave(lane: 0, at: 0.5).offset != PurifierWaves.wave(lane: 1, at: 0.5).offset)
    }
}
