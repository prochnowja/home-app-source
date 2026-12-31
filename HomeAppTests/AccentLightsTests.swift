import Foundation
import HomeKit
import Testing
@testable import HomeApp

/// F42 - Accent Lights (A1 to A8), against made-up homes only.
@MainActor
struct AccentLightsTests {
    typealias Sample = SampleLivingRoom
    typealias Den = SharedRoomTests.Den

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = AutomationDraft.Condition.between(time(6, 30), time(22))
    nonisolated private static let below = AutomationDraft.Condition.reading(sensorID: Sample.lux, above: false, value: 20)
    private static let oldName = "Living Room - Secondary Lights When Occupied"

    private func bulb(_ maker: String?, _ model: String?, isAnothersOwn: Bool = false) -> LightHardware? {
        LightHardware(isOutlet: false, isBulb: true, isAnothersOwn: isAnothersOwn, manufacturer: maker, model: model)
    }

    /// The sample room split, its Fan Light and the lights named here still in the main automation.
    private func den(mains: [String] = [Sample.fanLight, Sample.reading], accents: [String] = [Sample.strip], accentConditions: [AutomationDraft.Condition] = [day],
                     accentName: String = StandardKind.secondaryLights.name(in: Sample.roomName), _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
        let den = try Den { drafts in
            drafts[0].name = StandardKind.darkLights.name(in: Sample.roomName)
            drafts[0].conditions = [Self.day, Self.below]
            drafts[0].steps = mains.map { .init(channelID: $0, on: true, level: $0 == Sample.reading ? 55 : 100) }
            drafts[1].name = StandardKind.vacant.name(in: Sample.roomName)
            drafts.remove(at: 2)
            drafts.append(AutomationDraft(triggerID: "accents", name: accentName, start: .presence(sensorID: Sample.sensor, detected: true), conditions: accentConditions,
                                          steps: accents.map { .init(channelID: $0, on: true, level: 40) }))
            change(&drafts)
        }
        den.home.room = try Sample.withLampDimmer(Sample.withMainLight(#require(den.home.room)))
        den.use { $0.lights = Sample.splitUse }
        return den
    }

    private func steps(_ den: Den, _ kind: StandardKind) -> [AutomationDraft.Step] { den.one(kind)?.draft.steps ?? [] }

    // MARK: The rule (A2)

    @Test func whatALightIsIn() {
        #expect(LightHardware(isOutlet: true, isBulb: false, isAnothersOwn: false, manufacturer: nil, model: nil) == .plug)
        #expect(LightHardware(isOutlet: true, isBulb: false, isAnothersOwn: true, manufacturer: "Anyone", model: "X") == .plug)
        // The same maker's lamp dimmer and wall dimmer, however they're written.
        #expect(bulb("Lutron Electronics Co., Inc", "PD-3PCL-WH") == .lampDimmer && bulb("LUTRON", "pd-3pcl-xx") == .lampDimmer)
        #expect(bulb("Lutron Electronics Co., Inc", "PD-6WCL-XX") == nil && bulb("Another Maker", "PD-3PCL-WH") == nil)
        #expect(bulb("Signify Netherlands B.V.", "LWB014") == .socketBulb && bulb("philips", nil) == .socketBulb)
        // Without a maker or a model there's no telling.
        #expect(bulb(nil, nil) == nil && bulb("Lutron", nil) == nil && bulb("", "") == nil && bulb("Example Lighting", "EX-1") == nil)
        #expect(bulb("Example Cameras", "C1", isAnothersOwn: true) == .anothersOwn)
        // A wall switch or a relay, whoever made it.
        #expect(LightHardware(isOutlet: false, isBulb: false, isAnothersOwn: false, manufacturer: "Signify", model: nil) == nil)
    }

    @Test func whoseLightItIs() {
        func own(_ category: String, isCamera: Bool = false, _ services: [String] = [HMServiceTypeLightbulb]) -> Bool {
            HomeKitStore.isAnothersOwn(category: category, isCamera: isCamera, serviceTypes: Set(services))
        }
        #expect(own(HMAccessoryCategoryTypeIPCamera, isCamera: true))
        #expect(own(HMAccessoryCategoryTypeAirHumidifier) && own(HMAccessoryCategoryTypeAirPurifier))
        #expect(own(HMAccessoryCategoryTypeOther, [HMServiceTypeLightbulb, HMServiceTypeHumidifierDehumidifier]))
        // A ceiling fan's light is the room's.
        #expect(!own(HMAccessoryCategoryTypeFan, [HMServiceTypeLightbulb, HMServiceTypeFan]) && !own(HMAccessoryCategoryTypeLightbulb))
    }

    @Test func theOrder() {
        let used = LightRole.Use(days: 20, used: 20, dark: 20)
        for hardware in [LightHardware.plug, .lampDimmer, .socketBulb, .anothersOwn] {
            // Before how it's used, whether or not it comes on by itself.
            for isAutomated in [true, false] {
                #expect(LightRole.decide(hasColor: false, hardware: hardware, use: used, isAutomated: isAutomated) == .init(role: .secondary, reason: hardware.reason))
            }
            // After a pick, bedtime and color.
            #expect(LightRole.decide(hasColor: false, hardware: hardware, use: used, isAutomated: true, chosen: .main) == .init(role: .main, reason: .chosen))
            #expect(LightRole.decide(hasColor: false, hardware: hardware, use: nil, isAutomated: false, isAtBedtime: true).role == .nightLight)
            #expect(LightRole.decide(hasColor: true, hardware: hardware, use: nil, isAutomated: false).reason == .color)
            #expect(hardware.reason.isByKind)
            #expect(LightRole.counted(hasColor: false, hardware: hardware, chosen: nil) == .secondary && LightRole.counted(hasColor: false, hardware: hardware, chosen: .leftOut) == .secondary)
            #expect(LightRole.counted(hasColor: false, hardware: hardware, chosen: .main) == .main)
        }
        #expect(LightRole.decide(hasColor: false, use: used, isAutomated: true) == .init(role: .main, reason: .usedInTheDark))
        #expect([LightRole.Reason.plug, .lampDimmer, .socketBulb, .accent].map(\.text) == ["On a plug", "On a lamp dimmer", "A bulb, most likely in a lamp", "Another device’s own light"])
    }

    /// "Lamp" and "Accent" in a name say nothing, nor does "Ceiling".
    @Test func aNameSaysNothing() {
        func device(_ name: String, _ hardware: LightHardware?) -> Device {
            Device(id: name, name: name, kind: .light, reachable: true, unreachableSince: nil, channels: [Channel(id: name, name: name, isOn: false, level: 50, hardware: hardware)])
        }
        #expect(LightRole.counted(device("Accent Table Lamp", nil), chosen: [:]) == .main)
        #expect(LightRole.counted(device("Main Ceiling Light", .plug), chosen: [:]) == .secondary)
        #expect(LightRole.why(device("Main Ceiling Light", .plug), isAtBedtime: false) == .plug && LightRole.why(device("Lamp", nil), isAtBedtime: false) == nil)
        #expect(LightRole.why(device("Lamp", nil), isAtBedtime: true) == .bedtime)
    }

    /// One behind a relay goes by its wall switch, the first of its services.
    @Test func aRelayDoesntMakeItAnAccent() throws {
        let den = try den(), read = try #require(den.read())
        var light = try #require(read.lights.first { $0.id == Sample.fanLight })
        light.channelIDs.append(Sample.reading)
        #expect(read.role(of: light, isAutomated: true).role == .main)
        #expect(try read.role(of: #require(read.lights.first { $0.id == Sample.reading }), isAutomated: true) == .init(role: .secondary, reason: .lampDimmer))
    }

    // MARK: Picking it in Home Usage (A3, A4, A5)

    @Test func aGroupIsPickedAtOnce() {
        let store = StandardSetStore(file: nil), group = ["a", "b", "c"]
        store.tweak(.splitLights, in: "den") { $0.roles["a"] = .secondary }
        store.setLightRole(.main, of: group, in: "den")
        #expect(store.choices(in: "den").lightRoles == ["a": .main, "b": .main, "c": .main] && store.tweaks["den"]?[.splitLights]?.roles["a"] == nil)
        store.setLightRole(nil, of: group, in: "den")
        #expect(store.choices(in: "den").lightRoles.isEmpty)
    }

    @Test func theMenuChecksTheOneThatHolds() {
        func on(_ roles: [String: LightRole]) -> [LightRole?] {
            let kinds = LightKindPicks(["a", "b"], roles)
            return kinds.options.filter(kinds.isOn)
        }
        #expect(LightKindPicks(["a"], [:]).options == [.main, .secondary, nil])
        #expect(on([:]) == [nil] && on(["a": .main, "b": .main]) == [.main])
        // Two that differ: none is true of both.
        #expect(on(["a": .main]).isEmpty && on(["a": .main, "b": .secondary]).isEmpty)
        // A night light isn't shown as anything else.
        #expect(on(["a": .nightLight, "b": .nightLight]) == [.nightLight] && LightKindPicks(["a"], ["a": .nightLight]).options == [.main, .secondary, nil, .nightLight])
    }

    @Test func nightLightsCountWithTheAccents() throws {
        let room = try #require(SampleHomeStore().room), closet = try #require(room.lights.first { $0.name == "Closet Light" }?.channels.first?.id)
        func isAccent(_ change: (inout StandardRoomChoices) -> Void) throws -> Bool {
            var choices = StandardRoomChoices()
            change(&choices)
            let devices = HomeUsageDevice.make([room], choices: { _ in RoomChoices() }, saved: { _ in SavedState() }, roles: { _ in choices.lightKinds })
            let light = try #require(devices.first { $0.name == "Closet Light" })
            #expect(light.lightIDs == [closet] && light.kindName == (light.isSecondary ? "Accent" : "Main"))
            return light.isSecondary
        }
        #expect(try !isAccent { _ in })
        #expect(try isAccent { $0.nightLights = [closet] } && isAccent { $0.lightRoles = [closet: .nightLight] })
        // A pick wins over one that's found.
        #expect(try !isAccent { ($0.nightLights, $0.lightRoles) = ([closet], [closet: .main]) })
    }

    @Test func aGroupsRowIsAboutAllOfThem() {
        let channels = ["a", "b"].map { Channel(id: $0, name: $0, isOn: false, level: 50, hardware: $0 == "a" ? .plug : nil) }
        let group = Device(id: "g", name: "G", kind: .light, reachable: true, unreachableSince: nil, channels: channels, memberCount: 2)
        #expect(LightRole.ids(group) == ["a", "b"] && LightRole.counted(group, chosen: [:]) == .main && LightRole.counted(group, chosen: ["b": .secondary]) == .secondary)
        // One light and its relay: the light.
        #expect(LightRole.ids(Device(id: "s", name: "S", kind: .light, reachable: true, unreachableSince: nil, channels: channels)) == ["a"])
    }

    // MARK: The names (A1)

    @Test func newOnesAreAccentLights() async throws {
        #expect(StandardKind.secondaryLights.name(in: "Den") == "Den - Accent Lights When Occupied" && StandardKind.secondaryLights.sceneName(in: "Den") == "Den Accent Lights")
        #expect(LightRole.secondary.name == "Accent" && LightRole.secondary.rawValue == "secondary" && StandardKind.secondaryLights.rawValue == "secondaryLights")
        let file = Data(#"{"lightRoles":{"a":"secondary"},"standard":{"x":"secondaryLights"}}"#.utf8), read = try JSONDecoder().decode(StandardRoomChoices.self, from: file)
        #expect(read.lightRoles == ["a": .secondary] && read.standard == ["x": .secondaryLights])
    }

    @Test func oldOnesAreKnownAndShownByTheNewName() throws {
        let den = try den(accentName: Self.oldName), room = try #require(den.home.room), listed = try #require(room.automations.first { $0.id == "accents" })
        // On a device that didn't make it, by its name.
        #expect(StandardKind.of("accents", listed.draft, in: room.name, known: [:]) == .secondaryLights && StandardKind.isSplit(room.automations, in: room.name, known: [:]))
        #expect(StandardKind.shownName(listed, in: room.name, known: [:]) == "Living Room - Accent Lights When Occupied")
        #expect(den.read()?.day(sun: nil)?.shownName(listed, in: room.name, known: [:]) == "Accent Lights")
        #expect(!den.has(.splitLights))
        // Every text of a row says the new one, and what's written keeps the name.
        let plan = try den.plan(.moveAccents)
        #expect(plan.lines.first?.text == "Adds Reading Lamp at 55% to Living Room - Accent Lights When Occupied")
        #expect(plan.changes.first?.name == "Living Room - Accent Lights When Occupied" && plan.changes.first?.draft.name == Self.oldName)
        #expect(AutomationDeletion(listed, in: room, home: nil).title == "Delete Living Room - Accent Lights When Occupied?")
        #expect(StandardKind.closeShade.name(in: "Den", isSeveral: true) == "Den - Close Shades")
    }

    @Test func whatsShownForAName() {
        #expect(AccentNames.shown("Den Secondary Lights") == "Den Accent Lights" && AccentNames.shown("Den Secondary Lights 2") == "Den Accent Lights 2")
        #expect(AccentNames.shown("Den - Secondary Lights When Occupied 2") == "Den - Accent Lights When Occupied 2")
        #expect(AccentNames.shown("Secondary Lights Off") == "Secondary Lights Off" && AccentNames.shown("Movie Lights") == "Movie Lights")
        #expect(AccentNames.shown("The scene Den Secondary Lights stays.", in: "Den") == "The scene Den Accent Lights stays.")
        #expect(StandardKind.secondaryLights.sceneNames(in: "Den").contains("Den Secondary Lights"))
    }

    /// Its scene isn't one to run by hand, whichever name it has.
    @Test(arguments: ["Living Room Secondary Lights", "Living Room Accent Lights", "Living Room Accent Lights 2"]) func itsSceneIsntRunByHand(_ name: String) throws {
        let den = try den(), steps: [AutomationDraft.Step] = [.init(channelID: Sample.strip, on: true, level: 40), .init(channelID: Sample.lamp, on: true, level: 40)]
        for (id, name) in [("theirs", "Puzzle Night"), ("ours", name)] {
            den.home.room?.scenes.append(RoomScene(id: id, name: name, kind: .other))
            den.home.scenes.append(.init(id: id, name: name, steps: steps))
        }
        #expect(den.read()?.handScenes.map(\.id) == ["theirs"])
    }

    // MARK: The row that moves one (A6)

    @Test func itMovesOneAndBack() async throws {
        let den = try den(), before = den.readings, plan = try den.plan(.moveAccents)
        #expect(plan.title == "Move Reading Lamp to Accent Lights" && plan.closed == "Reading Lamp at 55%, out of Main Lights" && plan.isReady && plan.lights.map(\.id) == [Sample.reading])
        #expect(plan.say == ["The Reading Lamp is an accent light, but it comes on with the main lights.", "With the accent lights it comes on by day too, not only when it’s dark.", "It keeps its brightness."])
        // Into the other one first.
        #expect(plan.changes.map(\.id) == ["accents", Sample.occupied])
        #expect(den.readings == before && den.home.saves.isEmpty)
        await den.make(plan)
        #expect(steps(den, .darkLights).map(\.channelID) == [Sample.fanLight] && steps(den, .secondaryLights) == [.init(channelID: Sample.strip, on: true, level: 40), .init(channelID: Sample.reading, on: true, level: 55)])
        #expect(!den.has(.moveAccents) && den.result?.done == "Moved")
        await den.undo()
        #expect(den.readings == before && den.has(.moveAccents))
    }

    @Test(arguments: [1, 2]) func aRefusedSavePutsItBack(_ save: Int) async throws {
        let den = try den(), before = den.readings
        (den.home.refuses, den.home.refusesOn) = ("change its actions", save)
        await den.make(try den.plan(.moveAccents))
        #expect(den.readings == before && den.has(.moveAccents) && den.result?.state == .unchanged)
    }

    @Test func dismissKeepsItThere() throws {
        let den = try den(mains: [Sample.fanLight, Sample.reading, Sample.lamp]), room = den.roomID
        let both = try den.plan(.moveAccents)
        #expect(Set(both.lights.map(\.id)) == [Sample.reading, Sample.lamp] && both.title.hasSuffix("to Accent Lights"))
        // Remembered by the light: another one still asks.
        den.standard.change(room) { $0.leftAlone = [StandardAsk.accent.key(Sample.reading)] }
        #expect(try den.plan(.moveAccents).lights.map(\.id) == [Sample.lamp])
        den.standard.dismiss(try den.plan(.moveAccents))
        #expect(!den.has(.moveAccents))
        let gone = try #require(den.read()?.dismissedRows().first { $0.row == .moveAccents })
        #expect(gone.lights.count == 2)
        den.standard.bringBack(gone)
        #expect(den.has(.moveAccents))
    }

    @Test func whatWontMove() throws {
        // Its own pick of Main, and the main one's only light.
        let picked = try den()
        picked.standard.setLightRole(.main, of: Sample.reading, in: picked.roomID)
        #expect(!picked.has(.moveAccents))
        #expect(try !den(mains: [Sample.reading]).has(.moveAccents) && !den(mains: [Sample.reading, Sample.lamp]).has(.moveAccents))
        #expect(try !den(mains: [Sample.fanLight]).has(.moveAccents))
        // A night light goes by its own rows.
        let night = try den()
        night.standard.setLightRole(.nightLight, of: Sample.reading, in: night.roomID)
        #expect(!night.has(.moveAccents) && night.has(.nightLights))
        // Either automation locked, or with something this app can't read.
        for id in ["accents", Sample.occupied] {
            let locked = try den()
            locked.standard.setLocked(true, id, in: locked.roomID)
            #expect(!locked.has(.moveAccents))
            let unread = try den()
            var all = unread.home.automations
            all[try #require(all.firstIndex { $0.id == id })].hasUnread = true
            unread.home.set(all)
            #expect(!unread.has(.moveAccents))
        }
        // Not split, so there's no other one.
        let whole = try den { $0.removeAll { $0.triggerID == "accents" } }
        #expect(!whole.has(.moveAccents))
    }

    @Test func itSaysWhatElseChanges() throws {
        let nap = AutomationDraft.Condition.between(Self.time(8), Self.time(20))
        let den = try den(accentConditions: [nap, Self.below]), plan = try den.plan(.moveAccents)
        #expect(plan.say.count == 2 && plan.notes.isEmpty && Self.plain(plan.warnings) == ["The Reading Lamp won’t come on from 6:30 AM to 8 AM and 8 PM to 10 PM anymore."])
        var tweak = StandardTweak()
        tweak.lights[Sample.reading] = false
        let none = try den.plan(.moveAccents, tweak)
        #expect(!none.isReady && none.changes.isEmpty)
    }

    private static func plain(_ texts: [String]) -> [String] { texts.map { $0.replacing("\u{202F}", with: " ") } }

    /// What keeps the main lights off, or turns them off, and isn't there for the accents: a warning, never a
    /// stop, and Undo puts both back (A10 to A13).
    @Test(arguments: [
        (AutomationDraft.Condition.outside(time(12), time(14)), "will also come on during the 12 PM to 2 PM break."), (.contact(sensorID: "door", open: true), "will also come on while Den Door is closed."),
        (.contact(sensorID: "door", open: false), "will also come on while Den Door is open."), (.days([2, 3, 4, 5, 6]), "will also come on on Sunday and Saturday."),
        (.anyoneHome(true), "will also come on when no one is home."), (.anyoneHome(false), "will also come on when someone is home."), (.dark(false), "will also come on after sunset."),
        (.someoneHere(sensorID: Sample.sensor), "will come on whether or not Presence Sensor detects someone."), (nil, "won’t turn off after 10 minutes anymore."),
    ] as [(AutomationDraft.Condition?, String)]) func whatHeldTheMainOnesIsAWarning(_ condition: AutomationDraft.Condition?, _ text: String) async throws {
        let den = try den { drafts in
            if let condition { drafts[0].conditions.append(condition) } else { drafts[0].turnOffAfterMinutes = 10 }
        }
        den.home.room?.fixtures = [RoomFixture(id: "door", name: "Den Door", kind: .contact, reachable: true)]
        try await expectWarnings(den, ["The Reading Lamp " + text])
    }

    private func expectWarnings(_ den: Den, _ warnings: [String]) async throws {
        let before = den.readings, plan = try den.plan(.moveAccents)
        #expect(Self.plain(plan.warnings) == warnings, "\(plan.warnings)")
        #expect(plan.isReady && plan.kept.isEmpty && plan.problem == nil && plan.closed == "Reading Lamp at 55%, out of Main Lights")
        // The + opens it, and writes nothing.
        #expect(!plan.addsAsShown && !plan.addsNow(in: den.home))
        await den.standard.add(plan, in: den.home, role: .setup, suggestions: den.suggestions, read: den.read) { _, _ in }
        #expect(den.standard.opened[den.roomID] == .moveAccents && den.home.saves.isEmpty && den.readings == before)
        await den.make(plan)
        #expect(steps(den, .darkLights).map(\.channelID) == [Sample.fanLight] && steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading], "\(den.result?.lines ?? [])")
        #expect(den.result?.done == "Moved" && den.readings[Sample.occupied]?.conditions == before[Sample.occupied]?.conditions)
        await den.undo()
        #expect(den.readings == before && den.has(.moveAccents) && den.result?.state == .undone)
    }

    // MARK: Every difference is a warning (A10, A11, A13)

    nonisolated private static func level(_ value: Double, orEqual: Bool = false) -> AutomationDraft.Condition { .reading(sensorID: Sample.lux, above: false, value: value, orEqual: orEqual) }

    /// The two automations' conditions, and what the row says. Each is moved and undone.
    @Test(arguments: [
        // Both have hours: they end later, earlier, start later, and more than one of these.
        ([.between(time(6, 30), time(18, 30)), below], [day], ["The Reading Lamp won’t stop at 6:30 PM anymore.", "It will come on until 10 PM."]),
        ([.between(time(6, 30), time(18, 30)), below], [day, below], ["The Reading Lamp won’t stop at 6:30 PM anymore.", "It will come on until 10 PM when it’s dark."]),
        ([day, below], [.between(time(6, 30), time(18, 30))], ["The Reading Lamp will stop at 6:30 PM, not 10 PM."]),
        ([day, below], [.between(time(8), time(22))], ["The Reading Lamp won’t come on from 6:30 AM to 8 AM anymore."]),
        ([day, below], [.between(time(5), time(1))], ["The Reading Lamp will also come on from 5 AM to 6:30 AM and 10 PM to 1 AM."]),
        ([day, below], [.between(time(8), time(23))], ["The Reading Lamp won’t stop at 10 PM anymore.", "It will come on until 11 PM.", "It won’t come on from 6:30 AM to 8 AM anymore."]),
        // Only the accents' has hours, or only the main one.
        ([below], [day], ["The Reading Lamp will come on only from 6:30 AM to 10 PM."]),
        ([day, below], [], ["The Reading Lamp won’t stop at 10 PM anymore, and can come on at any hour."]),
        ([day, below], [below], ["The Reading Lamp won’t stop at 10 PM anymore, and can come on at any hour when it’s dark."]),
        // Not any hour when it waits for the sun.
        ([day, .dark(true)], [.dark(true)], ["The Reading Lamp won’t stop at 10 PM anymore, and can come on any time from sunset to sunrise."]),
        ([day], [.dark(false)], ["The Reading Lamp won’t stop at 10 PM anymore, and can come on any time from sunrise to sunset.", "It won’t come on after sunset anymore."]),
        ([.between(time(6, 30), time(18, 30)), below], [.outside(time(19), time(20))], ["The Reading Lamp will also come on from 6:30 PM to 7 PM and 8 PM to 6:30 AM."]),
        // What only the accents' has.
        ([day, below], [day, .outside(time(12), time(14))], ["The Reading Lamp won’t come on during the 12 PM to 2 PM break anymore."]),
        ([day, below], [day, .contact(sensorID: "door", open: true)], ["The Reading Lamp won’t come on while Den Door is closed anymore."]),
        ([day, below], [day, .contact(sensorID: "door", open: false)], ["The Reading Lamp won’t come on while Den Door is open anymore."]),
        ([day, below], [day, .days([2, 3, 4, 5, 6])], ["The Reading Lamp won’t come on on Sunday and Saturday anymore."]),
        ([day, below, .days([1, 2])], [day, .days([2, 3])], ["The Reading Lamp will also come on on Tuesday.", "It won’t come on on Sunday anymore."]),
        ([day, below], [day, .anyoneHome(true)], ["The Reading Lamp won’t come on when no one is home anymore."]),
        ([day, below], [day, .television(id: Sample.tv, on: false)], ["The Reading Lamp won’t come on while the TV is on anymore."]),
        ([day, below], [day, .television(id: Sample.tv, on: true)], ["The Reading Lamp won’t come on while the TV is off anymore."]),
        ([day, below], [day, .someoneHere(sensorID: Sample.sensor)], ["The Reading Lamp will come on only if Presence Sensor detects someone."]),
        // How dark it has to be.
        ([day], [day, below], ["The Reading Lamp won’t come on by day anymore, only when it’s dark."]),
        ([day, below], [day, level(50)], ["The Reading Lamp will come on when it’s lighter too: below 50 lux, not below 20 lux."]),
        ([day, below], [day, level(10)], ["The Reading Lamp will come on only when it’s darker: below 10 lux, not below 20 lux."]),
        ([day, below], [day, level(20, orEqual: true)], ["The Reading Lamp will come on when it’s lighter too: at or below 20 lux, not below 20 lux."]),
        ([day, .dark(true)], [day, below], ["The Reading Lamp will come on below 20 lux, not from sunset to sunrise."]),
        ([day, below], [day, .dark(true)], ["The Reading Lamp will come on from sunset to sunrise, not below 20 lux."]),
    ] as [([AutomationDraft.Condition], [AutomationDraft.Condition], [String])]) func whatDiffersIsAWarning(_ main: [AutomationDraft.Condition], _ accents: [AutomationDraft.Condition], _ warnings: [String]) async throws {
        let den = try den(accentConditions: accents) { $0[0].conditions = main }
        den.home.room?.fixtures = [RoomFixture(id: "door", name: "Den Door", kind: .contact, reachable: true)]
        try await expectWarnings(den, warnings)
    }

    @Test func itsBreakAndTurnOffAfterAreNamed() async throws {
        let nap = AutomationDraft.Condition.outside(Self.time(13), Self.time(15)), id = StandardBreak(label: "", from: Self.time(13), to: Self.time(15), stops: []).id
        let den = try den(accentConditions: [Self.day, nap]) { $0[$0.count - 1].turnOffAfterMinutes = 10 }
        den.home.set(den.home.automations.map { var one = $0; if one.id == "accents" { one.form = BreakForm(labels: [id: "Nap"]) }; return one })
        #expect(try den.plan(.moveAccents).warnings == ["The Reading Lamp won’t come on during Nap anymore.", "It will turn off after 10 minutes."])
        let both = try self.den { $0[0].turnOffAfterMinutes = 30; $0[$0.count - 1].turnOffAfterMinutes = 10 }
        try await expectWarnings(both, ["The Reading Lamp will turn off after 10 minutes, not 30."])
    }

    @Test(arguments: [true, false]) func anotherSensorIsAWarning(_ isAccentsMotion: Bool) async throws {
        let den = try den { $0[isAccentsMotion ? $0.count - 1 : 0].start = .presence(sensorID: "motion", detected: true) }
        den.home.room?.sensors.append(SensorReading(id: "motion", kind: .motion, value: 0, sensorName: "Presence Sensor", updated: .now, accessoryID: Sample.accessory))
        try await expectWarnings(den, [isAccentsMotion ? "The Reading Lamp will come on when the sensor sees motion, not when it detects someone in the room."
            : "The Reading Lamp will come on when the sensor detects someone in the room, not when it sees motion."])
    }

    /// By day, and whether or not the TV is on, is how the two kinds differ: one tap still moves it (A13).
    @Test func byDayAndTheTVStillMoveAtOnce() async throws {
        for more in [[], [AutomationDraft.Condition.television(id: Sample.tv, on: false)]] {
            let den = try den { $0[0].conditions += more }, before = den.readings, plan = try den.plan(.moveAccents)
            #expect(plan.warnings.isEmpty && plan.addsAsShown && plan.addsNow(in: den.home))
            await den.standard.add(plan, in: den.home, role: .setup, suggestions: den.suggestions, read: den.read) { _, _ in }
            #expect(steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading])
            await den.undo()
            #expect(den.readings == before)
        }
    }

    /// One in both comes on with the accents already, so it only loses what the main one gave it.
    @Test func oneInBothOnlyLoses() throws {
        func warnings(_ main: [AutomationDraft.Condition], _ accents: [AutomationDraft.Condition]) throws -> [String] {
            try Self.plain(den(accents: [Sample.strip, Sample.reading], accentConditions: accents) { $0[0].conditions = main; $0[0].steps[1].level = 40 }.plan(.moveAccents).warnings)
        }
        #expect(try warnings([.between(Self.time(6, 30), Self.time(18, 30)), Self.below], [Self.day]).isEmpty)
        #expect(try warnings([Self.day, Self.below], [.between(Self.time(6, 30), Self.time(18, 30))]) == ["The Reading Lamp will stop at 6:30 PM, not 10 PM."])
    }

    /// The main lights stop at 6:30 PM, and the accents come on at any time.
    private func anyTime(tv: Bool, accents: [AutomationDraft.Condition] = []) throws -> Den {
        let den = try den(accentConditions: accents) { $0[0].conditions = [.between(Self.time(6, 30), Self.time(18, 30)), Self.below] }
        if !tv { den.home.room?.televisions = [] }
        den.home.isBedroom = false
        return den
    }

    @Test func hoursAgainstNoneIsAWarning() async throws {
        let den = try anyTime(tv: false)
        #expect(try den.plan(.moveAccents).notes.isEmpty)
        try await expectWarnings(den, ["The Reading Lamp won’t stop at 6:30 PM anymore, and can come on at any hour."])
    }

    /// Go by the TV and Move, whichever is first, and each back again (F3.21).
    @Test(arguments: [[StandardRow.goByTV, .moveAccents], [.moveAccents, .goByTV]]) func eitherOrderWithTheTV(_ rows: [StandardRow]) async throws {
        let den = try anyTime(tv: true), before = den.readings, off = AutomationDraft.Condition.television(id: Sample.tv, on: false)
        let row = try den.plan(.goByTV)
        #expect(Self.plain(row.say) == ["The Fan Light and Reading Lamp come on when it’s dark and the TV is off, at any hour.", "Now they stop at 6:30 PM, so they will also come on from 6:30 PM to 6:30 AM while the TV is off."])
        await den.make(try den.plan(rows[0]))
        let between = den.readings
        #expect(!den.has(rows[0]) && den.has(rows[1]))
        // By the TV it has no hours to lose.
        #expect(try den.plan(rows[1]).warnings.isEmpty)
        await den.make(try den.plan(rows[1]))
        #expect(!den.has(.goByTV) && !den.has(.moveAccents))
        #expect(den.one(.darkLights)?.draft.conditions == [Self.below, off] && steps(den, .darkLights).map(\.channelID) == [Sample.fanLight])
        #expect(den.one(.secondaryLights)?.draft.conditions == [] && steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading])
        await den.undo()
        #expect(den.readings == between && den.has(rows[1]))
        // The first one's line went as the second was made, so it's undone right after it in a room of its own.
        let first = try anyTime(tv: true)
        await first.make(try first.plan(rows[0]))
        await first.undo()
        #expect(first.readings == before)
    }

    /// The same where the accents have hours too, until 10 PM.
    @Test(arguments: [[StandardRow.goByTV, .moveAccents], [.moveAccents, .goByTV]]) func eitherOrderWithHours(_ rows: [StandardRow]) async throws {
        let den = try anyTime(tv: true, accents: [Self.day]), late = ["The Reading Lamp won’t stop at 6:30 PM anymore.", "It will come on until 10 PM."]
        #expect(try Self.plain(den.plan(.moveAccents).warnings) == late)
        await den.make(try den.plan(rows[0]))
        let between = den.readings
        #expect(try den.plan(rows[1]).warnings.isEmpty)
        await den.make(try den.plan(rows[1]))
        #expect(den.one(.darkLights)?.draft.conditions.count == 3 && steps(den, .darkLights).map(\.channelID) == [Sample.fanLight] && steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading])
        await den.undo()
        #expect(den.readings == between && den.has(rows[1]))
    }

    @Test func aBreakIsCalledWhatItIs() throws {
        let nap = AutomationDraft.Condition.outside(Self.time(13), Self.time(15)), id = StandardBreak(label: "", from: Self.time(13), to: Self.time(15), stops: []).id
        let den = try den { $0[0].conditions.append(nap); $0[0].turnOffAfterMinutes = 10 }
        den.home.set(den.home.automations.map { var one = $0; if one.id == Sample.occupied { one.form = BreakForm(labels: [id: "Nap"]) }; return one })
        #expect(try den.plan(.moveAccents).warnings == ["The Reading Lamp will also come on during Nap.", "It won’t turn off after 10 minutes anymore."])
        // Where the accents' own break has it off too, nothing changes.
        let longer = try self.den(accentConditions: [Self.day, .outside(Self.time(12), Self.time(16))]) { $0[0].conditions.append(nap) }.plan(.moveAccents)
        #expect(Self.plain(longer.warnings) == ["The Reading Lamp won’t come on from 12 PM to 1 PM and 3 PM to 4 PM anymore."])
    }

    /// Several, and one the accents' automation turns on already.
    @Test func theWarningNamesWhatChanges() throws {
        let den = try den(mains: [Sample.fanLight, Sample.reading, Sample.lamp], accents: [Sample.strip, Sample.lamp]) { $0[0].conditions.append(.anyoneHome(true)); $0[0].turnOffAfterMinutes = 10 }
        let plan = try den.plan(.moveAccents)
        #expect(plan.warnings.first == "The Reading Lamp will also come on when no one is home." && plan.warnings.count == 3 && plan.warnings[1] == "The Floor Lamp will come on at 40%, not 100%.", "\(plan.warnings)")
        #expect(plan.warnings.last?.contains("Floor Lamp") == true && plan.warnings.last?.hasSuffix("won’t turn off after 10 minutes anymore.") == true)
        // Left out, there's nothing to warn about.
        var tweak = StandardTweak()
        for light in [Sample.reading, Sample.lamp] { tweak.lights[light] = false }
        #expect(try den.plan(.moveAccents, tweak).warnings.isEmpty)
    }

    /// The warning couldn't name what this app can't read (A12).
    @Test func whatCantBeReadIsNotOffered() throws {
        #expect(try !den { $0[0].conditions.append(.setInHome(index: 0, fingerprint: "x")) }.has(.moveAccents))
        let paused = try den()
        paused.home.set(paused.home.automations.map { var one = $0; if one.id == Sample.occupied { one.isEnabled = false }; return one })
        #expect(!paused.has(.moveAccents))
    }

    @Test func theSameBreakOnBothMoves() throws {
        let nap = AutomationDraft.Condition.outside(Self.time(12), Self.time(14)), plan = try den(accentConditions: [Self.day, nap]) { $0[0].conditions.append(nap) }.plan(.moveAccents)
        #expect(plan.isReady && plan.warnings.isEmpty && plan.addsAsShown)
    }

    @Test func theDarkAndTheTVAreSaid() throws {
        let off = AutomationDraft.Condition.television(id: Sample.tv, on: false), start = "With the accent lights it comes on "
        #expect(try den { $0[0].conditions.append(off) }.plan(.moveAccents).say.contains(start + "by day too, and whether or not the TV is on."))
        #expect(try den(accentConditions: [Self.day, Self.below]) { $0[0].conditions.append(off) }.plan(.moveAccents).say.contains(start + "when it’s dark, whether or not the TV is on."))
        #expect(try den { $0[0].conditions = [Self.day, off] }.plan(.moveAccents).say.contains(start + "whether or not the TV is on."))
        #expect(try den { $0[0].conditions = [Self.day] }.plan(.moveAccents).say.contains(start + "whenever someone comes in."))
    }

    /// Only a light that's main by the rule, or by a pick, keeps the main ones going.
    @Test func whatIsntAMainLightDoesntCount() throws {
        let two = try den(mains: [Sample.reading, Sample.lamp])
        two.standard.change(two.roomID) { $0.leftAlone = [StandardAsk.accent.key(Sample.lamp)] }
        #expect(!two.has(.moveAccents))
        two.standard.setLightRole(.main, of: Sample.lamp, in: two.roomID)
        #expect(try two.plan(.moveAccents).lights.map(\.id) == [Sample.reading])
        // A night light, and something that's no light.
        let night = try den()
        night.standard.setLightRole(.nightLight, of: Sample.fanLight, in: night.roomID)
        #expect(!night.has(.moveAccents))
        let fan = try den(mains: [Sample.reading]) { $0[0].steps.append(.init(channelID: Sample.fan, on: true, level: 20)) }
        #expect(!fan.has(.moveAccents))
    }

    @Test func oneInBothGoesByTheAccents() async throws {
        let den = try den(accents: [Sample.strip, Sample.reading]), plan = try den.plan(.moveAccents)
        #expect(plan.lights.map(\.text) == ["Reading Lamp at 40%"] && plan.closed == "Reading Lamp at 40%, out of Main Lights" && !plan.say.contains { $0.contains("brightness") })
        #expect(plan.changes.map(\.id) == [Sample.occupied])
        #expect(plan.warnings == ["The Reading Lamp will come on at 40%, not 55%."] && !plan.addsAsShown)
        await den.make(plan)
        #expect(steps(den, .darkLights).map(\.channelID) == [Sample.fanLight] && steps(den, .secondaryLights).first { $0.channelID == Sample.reading }?.level == 40)
        // The same level there: it does keep it. Turned off there: it stays where it is.
        let same = try self.den(accents: [Sample.strip, Sample.reading]) { $0[0].steps[1].level = 40 }
        #expect(try same.plan(.moveAccents).say.last == "It keeps its brightness.")
        let off = try self.den { $0[$0.count - 1].steps.append(.init(channelID: Sample.reading, on: false)) }
        #expect(!off.has(.moveAccents))
    }

    // MARK: When the main ones can't be put back

    /// Undo, with putting the main one back refused: the accents' keeps the light, and Undo can go again.
    @Test func undoNeverLeavesItWithoutOne() async throws {
        let den = try den(accentName: Self.oldName), before = den.readings
        await den.make(try den.plan(.moveAccents))
        (den.home.refuses, den.home.refusesOn) = ("change its actions", den.home.saves.count + 1)
        await den.undo()
        #expect(steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading] && steps(den, .darkLights).map(\.channelID) == [Sample.fanLight])
        #expect(den.result?.state == .left && den.result?.undo != nil && den.home.saves.count == 3)
        #expect(den.result?.lines.contains("\(Self.oldName) keeps Reading Lamp, so nothing is left without an automation.") == true, "\(den.result?.lines ?? [])")
        den.home.refuses = nil
        await den.undo()
        #expect(den.readings == before && den.result?.state == .undone)
    }

    /// The Move's second save takes the light out, HomeKit says no and won't take it back, nor will it be put back.
    @Test func aPartlyFinishedMoveDoesntEither() async throws {
        let den = try den(accentName: Self.oldName)
        den.home.meanwhile = { home in
            guard home.saves.count >= 2 else { return }
            (home.refuses, home.appliesRefused, home.keepsSteps) = ("change its actions", home.saves.count == 2, true)
        }
        await den.make(try den.plan(.moveAccents))
        #expect(steps(den, .darkLights).map(\.channelID) == [Sample.fanLight] && steps(den, .secondaryLights).map(\.channelID) == [Sample.strip, Sample.reading])
        #expect(den.home.saves.count == 3 && den.result?.state == .left)
        #expect(den.result?.lines.contains { $0.hasPrefix("\(Self.oldName) keeps Reading Lamp") } == true && den.result?.lines.contains { $0.contains("Left changed in \(StandardKind.darkLights.name(in: Sample.roomName))") } == true, "\(den.result?.lines ?? [])")
    }

    /// Someone who's sent to the Home app looks for the name it has there.
    @Test func aMessageHasTheRealName() async throws {
        let den = try den(accentName: Self.oldName), plan = try den.plan(.moveAccents)
        #expect(plan.lines.first?.text.contains("Accent Lights When Occupied") == true)
        (den.home.refuses, den.home.refusesOn) = ("change its actions", 1)
        var unfinished: [String]?
        den.home.meanwhile = { _ in unfinished = den.standard.choices(in: den.roomID).unfinished }
        await den.make(plan)
        #expect(den.result?.lines.first?.hasPrefix("\(Self.oldName): ") == true && unfinished?.contains(Self.oldName) == true)
        #expect(den.result?.lines.contains { $0.contains("Accent Lights When Occupied") } == false)
    }

    /// In a split bedroom, one that's still with the main lights is theirs to Suggest Changes until it's moved.
    @Test func aSuggestionGoesWhereTheLightIs() throws {
        typealias Room = SampleBedroom
        var room = Room.room()
        Room.split(&room)
        Room.withMainLight(&room)
        for isMoved in [false, true] {
            let den = BedroomTemplateTests.Den { drafts in
                drafts = room.automations.compactMap(\.draft)
                let main = drafts.firstIndex { $0.triggerID == Room.lights }!
                func on(_ ids: [String]) -> [AutomationDraft.Step] { ids.map { .init(channelID: $0, on: true, level: 40) } }
                drafts.append(AutomationDraft(triggerID: "accents", name: StandardKind.secondaryLights.name(in: room.name), start: drafts[main].start, conditions: [drafts[main].conditions[0]],
                                              steps: on(isMoved ? [Room.strip, Room.lamp] : [Room.strip])))
                drafts[main].steps = on(isMoved ? [Room.ceiling] : [Room.ceiling, Room.lamp])
            }
            den.home.room?.lights = room.lights
            let now = try #require(den.home.room), locked = try #require(den.home.homeAutomations()).locking(in: now, den.standard.choices(in: den.roomID), bedtimes: den.bedtimes)
            #expect(locked.secondaryLights.contains(Room.lamp) == isMoved && locked.secondaryLights.contains(Room.strip), "\(locked.secondaryLights)")
        }
    }

    @Test func aBedroomsMovesToo() async throws {
        typealias Room = SampleBedroom
        var room = Room.room()
        Room.split(&room)
        Room.withMainLight(&room)
        let den = BedroomTemplateTests.Den { $0 = room.automations.compactMap(\.draft) }
        den.home.room?.lights = room.lights
        // Split with the lamp as a main light, which it then no longer is.
        var tweak = StandardTweak()
        tweak.roles[Room.lamp] = .main
        den.standard.tweak(.splitLights, in: den.roomID) { $0 = tweak }
        await den.make(try den.plan(.splitLights, tweak))
        #expect(!den.has(.moveAccents))
        den.standard.setLightRole(nil, of: Room.lamp, in: den.roomID)
        let before = den.readings, plan = try den.plan(.moveAccents)
        #expect(plan.lights.map(\.id) == [Room.lamp])
        await den.make(plan)
        let items = den.read()?.items ?? []
        #expect(items.first { $0.kind == .darkLights }?.draft.steps.map(\.channelID) == [Room.ceiling])
        #expect(Set(items.first { $0.kind == .secondaryLights }?.draft.steps.map(\.channelID) ?? []) == [Room.lamp, Room.strip])
        await den.undo()
        #expect(den.readings == before)
    }

    // MARK: A room with only accents, and one that's hardly used (A7, A8)

    @Test func onlyAccentsKeepTheirRow() throws {
        let den = try Den()
        den.home.room = try Sample.withMainLight(#require(den.home.room))
        den.home.room?.lights.removeAll { $0.channels.contains { $0.id == Sample.fanLight } }
        den.home.room = try Sample.withLampDimmer(#require(den.home.room))
        den.use { $0.lights = Sample.splitUse }
        let plan = try den.plan(.darkLights)
        #expect(Set(plan.lights.map(\.id)) == [Sample.lamp, Sample.strip, Sample.reading] && Set(plan.lights.filter(\.isIncluded).map(\.id)) == [Sample.lamp, Sample.strip])
        #expect(!den.has(.splitLights) && !den.has(.moveAccents))
    }

    @Test func onlyAccentsHaveOneLightsRow() {
        var home = HomeUsageTests.Home()
        for id in ["strip", "lamp"] {
            home.record(id, [HomeUsageTests.date(3, 3, 18)..<HomeUsageTests.date(3, 3, 22)], recorded: [HomeUsageTests.date(2, 22, 0)..<HomeUsageTests.date(3, 8, 12)])
            home.device(id)
            home.devices[home.devices.count - 1].isSecondary = true
        }
        let report = HomeUsageReport(home.usage(room: "Den"), kinds: [.lights, .doors], heartbeat: UsageHeartbeat(), firstDay: nil)
        #expect(!report.hasBothLights && report.together.lanes.map(\.type).filter { $0.kind == .lights } == [.lights])
    }

    @Test(arguments: [LightHardware.plug, .lampDimmer, .socketBulb, .anothersOwn]) func oneThatsHardlyUsedIsntOffered(_ hardware: LightHardware) throws {
        func role(_ used: Int) throws -> LightRole? {
            let den = try Den { drafts in
                drafts[0].name = StandardKind.darkLights.name(in: Sample.roomName)
                drafts[0].conditions = [Self.day, Self.below]
                drafts.remove(at: 2)
            }
            var room = try Sample.withMainLight(#require(den.home.room))
            for index in room.lights.indices where room.lights[index].channels[0].id == Sample.reading { room.lights[index].channels[0].hardware = hardware }
            den.home.room = room
            den.use { $0.lights = Sample.splitUse.merging([Sample.reading: .init(days: 24, used: used, dark: used)]) { $1 } }
            return try den.plan(.splitLights).lights.first { $0.id == Sample.reading }?.role
        }
        #expect(try role(1) == .leftOut && role(20) == .secondary)
    }

    /// `-sampleLivingRoom accents` (debug) asks what it says it does.
    @Test func theSampleHasTheRow() throws {
        #expect(Sample.State(rawValue: "accents")?.isSplit == true && Sample.State(rawValue: "accentsWarning")?.isSplit == true)
        #expect(SampleHomeStore.otherRooms().first { $0.name == "Office" }?.lights.first?.channels.first?.hardware == .plug)
    }
}
