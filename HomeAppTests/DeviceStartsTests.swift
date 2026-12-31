import Foundation
import Testing
@testable import HomeApp

/// F3.29 - Timeline Tweaks, T16 and T18: what another device starts, against a made-up home only.
@MainActor
struct DeviceStartsTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom
    typealias Automation = HomeAutomations.Automation

    /// The Living Room, with more to start things than its remote.
    private static var living: RoomSnapshot {
        var room = Sample.livingRoom
        room.lights = [Device(id: "lamp-device", name: "Side Lamp", kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: "side-lamp", name: "Side Lamp", isOn: false, level: 40)])]
        room.sensors = [SensorReading(id: "living-lux", kind: .lightLevel, value: 90, sensorName: "Living Room Sensor", updated: .now),
                        SensorReading(id: "living-motion", kind: .motion, value: 0, sensorName: "Hall Sensor", updated: .now)]
        room.fixtures += [RoomFixture(id: "living-door", name: "Patio Door", kind: .contact, reachable: true),
                          RoomFixture(id: "four", name: "Wall Remote", kind: .button, reachable: true, buttonCount: 2)]
        room.buttons += [RoomButton(id: "four-1", name: "Button", accessoryID: "four", serviceID: "four-1-service", labelIndex: 1),
                         RoomButton(id: "four-2", name: "Button", accessoryID: "four", serviceID: "four-2-service", labelIndex: 2)]
        return room
    }

    private static var home: HomeAutomations {
        let room = Sample.room()
        return HomeAutomations(vocabulary: .home(around: room, rooms: [living]), buttonNames: DeviceStarts.buttonNames([room, living], here: room.id))
    }

    private func made(_ start: AutomationDraft.Start, others: [String] = [], unusual: [HomeAutomations.UnusualStart] = []) -> Automation {
        var one = Automation(id: "one", name: "One", isEnabled: true, draft: AutomationDraft(triggerID: "one", name: "One", start: start))
        (one.otherStarts, one.unusualStarts) = (others, unusual)
        return one
    }
    private func text(_ start: AutomationDraft.Start) -> String? { DeviceStarts.text(made(start), in: Self.home) }

    // MARK: Its name (T18)

    @Test func namesDevicesInOtherRooms() {
        #expect(text(.button(buttonID: Sample.livingRemote, press: .double)) == "Living Room Remote, double press")
        #expect(text(.button(buttonID: "four-2", press: .long)) == "Wall Remote in Living Room, Button 2, long press")
        #expect(text(.power(channelID: "side-lamp", on: true)) == "Side Lamp in Living Room turns on")
        #expect(text(.power(channelID: Sample.lamp, on: false)) == "Floor Lamp turns off")
        #expect(text(.reading(sensorID: "living-lux", above: false, value: 20))?.hasPrefix("Living Room Sensor reads below 20") == true)
        #expect(text(.presence(sensorID: "living-motion", detected: true)) == "Hall Sensor in Living Room detects someone")
    }

    @Test func namesStartsNothingHereCanMake() {
        let read = AutomationDraft.Start.unknown(AutomationMapping.unreadableStart), kind = "a start set in Home"
        #expect(DeviceStarts.text(made(read, others: [kind], unusual: [.contact(sensorID: "living-door", open: true)]), in: Self.home) == "Patio Door in Living Room opens")
        #expect(DeviceStarts.text(made(read, others: [kind], unusual: [.anyPress(buttonID: Sample.livingRemote)]), in: Self.home) == "Living Room Remote, any press")
    }

    /// Never a guess: what has no name keeps what its row says, and one of several is still said.
    @Test func neverGuesses() {
        for start in [.unknown(AutomationMapping.unseenStart), .unknown(AutomationMapping.unreadableStart), .button(buttonID: "gone", press: .single), .power(channelID: "gone", on: true),
                      .reading(sensorID: "gone", above: true, value: 1)] as [AutomationDraft.Start] { #expect(text(start) == nil) }
        #expect(DeviceStarts.text(made(.button(buttonID: Sample.livingRemote, press: .single), others: [HomeAutomations.people]), in: Self.home)
            == "Living Room Remote, single press, or something this app can’t read")
        var both = made(.unknown("one of several things happens"))
        both.starts = [.button(buttonID: Sample.livingRemote, press: .single), .power(channelID: "side-lamp", on: true)]
        #expect(DeviceStarts.text(both, in: Self.home) == "Living Room Remote, single press, or Side Lamp in Living Room turns on")
    }

    @Test func theRoomIsSaidOnce() {
        #expect(DeviceStarts.plain("Den Lamp in Den turns on") == "Den Lamp turns on")
        #expect(DeviceStarts.plain("Lamp in Den turns on") == "Lamp in Den turns on")
        #expect(DeviceStarts.plain("Lamp") == "Lamp")
    }

    /// The name is the first bullet, and what the room has read stays as it was.
    @Test func itsNameIsTheFirstBullet() {
        let draft = AutomationDraft(name: "Remote", start: .unknown(AutomationMapping.unreadableStart), steps: [.init(channelID: Sample.lamp, on: false)]), vocabulary = AutomationVocabulary(room: Sample.room())
        #expect(AutomationBullets.all(draft, said: [], starts: "Living Room Remote, double press", vocabulary).first == "Living Room Remote, double press")
        #expect(AutomationBullets.all(draft, said: [], vocabulary).first == AutomationMapping.unreadableStart)
    }

    // MARK: Where it is (T16)

    /// A Bedroom whose list and home have these too, each as this room reads it.
    private static func den(_ others: [(draft: AutomationDraft, now: Automation)]) throws -> Den {
        let den = Den()
        den.home.set(den.home.automations + others.map(\.now))
        var room = try #require(den.home.room)
        let vocabulary = AutomationVocabulary(room: room)
        room.automations = room.automations.filter { automation in !others.contains { $0.now.id == automation.id } } + others.map { SampleHomeStore.automation($0.draft, enabled: true, in: vocabulary) }
        den.home.room = room
        return den
    }
    private static func other(_ id: String, _ start: AutomationDraft.Start, others: [String] = [], starts: [AutomationDraft.Start] = []) -> (draft: AutomationDraft, now: Automation) {
        // The room can't read what's in another.
        let draft = AutomationDraft(triggerID: id, name: id, start: .unknown(start == .unknown(AutomationMapping.unseenStart) ? AutomationMapping.unseenStart : AutomationMapping.unreadableStart), steps: [.init(channelID: Sample.lamp, on: false)])
        var whole = draft
        whole.start = start
        var now = Automation(id: id, name: id, isEnabled: true, draft: whole)
        (now.otherStarts, now.starts) = (others, starts)
        return (draft, now)
    }
    private static let unread = AutomationDraft.Start.unknown(AutomationMapping.unreadableStart)

    @Test func devicesHaveAGroupOfTheirOwn() throws {
        let den = try Self.den([Self.other("remote", .button(buttonID: Sample.livingRemote, press: .double)), Self.other("home", Self.unread, others: [HomeAutomations.people]),
                                Self.other("relay", .unknown(AutomationMapping.unseenStart)), Self.other("place", Self.unread, others: [HomeAutomations.location]),
                                Self.other("switch", .power(channelID: "side-lamp", on: true)), Self.other("lock", Self.unread, others: ["a start set in Home"]),
                                Self.other("mixed", Self.unread, others: [HomeAutomations.people], starts: [.power(channelID: "side-lamp", on: true)])])
        let day = try #require(den.day())
        // In the home's order, and people and places aren't devices.
        #expect(day.stops(in: .devices).map { $0.automations.map(\.id) } == [["remote", "relay", "switch", "lock", "mixed"]])
        #expect(day.stops(in: .allDay).first { $0.part == .other }?.automations.map(\.id) == ["home", "place"])
        #expect(!day.stops(in: .line).contains { $0.part == .devices } && day.stops.last?.part == .devices)
        #expect(den.isWhole())
        // Something held on the line, or waiting there, never lands past them.
        #expect(day.placing(.unknown("")).stops(in: .line).last?.part == .draft && day.placing(.time(TimeOfDay(hour: 23, minute: 0))).stops.last?.part == .devices)
    }

    @Test func nothingThereWithoutAny() throws {
        #expect(try #require(Den().day()).stops(in: .devices).isEmpty)
        // All of them are in a popover: no header.
        let day = try #require(try Self.den([Self.other("remote", .button(buttonID: Sample.livingRemote, press: .double))]).day())
        #expect(day.leavingOut(["remote"]).stops(in: .devices).isEmpty && day.leavingOut(["remote"], except: ["remote"]).stops(in: .devices).count == 1)
    }

    /// Knowing the name changes nothing about what the room may do with it.
    @Test func onlyWhatIsShownChanges() throws {
        let den = try Self.den([Self.other("remote", .button(buttonID: Sample.livingRemote, press: .double))]), plain = Den()
        #expect(den.rows == plain.rows)
        #expect(den.home.room?.automations.last?.draft?.start == Self.unread)
        #expect(den.read()?.items.first { $0.id == "remote" }?.lock == .fixed("\(AutomationMapping.unreadableStart).") )
    }
}
