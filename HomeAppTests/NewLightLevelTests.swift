import Foundation
import Testing
@testable import HomeApp

/// F49 - a new light in a row always comes on at a level that's said, against a made-up home only.
@MainActor
struct NewLightLevelTests {
    typealias Den = SharedRoomTests.Den
    typealias Sample = SampleLivingRoom

    /// The Living Room where nothing turns the lamp on, and the lamp as it is now.
    private func den(level: Int?, isOn: Bool = false, reachable: Bool = true) throws -> Den {
        let den = try Den { $0.removeAll() }
        den.home.scenes = []
        // Without one it would start from the template (F3.30, I11).
        den.home.room?.televisions = [RoomTelevision(id: "living-tv", name: "Example TV", reachable: true)]
        let index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.lamp })
        den.home.room?.lights[index].channels[0].level = level
        den.home.room?.lights[index].channels[0].isOn = isOn
        den.home.room?.lights[index].reachable = reachable
        return den
    }

    private func light(_ den: Den, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan.Light {
        try #require(den.plan(.darkLights, tweak).lights.first { $0.id == Sample.lamp })
    }

    private func scene(_ id: String, _ level: Int?, on: Bool = true, runBy: [String] = []) -> HomeAutomations.Scene {
        .init(id: id, name: id, steps: [.init(channelID: Sample.lamp, on: on, level: level)], runBy: runBy)
    }

    private func automation(_ id: String, _ level: Int?) -> HomeAutomations.Automation {
        SuggestionDen.automation(AutomationDraft(triggerID: id, name: id, start: .time(TimeOfDay(hour: 20, minute: 0)), steps: [.init(channelID: Sample.lamp, on: true, level: level)]))
    }

    /// What went wrong: a dimmer that's off reports 0%, and the row only turned it on.
    @Test func aDimmerThatsOffComesOnAtTheUsualLevel() throws {
        let den = try den(level: 0), light = try light(den)
        #expect(light.level == StandardRoom.usualLevel && light.text.contains("70%"))
        var tweak = StandardTweak()
        tweak.lights[Sample.lamp] = true
        #expect(try den.plan(.darkLights, tweak).new?.steps.first { $0.channelID == Sample.lamp }?.level == 70)
    }

    @Test func itsOwnLevelWhileItsOn() throws {
        let den = try den(level: 45, isOn: true)
        den.home.scenes = [scene("Reading", 60)]
        #expect(try light(den).level == 45)
        // Out of reach, what it last said isn't how it is now.
        let away = try self.den(level: 45, isOn: true, reachable: false)
        away.home.scenes = [scene("Reading", 60)]
        #expect(try light(away).level == 60)
    }

    @Test func offItGoesByTheHomeThenByWhatItReports() throws {
        let den = try den(level: 25)
        #expect(try light(den).level == 25)
        den.home.scenes = [scene("Reading", 60)]
        #expect(try light(den).level == 60)
        // The one most of them have, then the brightest. Off, 0% and no level say nothing.
        den.home.scenes += [scene("Movie", 30), scene("Dinner", 30), scene("Off", nil, on: false), scene("On", nil), scene("Zero", 0)]
        #expect(try light(den).level == 30)
        den.home.scenes.append(scene("Puzzle", 60))
        #expect(try light(den).level == 60)
    }

    /// A scene an automation runs is that automation's, and isn't counted twice.
    @Test func aSceneAnAutomationRunsCountsOnce() throws {
        let den = try den(level: 0)
        den.home.set([automation("evening", 40)])
        den.home.scenes = [scene("Evening", 40, runBy: ["evening"]), scene("Reading", 80)]
        #expect(try light(den).level == 80)
    }

    /// Nor twice when two run it, and what's stopped isn't counted.
    @Test func onlyWhatsInUseCounts() throws {
        let den = try den(level: 0)
        den.home.set([automation("weekdays", 30), automation("weekends", 30)])
        den.home.scenes = [scene("Evening", 30, runBy: ["weekdays", "weekends"]), scene("Reading", 80)]
        #expect(try light(den).level == 80)
        den.home.set([automation("old", 10), automation("older", 10)].map { var stopped = $0; stopped.isEnabled = false; return stopped })
        den.home.scenes = [scene("Old", 10, runBy: ["old"]), scene("Reading", 80)]
        #expect(try light(den).level == 80)
    }

    @Test func theBedtimeSceneSaysNothing() throws {
        let den = BedroomTemplateTests.Den { $0.removeAll() }
        let room = try #require(den.read()), lamp = try #require(room.lights.first { $0.hasLevel })
        let bedtime = try #require(den.home.scenes.first?.id)
        den.home.scenes = [.init(id: bedtime, name: "Bedtime", steps: [.init(channelID: lamp.id, on: true, level: 5)])]
        den.home.room?.scenes = [RoomScene(id: bedtime, name: "Bedtime", kind: .sleep)]
        for index in den.home.room?.lights.indices ?? 0..<0 {
            for channel in den.home.room?.lights[index].channels.indices ?? 0..<0 {
                den.home.room?.lights[index].channels[channel].level = 0
                den.home.room?.lights[index].channels[channel].isOn = false
            }
        }
        let read = try #require(den.read())
        #expect(read.bedtimeScenes.map(\.id) == [bedtime])
        #expect(read.usual(lamp, on: true, StandardTweak()).level == 70)
    }

    @Test func aPickedLevelIsWhatsSaved() async throws {
        let den = try den(level: 0)
        var tweak = StandardTweak()
        tweak.lights[Sample.lamp] = true
        tweak.levels[Sample.lamp] = 55
        let plan = try den.plan(.darkLights, tweak)
        #expect(plan.lights.first { $0.id == Sample.lamp }?.level == 55)
        await den.make(plan)
        #expect(den.home.automations.flatMap(\.draft.steps).contains { $0.channelID == Sample.lamp && $0.turnsOn == true && $0.level == 55 })
    }

    /// The light was turned on or off after the row was shown: it gets what the row said.
    @Test func theLevelShownIsWhatsSaved() async throws {
        for now in [(isOn: true, level: 25), (isOn: false, level: 0)] {
            let den = try den(level: now.isOn ? 0 : 45, isOn: !now.isOn)
            var tweak = StandardTweak()
            tweak.lights[Sample.lamp] = true
            let plan = try den.plan(.darkLights, tweak), shown = try #require(plan.lights.first { $0.id == Sample.lamp }?.level)
            #expect(shown == (now.isOn ? 70 : 45))
            let index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.lamp })
            den.home.room?.lights[index].channels[0].level = now.level
            den.home.room?.lights[index].channels[0].isOn = now.isOn
            await den.make(plan)
            #expect(den.home.automations.flatMap(\.draft.steps).contains { $0.channelID == Sample.lamp && $0.turnsOn == true && $0.level == shown })
        }
    }

    /// Its brightness can't be read at the tap: nothing is saved, rather than only "on".
    @Test func aLevelThatWentAwayIsRefused() async throws {
        let den = try den(level: 0)
        var tweak = StandardTweak()
        tweak.lights[Sample.lamp] = true
        let plan = try den.plan(.darkLights, tweak), index = try #require(den.home.room?.lights.firstIndex { $0.channels.first?.id == Sample.lamp })
        den.home.room?.lights[index].channels[0].level = nil
        await den.make(plan)
        #expect(den.home.saves.isEmpty && den.result?.state == .unchanged && den.result?.lines.first?.contains("no level to set") == true)
    }

    /// One without a level still only turns on, and one that an automation sets keeps what it has there.
    @Test func whereThereIsNothingToPick() throws {
        let plug = try light(self.den(level: nil))
        #expect(plug.level == nil && !plug.text.contains("%"))
        let den = try Den()
        #expect(try light(den).level == nil)
    }
}
