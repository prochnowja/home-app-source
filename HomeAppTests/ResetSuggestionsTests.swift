import Foundation
import Testing
@testable import HomeApp

/// F3.31 - Reset Suggestions (N1 to N5), against made-up homes only.
@MainActor
struct ResetSuggestionsTests {
    typealias Den = InteriorTemplateTests.Den
    typealias Sample = SampleMotionRoom

    @Test func aDismissedRowIsBack() throws {
        for state in [Sample.State.match, .matchShared] {
            let den = Den(state)
            den.standard.dismiss(try den.plan())
            #expect(!den.has(.matchTemplate) && den.standard.canReset(den.roomID))
            den.standard.reset(den.roomID)
            #expect(!den.standard.canReset(den.roomID))
            // The shared one's scene for its accents was dismissed as the sample was made, so that's first again.
            if let plan = den.read()?.plan(.oneScene) { den.standard.dismiss(plan) }
            #expect(den.has(.matchTemplate))
        }
    }

    @Test func aPickedLevelIsAskedAboutAgain() async throws {
        let den = Den()
        var tweak = StandardTweak()
        let id = BedroomTemplate.Difference.level.id(Sample.reading)
        tweak.levels[id] = 85
        await den.make(try den.plan(tweak))
        #expect(!den.has(.matchTemplate))
        den.standard.reset(den.roomID)
        #expect(den.level(Sample.reading, in: Sample.lights) == 85, "the home stays as it is")
        // The room's one scene for its accents was dismissed as the sample was made, so that's first again.
        if let plan = den.read()?.plan(.oneScene) { den.standard.dismiss(plan) }
        #expect(try den.plan().lights.map(\.id) == [id])
    }

    @Test func settingsStay() {
        let store = StandardSetStore(file: nil)
        store.change("den") { choices in
            choices.lightRoles = ["lamp": .secondary]
            choices.locks = ["one": true]
            choices.hiddenScenes = ["scene"]
            choices.handled = ["on/lamp"]
            choices.dismissedBedtime = true
        }
        let before = store.choices(in: "den")
        #expect(!store.canReset("den"))
        store.change("den") { choices in
            (choices.dismissed, choices.dismissedDevices, choices.dismissedHours, choices.leftAlone) = ([.dusk], ["on/shelf"], ["fans"], ["template/level/lamp"])
            (choices.dismissedDay, choices.dismissedMatch, choices.dismissedSilence) = (400, [400, 1300], true)
        }
        store.change("office") { $0.dismissed = [.dusk] }
        #expect(store.canReset("den"))
        store.reset("den")
        #expect(store.choices(in: "den") == before)
        #expect(store.choices(in: "office").dismissed == [.dusk], "only that room")
    }

    @Test func oneLeftToTheHomeAppIsUnlocked() {
        let store = StandardSetStore(file: nil)
        var plan = StandardPlan(row: .convert("made"), group: .someoneHere, roomID: "den", roomName: "Den", tweak: StandardTweak())
        plan.under = "made"
        store.setLocked(true, "own", in: "den")
        store.dismiss(plan)
        store.setDismissed([plan], in: "den")
        store.reset("den")
        #expect(store.choices(in: "den").locks == ["own": true, "made": false])
        #expect(store.dismissed["den"]?.isEmpty == true)
    }

    /// Locked by hand, one the Home app made is listed with the dismissed ones too, and stays locked (N4).
    @Test func oneLockedByHandStays() throws {
        let store = StandardSetStore(file: nil)
        let plans = ["made", "own"].map { StandardPlan(row: .convert($0), group: .someoneHere, roomID: "den", roomName: "Den", tweak: StandardTweak()) }
        store.dismiss(plans[0])
        store.setLocked(true, "own", in: "den")
        store.setDismissed(plans, in: "den")
        store.reset("den")
        #expect(store.choices(in: "den").locks == ["own": true, "made": false])
        #expect(store.dismissed["den"]?.map(\.row) == [.convert("own")] && !store.canReset("den"))
        let kept = try JSONDecoder().decode(StandardRoomChoices.self, from: JSONEncoder().encode(store.choices(in: "den")))
        #expect(kept.ownLocks == ["own"], "it's still known after a launch")
        store.bringBack(plans[1])
        #expect(store.choices(in: "den").locks["own"] == false && store.choices(in: "den").ownLocks.isEmpty)
    }

    @Test func notWhileSomethingIsWritten() {
        let store = StandardSetStore(file: nil)
        store.change("den") { $0.dismissed = [.dusk] }
        store.writing["den"] = .dusk
        store.reset("den")
        #expect(!store.canReset("den") && store.choices(in: "den").dismissed == [.dusk])
    }
}
