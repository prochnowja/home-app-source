import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F3d - Bedroom Fixes (P1 to P6), against a made-up home only.
@MainActor
struct BedroomFixesTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated static let lock = "Lock Physical Controls 1"

    /// One vacant that turns everything off and sets the Purifier to 60%, so no Vacant row is in the way.
    static func alone(tagged: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        Den(tagged: tagged) {
            $0[1].steps += [.init(channelID: Sample.lamp, on: false), .init(channelID: Sample.humidifier, on: false), .init(channelID: Sample.glow, on: false)]
            $0.remove(at: 2)
            change(&$0)
        }
    }

    static func locksControls(_ drafts: inout [AutomationDraft]) {
        for index in drafts[1].steps.indices where drafts[1].steps[index].channelID == Sample.purifier { drafts[1].steps[index].other = lock }
    }

    // MARK: Child lock (P1, P2)

    @Test func autoKeepsAChildLock() async throws {
        let den = Self.alone(Self.locksControls), before = den.readings
        let old = try #require(den.home[Sample.vacant]?.draft), plan = try den.plan(.purifierAuto), new = try #require(plan.changes.first?.draft)
        #expect(new.steps.first { $0.channelID == Sample.purifier } == .init(channelID: Sample.purifier, on: true, other: Self.lock, mode: .auto))

        // What's written: only its speed goes, and Auto comes. The child lock isn't touched.
        let was = AutomationMapping.plan(for: old, purifiers: [Sample.purifier]), written = AutomationMapping.plan(for: new, purifiers: [Sample.purifier])
        #expect(written.otherWrites == [Sample.purifier: Self.lock])
        #expect(ActionSetOwnership.unappliedChange(from: was, to: written, isTimer: false, ownsActions: true, hasActionSet: true, purifiers: [Sample.purifier]) == nil)
        #expect(Set(written.writes).subtracting(was.writes) == [.init(channelID: Sample.purifier, field: .mode, value: 1), .init(channelID: Sample.purifier, field: .power, value: 1)])
        #expect(Set(was.writes).subtracting(written.writes) == [.init(channelID: Sample.purifier, field: .level, value: 60)])
        #expect(!HomeKitStore.managedTypes.contains(HMCharacteristicTypeLockPhysicalControls))
        let lock = ActionChanges.Existing(id: "lock", value: 1, managed: false, serviceSet: true)
        let toAuto = ActionChanges.ops(existing: [.init(id: "speed", value: 60, managed: true, serviceSet: true), lock], wanted: ["mode": 1, "power": 1])
        #expect(toAuto == [.remove("speed"), .add("mode"), .add("power")])
        let back = ActionChanges.ops(existing: [lock, .init(id: "mode", value: 1, managed: true, serviceSet: true), .init(id: "power", value: 1, managed: true, serviceSet: true)], wanted: ["speed": 60])
        #expect(back == [.remove("mode"), .remove("power"), .add("speed")])
        // And read again it's what was asked.
        let read = AutomationMapping.draft(from: written, triggerID: Sample.vacant, purifiers: [Sample.purifier], purifierModes: [Sample.purifier])
        #expect(read.steps.first { $0.channelID == Sample.purifier } == new.steps.first { $0.channelID == Sample.purifier })

        await den.add(plan)
        #expect(den.home[Sample.vacant]?.draft.steps.first { $0.channelID == Sample.purifier }?.other == Self.lock)
        #expect(!den.has(.purifierAuto))
        await den.undo()
        #expect(den.readings == before)
    }

    // MARK: Why there's no row (P3)

    private func lines(_ den: Den) -> [String: String] { den.read()?.whyNotAuto(den.rows) ?? [:] }

    @Test func saysWhyThereIsNoAuto() {
        #expect(lines(Self.alone()).isEmpty)
        #expect(lines(Self.alone { $0[1].conditions.append(.anyoneHome(true)) }) == [Sample.vacant: "Can’t set the purifier to Auto here, because it has other conditions."])
        #expect(lines(Self.alone { $0[1].turnOffAfterMinutes = 5 }) == [Sample.vacant: "Can’t set the purifier to Auto here, because it has a Turn Off After."])
        #expect(lines(Self.alone { $0[1].changesOtherRooms = true }) == [Sample.vacant: "Can’t set the purifier to Auto here, because it also acts in other rooms."])
        // One already on Auto, or without it, has nothing to say.
        #expect(lines(Self.alone { $0[1].conditions.append(.anyoneHome(true)); $0[1].steps.removeAll { $0.channelID == Sample.purifier } }).isEmpty)
        let plain = Self.alone { $0[1].turnOffAfterMinutes = 5 }
        plain.home.room?.air[1].channels[0].purifier = PurifierState(mode: nil)
        #expect(lines(plain).isEmpty)
        // Nor does a room that isn't a bedroom.
        #expect(lines(Self.alone(tagged: false) { $0[1].turnOffAfterMinutes = 5 }).isEmpty)
    }

    @Test func saysNothingAboutOnesLeftAlone() throws {
        func den() -> Den { Self.alone { $0[1].turnOffAfterMinutes = 5 } }
        let locked = den(), stopped = den(), dismissed = den(), fixed = Self.alone { $0[1].changesOtherRooms = true }
        locked.standard.setLocked(true, Sample.vacant, in: locked.roomID)
        #expect(lines(locked).isEmpty)
        fixed.standard.setLocked(true, Sample.vacant, in: fixed.roomID)
        #expect(lines(fixed).isEmpty)
        stopped.home.edit(Sample.vacant) { $0.isEnabled = false }
        #expect(lines(stopped).isEmpty)
        dismissed.standard.change(dismissed.roomID) { $0.leftAlone.insert(StandardAsk.auto.key(Sample.purifier)) }
        #expect(lines(dismissed).isEmpty)
        // A row that lists it says why itself.
        let beside = Den { $0[1].turnOffAfterMinutes = 5; $0[2].steps.removeAll { $0.channelID == Sample.glow } }
        let row = try beside.plan(.oneVacant)
        #expect(row.kept.map(\.id) == [Sample.vacant])
        #expect(lines(beside).isEmpty)
    }

    /// A start that can't be seen: by its name or what's kept, else only when it's plain.
    @Test func anUnseenStart() {
        func den(_ name: String, _ change: @escaping (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
            Self.alone { drafts in
                (drafts[1].name, drafts[1].start) = (name, .unknown(AutomationMapping.unseenStart))
                change(&drafts)
            }
        }
        let why = [Sample.vacant: "Can’t set the purifier to Auto here, because this app can’t see what starts this."]
        #expect(lines(den("Room Vacant")) == why)
        #expect(lines(den("Routine 5")) == why)
        #expect(lines(den("Good Night")).isEmpty)
        // The room's own name isn't a time of day.
        let nursery = den("Night Nursery - When Vacant"), night = den("Night Nursery Good Night")
        for den in [nursery, night] {
            den.home.room?.name = "Night Nursery"
            den.bedtimes?.set(UsageID.scene("Bedtime"), in: UsageID.room("Night Nursery"), at: .now)
        }
        #expect(lines(nursery) == why)
        #expect(lines(night).isEmpty)
        #expect(lines(den("Room Occupied 2")).isEmpty)
        // It turns a light on, or another could be it as well.
        #expect(lines(den("Routine 5") { $0[1].steps.append(.init(channelID: Sample.glow, on: true)) }).isEmpty)
        #expect(lines(den("Routine 5") { drafts in
            var other = drafts[1]
            (other.triggerID, other.name) = ("other", "Routine 6")
            drafts.append(other)
        }).isEmpty)
        // With a vacant one that's known, a plain one isn't it.
        #expect(lines(den("Routine 5") { $0.append(AutomationDraft(triggerID: "known", name: "Empty", start: .presence(sensorID: Sample.sensor, detected: false), steps: [.init(channelID: Sample.strip, on: false)])) }).isEmpty)
        let kept = den("Good Night")
        kept.standard.change(kept.roomID) { $0.standard[Sample.vacant] = .vacant }
        #expect(lines(kept) == why)
    }

    // MARK: Only at night (P4)

    static func humid(tagged: Bool = true, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        alone(tagged: tagged) {
            $0[0].steps += [.init(channelID: Sample.humidifier, on: true, target: 45), .init(channelID: Sample.glow, on: true, level: 10)]
            change(&$0)
        }
    }

    @Test func onlyAtNight() async throws {
        let den = Self.humid(), before = den.readings, old = try #require(den.home[Sample.occupied]?.draft.steps), plan = try den.plan(.nightHumidifier)
        #expect(plan.title == "Run the Humidifier Only at Night")
        #expect(plan.closed == "Takes the Humidifier out of Room Occupied")
        #expect(plan.changes.map(\.id) == [Sample.occupied])
        await den.add(plan)
        // Its night light and the rest stay.
        #expect(den.home[Sample.occupied]?.draft.steps == old.filter { $0.channelID != Sample.humidifier })
        #expect(den.home[Sample.night]?.draft.steps.contains { $0.channelID == Sample.humidifier && $0.on == true } == true)
        #expect(!den.has(.nightHumidifier))
        await den.undo()
        #expect(den.readings == before)
        den.standard.dismiss(try den.plan(.nightHumidifier))
        #expect(!den.has(.nightHumidifier))
        den.standard.bringBack(try #require(den.read()?.dismissedRows().first { $0.row == .nightHumidifier }))
        #expect(den.has(.nightHumidifier))
    }

    @Test func oneWithNothingLeftIsTurnedOff() async throws {
        let den = Self.alone { $0.append(AutomationDraft(triggerID: "damp", name: "Damp", start: .presence(sensorID: Sample.sensor, detected: true),
                                                         conditions: [.between(Self.time(9), Self.time(17))], steps: [.init(channelID: Sample.humidifier, on: true)])) }
        let plan = try den.plan(.nightHumidifier)
        #expect(plan.closed == "Turns off Damp, which has nothing left to do")
        await den.make(plan)
        #expect(den.home["damp"]?.isEnabled == false)
        #expect(den.home["damp"]?.draft.steps.count == 1)
    }

    @Test func whenTheHumidifierStays() {
        // Nothing at bedtime turns it on.
        let never = Self.humid { $0[3 - 1].steps.removeAll { $0.channelID == Sample.humidifier } }
        never.home.scenes = [.init(id: Sample.scene, name: "Bedtime", steps: [.init(channelID: Sample.lamp, on: true)], runBy: [Sample.night])]
        #expect(!never.has(.nightHumidifier))
        // It runs at night too, or at any hour.
        #expect(!Self.humid { $0[0].conditions = [.between(Self.time(6, 30), Self.time(23))] }.has(.nightHumidifier))
        #expect(!Self.humid { $0[0].conditions = [] }.has(.nightHumidifier))
        // Undo couldn't put back what else is set on it.
        #expect(!Self.humid { for index in $0[0].steps.indices where $0[0].steps[index].channelID == Sample.humidifier { $0[0].steps[index].other = Self.lock } }.has(.nightHumidifier))
        #expect(!Self.humid(tagged: false).has(.nightHumidifier))
        let locked = Self.humid(), paused = Self.humid(), home = Self.humid()
        locked.standard.setLocked(true, Sample.occupied, in: locked.roomID)
        #expect(!locked.has(.nightHumidifier))
        paused.home.edit(Sample.occupied) { $0.isEnabled = false }
        #expect(!paused.has(.nightHumidifier))
        home.home.homeMade = [Sample.occupied]
        #expect(home.has(.convert(Sample.occupied)) && !home.has(.nightHumidifier))
    }

    // MARK: Off when it's empty (P5)

    @Test func vacantTurnsTheHumidifierOff() async throws {
        let off = AutomationDraft.Step(channelID: Sample.humidifier, on: false)
        #expect(try Den().plan(.oneVacant).changes.first?.draft.steps.contains(off) == true)
        let none = Den { $0.removeAll { $0.triggerID == Sample.vacant || $0.triggerID == Sample.lampOff } }
        #expect(try none.plan(.oneVacant).new?.steps.contains(off) == true)

        // Only that and its light are missing.
        let den = Self.alone { $0[1].steps.removeAll { [Sample.humidifier, Sample.glow].contains($0.channelID) } }, plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add to Vacant")
        #expect(plan.lights.filter(\.isIncluded).map(\.id) == [Sample.humidifier, Sample.glow])
        // Left out beside something else, it isn't asked about again.
        await den.make(try den.plan(.oneVacant, StandardTweak(lights: [Sample.humidifier: false])))
        #expect(den.home[Sample.vacant]?.draft.steps.contains { $0.channelID == Sample.humidifier } == false)
        #expect(!den.has(.oneVacant))
        await den.undo()
        #expect(den.has(.oneVacant))

        // Nothing turns it on, so nothing turns it off.
        let unused = Self.alone { drafts in for index in drafts.indices { drafts[index].steps.removeAll { $0.channelID == Sample.humidifier } } }
        unused.home.scenes = []
        #expect(!unused.has(.oneVacant))
    }

    // MARK: A new one (P6)

    @Test func aNewHumidifierIsOnlyForVacant() throws {
        func adds(_ den: Den) -> [StandardPlan] {
            den.standard.change(den.roomID) { choices in
                choices.known = den.home.room.map(StandardRoom.deviceIDs)?.filter { !$0.hasPrefix(Sample.humidifier) }
                choices.knownSince = .distantPast
            }
            return den.rows.filter { if case .add = $0.row { true } else { false } }
        }
        func strip(_ drafts: inout [AutomationDraft]) {
            for index in drafts.indices { drafts[index].steps.removeAll { $0.channelID == Sample.humidifier } }
            drafts[0].steps.removeAll { $0.channelID != Sample.purifier }
            drafts[1].steps = drafts[1].steps.map { $0.channelID == Sample.purifier ? .init(channelID: $0.channelID, on: true, mode: .auto) : $0 }
        }
        let den = Self.alone(strip)
        den.home.scenes = []
        #expect(adds(den).map(\.row) == [.add(Sample.vacant)])
        // Any other room still offers both.
        let other = Self.alone(tagged: false, strip)
        other.home.scenes = []
        other.standard.change(other.roomID) { $0.dismissed = [.lightsOn, .lightsOff, .fansOff] }
        #expect(Set(adds(other).map(\.row)) == [.add(Sample.vacant), .add(Sample.occupied)])
    }

    @Test func otherRoomsGiveWhatTheyDid() {
        let rows = Self.humid(tagged: false).rows
        #expect(!rows.isEmpty && !rows.contains { $0.row.isBedrooms })
        #expect(!rows.contains { $0.lights.contains { $0.id == Sample.humidifier } })
    }
}
