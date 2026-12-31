import Foundation
import SwiftData
import Testing
import UIKit
@testable import HomeApp

/// 35 - Contact Sensors: Door, Freezer, Door + Lock: Show As, Alert When Open, the open-time
/// rule, combining a door with its lock (in its room or another), the lock tap's decision,
/// Separate, both parts' automations, the grouped icons and the sample home.
@MainActor
struct ContactSensorTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func contact(_ id: String, open: Bool = false, since: Date? = nil, reachable: Bool = true) -> RoomFixture {
        RoomFixture(id: id, name: id.capitalized, kind: .contact, reachable: reachable, state: open ? 1 : 0, since: since)
    }

    private func lock(_ id: String, locked: Bool = true, reachable: Bool = true, writable: Bool = true) -> RoomFixture {
        RoomFixture(id: id, name: id.capitalized, kind: .lock, reachable: reachable, state: locked ? 1 : 0,
                    target: locked ? 1 : 0, writable: writable)
    }

    private func room(_ id: String, fixtures: [RoomFixture], automations: [RoomAutomation] = []) -> RoomSnapshot {
        RoomSnapshot(id: id, name: id.capitalized, sensors: [], scenes: [], lights: [], air: [], media: [],
                     fixtures: fixtures, automations: automations)
    }

    private func automation(_ id: String, uses ids: Set<String>) -> RoomAutomation {
        RoomAutomation(id: id, name: id.capitalized, isEnabled: true, group: .other, actions: [], usedChannelIDs: ids)
    }

    /// A store file in a folder of its own, removed after the test.
    private func withStoreURL(_ body: (URL) throws -> Void) throws {
        let folder = URL.temporaryDirectory.appending(path: "contacts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "home.store"))
    }

    // MARK: A1 Show As

    @Test func showAsOffersDoorFreezerWindowAndSensorAndPersistsAcrossLaunches() throws {
        #expect(ContactKind.allCases == [.door, .freezer, .window, .sensor])
        #expect(ContactKind.allCases.map(\.text) == ["Door", "Freezer", "Window", "Sensor"])
        // Nothing stored: a plain Sensor, never guessed from its name.
        #expect(ContactLogic.kind("back.door", RoomChoices()) == .sensor)
        try withStoreURL { url in
            do {
                let container = HomeData.container(url: url)
                let context = container.mainContext
                RoomLightsEditing.setContactKind("back.door", .door, roomID: "sunroom", existing: nil, in: context)
                let record = RoomLightsEditing.find("sunroom", in: RoomLightsEditing.all(in: context))
                RoomLightsEditing.setContactKind("freezer", .freezer, roomID: "sunroom", existing: record, in: context)
                RoomLightsEditing.setContactKind("window", .window, roomID: "sunroom", existing: record, in: context)
                // Changing it replaces the old choice; Sensor is stored as nothing.
                RoomLightsEditing.setContactKind("window", .sensor, roomID: "sunroom", existing: record, in: context)
                RoomLightsEditing.save(context)
            }
            // A new launch: the store opened again.
            let reopened = HomeData.container(url: url)
            let records = try reopened.mainContext.fetch(FetchDescriptor<RoomLights>())
            #expect(records.count == 1)
            let choices = RoomLightsEditing.choices(of: records.first)
            #expect(choices.contactKinds == ["back.door": .door, "freezer": .freezer])
            #expect(ContactLogic.kind("back.door", choices) == .door)
            #expect(ContactLogic.kind("freezer", choices) == .freezer)
            #expect(ContactLogic.kind("window", choices) == .sensor)
        }
    }

    // MARK: A2 Door glyph by state (the look itself is a device check)

    @Test func theDoorGlyphSwapsWithTheSensorsState() {
        #expect(ContactIcons.symbol(chosen: nil, kind: .door, open: false) == "door.left.hand.closed")
        #expect(ContactIcons.symbol(chosen: nil, kind: .door, open: true) == "door.left.hand.open")
        #expect(ContactIcons.symbol(chosen: nil, kind: .window, open: false) == "window.vertical.closed")
        #expect(ContactIcons.symbol(chosen: nil, kind: .window, open: true) == "window.vertical.open")
        #expect(ContactIcons.symbol(chosen: nil, kind: .freezer, open: true) == "snowflake")
        #expect(ContactIcons.symbol(chosen: nil, kind: .sensor, open: true) == "sensor.fill")
        // A chosen door keeps swapping; a chosen appliance has no open twin.
        #expect(ContactIcons.symbol(chosen: "door.french.closed", kind: .door, open: true) == "door.french.open")
        #expect(ContactIcons.symbol(chosen: "archivebox", kind: .freezer, open: true) == "archivebox")
        // A name not offered falls back to the kind's own.
        #expect(ContactIcons.symbol(chosen: "not.a.symbol", kind: .freezer, open: false) == "snowflake")
        // Open reads amber, closed gray (a freezer's ice blue), with the caption.
        let open = ContactLogic.reading(contact("d", open: true, since: now.addingTimeInterval(-125)), alertMinutes: 0, now: now)
        #expect(open.tone == .open && open.minutesOpen == 2)
        #expect(ContactLogic.caption(contact("d", open: true), open) == "Open 2 min")
        let closed = ContactLogic.reading(contact("d"), alertMinutes: 0, now: now)
        #expect(closed.tone == .closed && ContactLogic.caption(contact("d"), closed) == "Closed")
        let gone = contact("d", reachable: false)
        #expect(ContactLogic.caption(gone, ContactLogic.reading(gone, alertMinutes: 5, now: now)) == "No Response")
    }

    // MARK: A3 Alert When Open

    @Test func alertWhenOpenStopsAreSavedPerSensorWithAFreezerDefaultOfFive() throws {
        #expect(ContactLogic.alertStops == [0, 1, 2, 5, 10, 15, 30])
        #expect(ContactLogic.alertStops.map(ContactLogic.alertText) == ["Off", "1 min", "2 min", "5 min", "10 min", "15 min", "30 min"])
        // Defaults: a freezer 5, anything else Off.
        let freezer = RoomChoices(contactKinds: ["freezer": .freezer, "door": .door])
        #expect(ContactLogic.alertMinutes("freezer", freezer) == 5)
        #expect(ContactLogic.alertMinutes("door", freezer) == 0)
        #expect(ContactLogic.alertMinutes("plain", freezer) == 0)

        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setContactKind("freezer", .freezer, roomID: "garage", existing: nil, in: context)
        let record = RoomLightsEditing.find("garage", in: RoomLightsEditing.all(in: context))
        RoomLightsEditing.setOpenAlert("door", minutes: 10, roomID: "garage", existing: record, in: context)
        RoomLightsEditing.setOpenAlert("freezer", minutes: 0, roomID: "garage", existing: record, in: context)
        // Not a stop: ignored.
        RoomLightsEditing.setOpenAlert("door", minutes: 7, roomID: "garage", existing: record, in: context)
        let choices = RoomLightsEditing.choices(of: record)
        #expect(choices.openAlerts == ["door": 10, "freezer": 0])
        // A freezer turned Off stays Off; the door keeps its own time.
        #expect(ContactLogic.alertMinutes("freezer", choices) == 0)
        #expect(ContactLogic.alertMinutes("door", choices) == 10)
        // Changing it replaces the entry, one per sensor.
        RoomLightsEditing.setOpenAlert("door", minutes: 30, roomID: "garage", existing: record, in: context)
        #expect(record?.openAlerts.count == 2)
        #expect(RoomLightsEditing.choices(of: record).openAlerts["door"] == 30)
    }

    // MARK: A4 Open time and its alert

    @Test func anOpenSensorCountsDownToItsAlertThenTurnsRedOrange() {
        let opened = now.addingTimeInterval(-60)
        let early = ContactLogic.reading(contact("f", open: true, since: opened), alertMinutes: 5, now: now)
        #expect(early.tone == .open && early.minutesOpen == 1 && early.minutesLeft == 4)
        #expect(ContactLogic.alertLine(early, alertMinutes: 5) == "Alert in 4 min")
        #expect(early.progress == 0.2)
        // Part of a minute left still says a minute.
        let late = ContactLogic.reading(contact("f", open: true, since: now.addingTimeInterval(-290)), alertMinutes: 5, now: now)
        #expect(late.tone == .open && late.minutesLeft == 1)
        // At the alert time and after: over.
        let at = ContactLogic.reading(contact("f", open: true, since: now.addingTimeInterval(-300)), alertMinutes: 5, now: now)
        #expect(at.tone == .over && at.minutesLeft == nil && at.progress == 1)
        let past = ContactLogic.reading(contact("f", open: true, since: now.addingTimeInterval(-370)), alertMinutes: 5, now: now)
        #expect(past.tone == .over && past.minutesOpen == 6)
        #expect(ContactLogic.alertLine(past, alertMinutes: 5) == "Open past 5 min")
        #expect(ContactLogic.caption(contact("f", open: true), past) == "Open 6 min")
        // Off never turns red, however long.
        let off = ContactLogic.reading(contact("f", open: true, since: now.addingTimeInterval(-7200)), alertMinutes: 0, now: now)
        #expect(off.tone == .open && off.minutesLeft == nil && ContactLogic.alertLine(off, alertMinutes: 0) == nil)
        // Open with no time the app saw: only open, no count, never red on a guess.
        let unknown = ContactLogic.reading(contact("f", open: true, since: nil), alertMinutes: 1, now: now)
        #expect(unknown.tone == .open && unknown.minutesOpen == nil && unknown.progress == nil)
        #expect(ContactLogic.caption(contact("f", open: true), unknown) == "Open")
        // Closed: no count.
        let closed = ContactLogic.reading(contact("f", since: opened), alertMinutes: 5, now: now)
        #expect(closed.tone == .closed && ContactLogic.alertLine(closed, alertMinutes: 5) == nil)
    }

    @Test func thePopoversStatusSaysSinceWhenOnlyWhereTheAppSawIt() {
        let since = now.addingTimeInterval(-120)
        let seen = contact("d", open: true, since: since)
        let status = ContactLogic.status(seen, ContactLogic.reading(seen, alertMinutes: 0, now: now))
        #expect(status == "Open 2 min · since \(since.formatted(date: .omitted, time: .shortened))")
        let unseen = contact("d", open: true)
        #expect(ContactLogic.status(unseen, ContactLogic.reading(unseen, alertMinutes: 0, now: now)) == "Open")
    }

    // MARK: A5 Combine With Lock… (the migration test is in MigrationTests)

    @Test func combineWithLockSavesThePairHidesTheLockAndShowsOneCombinedDoor() throws {
        let sunroom = room("sunroom", fixtures: [contact("back.door"), lock("back.lock")])
        let entry = room("entry", fixtures: [lock("front.lock")])
        let rooms = [sunroom, entry]
        // Before: both squircles; every lock offered, this room's first.
        let before = DoorLocks.forRoom(sunroom, rooms: rooms, pairs: [:])
        #expect(before.combined.isEmpty && before.hiddenLockIDs.isEmpty)
        #expect(before.candidates.map(\.id) == ["back.lock", "front.lock"])
        #expect(before.candidates.map(\.roomName) == ["Sunroom", "Entry"])

        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setDoorLock("back.lock", for: "back.door", roomID: "sunroom", existing: nil, in: context)
        let records = RoomLightsEditing.all(in: context)
        #expect(records.first?.doorLocks == ["back.door back.lock"])
        let pairs = DoorLocks.pairs(records.map { ($0.roomID, $0.doorLocks) })
        let after = DoorLocks.forRoom(sunroom, rooms: rooms, pairs: pairs)
        #expect(after.combined["back.door"]?.lock.id == "back.lock")
        #expect(after.hiddenLockIDs == ["back.lock"])
        // The combined lock isn't offered again.
        #expect(after.candidates.map(\.id) == ["front.lock"])
        // The badge's look: gray while locked, amber while unlocked.
        #expect(!ContactLook.lock(lock("l")).active && ContactLook.lockSymbol(lock("l")) == "lock.fill")
        #expect(ContactLook.lock(lock("l", locked: false)).active && ContactLook.lockSymbol(lock("l", locked: false)) == "lock.open.fill")
    }

    @Test func aLockInAnotherRoomCombinesAndHidesThere() {
        let sunroom = room("sunroom", fixtures: [contact("back.door")])
        let entry = room("entry", fixtures: [lock("front.lock"), lock("side.lock")])
        let pairs = ["sunroom": ["back.door": "front.lock"]]
        let here = DoorLocks.forRoom(sunroom, rooms: [sunroom, entry], pairs: pairs)
        #expect(here.combined["back.door"]?.lock.roomID == "entry")
        #expect(here.hiddenLockIDs.isEmpty)
        let there = DoorLocks.forRoom(entry, rooms: [sunroom, entry], pairs: pairs)
        #expect(there.hiddenLockIDs == ["front.lock"] && there.combined.isEmpty)
        // A room with no contact sensor isn't offered any.
        #expect(there.candidates.isEmpty)
        // The sensor gone from its room: the pair does nothing and the lock comes back.
        let moved = room("sunroom", fixtures: [])
        #expect(DoorLocks.forRoom(entry, rooms: [moved, entry], pairs: pairs).hiddenLockIDs.isEmpty)
        // A lock is with one door at most: the first sensor (by ID) keeps it.
        let two = room("sunroom", fixtures: [contact("a.door"), contact("b.door")])
        let both = DoorLocks.forRoom(two, rooms: [two, entry], pairs: ["sunroom": ["a.door": "front.lock", "b.door": "front.lock"]])
        #expect(both.combined.keys.sorted() == ["a.door"])
    }

    @Test func combiningALockTakesItFromAnyOtherDoor() {
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setDoorLock("front.lock", for: "hall.door", roomID: "hall", existing: nil, in: context)
        RoomLightsEditing.setDoorLock("front.lock", for: "back.door", roomID: "sunroom", existing: nil, in: context)
        let records = Dictionary(RoomLightsEditing.all(in: context).map { ($0.roomID, $0.doorLocks) }, uniquingKeysWith: { a, _ in a })
        #expect(records["hall"] == [])
        #expect(records["sunroom"] == ["back.door front.lock"])
    }

    // MARK: A6 The lock tap

    @Test func tappingTogglesTheLockAndAsksOnlyToLockAnOpenDoor() {
        // Locked: unlock, never asking, open door or not.
        #expect(LockTap.decide(doorOpen: false, lock: lock("l")) == .unlock)
        #expect(LockTap.decide(doorOpen: true, lock: lock("l")) == .unlock)
        // Unlocked: lock; with the door open, ask first.
        #expect(LockTap.decide(doorOpen: false, lock: lock("l", locked: false)) == .lock)
        #expect(LockTap.decide(doorOpen: true, lock: lock("l", locked: false)) == .confirmLock)
        // The door's state unknown: lock without asking.
        #expect(LockTap.decide(doorOpen: nil, lock: lock("l", locked: false)) == .lock)
        // Jammed: try to lock.
        var jammed = lock("l", locked: false)
        jammed.state = 2
        #expect(LockTap.decide(doorOpen: false, lock: jammed) == .lock)
        // No Response, or not writable: nothing to do but open the popover.
        #expect(LockTap.decide(doorOpen: false, lock: lock("l", reachable: false)) == .unavailable)
        #expect(LockTap.decide(doorOpen: false, lock: lock("l", writable: false)) == .unavailable)
        #expect(LockTap.lock.target == 1 && LockTap.confirmLock.target == 1 && LockTap.unlock.target == 0)
        #expect(LockTap.unavailable.target == nil)
    }

    @Test func theLockWriteGoesToTheLocksRoomAndShowsItsRealStateAfter() async {
        let hall = SampleHomeStore(room: room("hall", fixtures: [lock("front.lock", locked: false)]))
        let writer = LockWriter()
        let homeLock = HomeLock(fixture: lock("front.lock", locked: false), roomID: "hall", roomName: "Hall")
        // An open door asks first; Cancel writes nothing.
        writer.tap(.confirmLock, lock: homeLock, store: hall)
        #expect(writer.confirming?.id == "front.lock")
        writer.cancel()
        #expect(writer.confirming == nil && !writer.writing)
        #expect(hall.room?.fixtures.first?.state == 0)
        // Lock: while out, the lock shows its target as moving; after, its own state.
        writer.tap(.lock, lock: homeLock, store: hall)
        #expect(writer.writing && writer.shown(homeLock.fixture).lockMoving == "Locking…")
        while writer.writing { await Task.yield() }
        #expect(writer.failure == nil)
        #expect(hall.room?.fixtures.first?.state == 1)
        #expect(writer.shown(homeLock.fixture).target == 0)
        // A write the lock refuses is said plainly.
        let unreachable = SampleHomeStore(room: room("hall", fixtures: [lock("front.lock", reachable: false)]))
        writer.tap(.unlock, lock: homeLock, store: unreachable)
        while writer.writing { await Task.yield() }
        #expect(writer.failure == "Couldn’t Unlock")
        // No store for its room: failed, not pretended.
        writer.tap(.lock, lock: homeLock, store: nil)
        #expect(writer.failure == "Couldn’t Lock")
    }

    // MARK: A7 Separate

    @Test func separateDoorAndLockRestoresBothSquircles() {
        let sunroom = room("sunroom", fixtures: [contact("back.door"), lock("back.lock")])
        let container = HomeData.container(inMemory: true)
        let context = container.mainContext
        RoomLightsEditing.setContactKind("back.door", .door, roomID: "sunroom", existing: nil, in: context)
        let record = RoomLightsEditing.find("sunroom", in: RoomLightsEditing.all(in: context))
        RoomLightsEditing.setDoorLock("back.lock", for: "back.door", roomID: "sunroom", existing: record, in: context)
        let combined = DoorLocks.forRoom(sunroom, rooms: [sunroom], pairs: ["sunroom": RoomLightsEditing.choices(of: record).doorLocks])
        #expect(combined.combined.count == 1 && combined.hiddenLockIDs == ["back.lock"])

        RoomLightsEditing.setDoorLock(nil, for: "back.door", roomID: "sunroom", existing: record, in: context)
        let choices = RoomLightsEditing.choices(of: record)
        #expect(choices.doorLocks.isEmpty)
        // Both back: the door as it was shown, the lock with its own squircle.
        let separated = DoorLocks.forRoom(sunroom, rooms: [sunroom], pairs: ["sunroom": choices.doorLocks])
        #expect(separated.combined.isEmpty && separated.hiddenLockIDs.isEmpty)
        #expect(ContactLogic.kind("back.door", choices) == .door)
        #expect(separated.candidates.map(\.id) == ["back.lock"])
    }

    // MARK: A8 Automations of both parts

    @Test func theCombinedDoorsAutomationsAreEveryOneThatUsesEitherPart() {
        let doorOpens = automation("door opens", uses: ["back.door"])
        let lockAtNight = automation("lock at night", uses: ["back.lock"])
        let unrelated = automation("lamps", uses: ["lamp"])
        let lockElsewhere = automation("leave home", uses: ["front.lock"])
        let sunroom = room("sunroom", fixtures: [contact("back.door"), lock("back.lock")],
                           automations: [lockAtNight, unrelated, doorOpens])
        let same = DoorLocks.forRoom(sunroom, rooms: [sunroom], pairs: ["sunroom": ["back.door": "back.lock"]])
        #expect(same.combined["back.door"]?.automations.map(\.id) == ["door opens", "lock at night"])

        // The lock in another room: that room's automations for it join the door's.
        let door = room("sunroom", fixtures: [contact("back.door")], automations: [doorOpens, unrelated])
        let entry = room("entry", fixtures: [lock("front.lock")], automations: [lockElsewhere, unrelated])
        let across = DoorLocks.forRoom(door, rooms: [door, entry], pairs: ["sunroom": ["back.door": "front.lock"]])
        #expect(across.combined["back.door"]?.automations.map(\.id) == ["door opens", "leave home"])
    }

    // MARK: A9 Change Icon

    @Test func everyOfferedContactIconIsInTheSDKInItsGroups() {
        #expect(ContactIcons.groups.map(\.title) == ["Doors and Windows", "Appliances", "General"])
        #expect(ContactIcons.options.count >= 30)
        #expect(Set(ContactIcons.options).count == ContactIcons.options.count)
        // The four freezer icons, and the spec's appliances.
        let appliances = ContactIcons.groups[1].symbols
        for symbol in ["snowflake", "refrigerator", "thermometer.snowflake", "archivebox", "cabinet", "washer", "oven"] {
            #expect(appliances.contains(symbol), "\(symbol) isn't offered")
        }
        let symbols = ContactIcons.options + Array(ContactIcons.openVariants.values)
            + ContactKind.allCases.map(ContactIcons.defaultSymbol(for:))
            + ["lock.fill", "lock.open.fill", "personalhotspot.slash", "link", "bell", "square.on.circle", "sensor.fill"]
        for symbol in symbols {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
        }
        // SF Symbols has no mailbox: the stand-in isn't named for one.
        #expect(UIImage(systemName: "mailbox") == nil)
        // Every closed door and window has its open twin offered.
        for symbol in ContactIcons.groups[0].symbols {
            #expect(ContactIcons.openVariants[symbol] != nil, "\(symbol) has no open twin")
        }
        // Every option has a VoiceOver name, not its symbol's.
        for symbol in ContactIcons.options {
            #expect(ContactIcons.label(symbol) != symbol, "\(symbol) has no VoiceOver name")
        }
    }

    @Test func anIconIsChosenKeptAndPutBackToDefault() throws {
        let name = "contact-icons-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let icons = ContactIcons(defaults: defaults)
        #expect(icons.symbol(for: "freezer", kind: .freezer, open: false) == "snowflake")
        icons.set("archivebox", for: "freezer")
        #expect(ContactIcons(defaults: defaults).symbol(for: "freezer", kind: .freezer, open: true) == "archivebox")
        icons.set(nil, for: "freezer")
        #expect(ContactIcons(defaults: defaults).chosen(for: "freezer") == nil)
    }

    // MARK: The sample home

    @Test func theSampleHomeHasADoorWithALockAndAFreezer() throws {
        let rooms = SampleHomeStore.otherRooms(now: now)
        let hall = try #require(rooms.first { $0.id == SampleHomeStore.hallRoomID })
        let kitchen = try #require(rooms.first { $0.id == SampleHomeStore.kitchenRoomID })
        #expect(hall.fixtures.contains { $0.id == SampleHomeStore.entryDoorID && $0.kind == .contact })
        #expect(hall.fixtures.contains { $0.id == SampleHomeStore.entryLockID && $0.kind == .lock && $0.writable })
        let freezer = try #require(kitchen.fixtures.first { $0.id == SampleHomeStore.freezerID })
        // Open six minutes: past a freezer's default alert.
        let reading = ContactLogic.reading(freezer, alertMinutes: ContactLogic.freezerAlertMinutes, now: now)
        #expect(reading.tone == .over && reading.minutesOpen == 6)
        let pairs = [SampleHomeStore.hallRoomID: [SampleHomeStore.entryDoorID: SampleHomeStore.entryLockID]]
        let combined = DoorLocks.forRoom(hall, rooms: rooms, pairs: pairs)
        #expect(combined.combined[SampleHomeStore.entryDoorID]?.lock.fixture.lockActionText == "Locked by keypad")
        #expect(combined.hiddenLockIDs == [SampleHomeStore.entryLockID])
    }
}
