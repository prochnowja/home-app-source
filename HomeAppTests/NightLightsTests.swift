import Foundation
import Testing
@testable import HomeApp

/// F3k - Night Lights (L1 to L13), against a made-up bedroom only.
@MainActor
struct NightLightsTests {
    typealias Den = BedroomTemplateTests.Den
    typealias Sample = SampleBedroom

    nonisolated private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay { TimeOfDay(hour: hour, minute: minute) }
    nonisolated private static let day = AutomationDraft.Condition.between(time(6, 30), time(20))
    nonisolated private static let below = AutomationDraft.Condition.reading(sensorID: "bedroom-lux", above: false, value: 20)
    nonisolated private static let open = AutomationDraft.Condition.contact(sensorID: "bedroom-door", open: true)
    private static let pair = BreakForm(labels: [Sample.nap.id: "Nap"])

    /// Its lights, air and vacant one each by itself. The Floor Lamp comes on only with Bedtime, and nothing turns it off.
    private func den(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room)
        Sample.withNightLight(&room)
        return Den { drafts in
            drafts = room.automations.compactMap(\.draft)
            change(&drafts)
        }
    }

    /// That with the Ceiling Light, which has no color, beside the lamp and the strip, which have.
    private func splitDen(door: Bool = false, tv: Bool = false, nap: Bool = false, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
        var room = Sample.room()
        Sample.split(&room, nap: nap)
        Sample.withMainLight(&room)
        let den = Den { drafts in
            drafts = room.automations.compactMap(\.draft)
            change(&drafts)
        }
        den.home.room?.lights = room.lights
        if door { BedroomBreaksTests.addDoor(den) }
        if tv { den.home.room?.televisions = [RoomTelevision(id: "bedroom-tv", name: "Example TV", reachable: true)] }
        if nap {
            den.standard.change(den.roomID) { $0.breaks = [Sample.nap] }
            for index in den.home.automations.indices where den.home.automations[index].id == Sample.lights {
                var all = den.home.automations
                all[index].form = Self.pair
                den.home.set(all)
            }
        }
        return den
    }

    private func night(_ den: Den) -> Set<String> { Set(den.read()?.nightLights.map(\.id) ?? []) }
    private func one(_ kind: StandardKind, _ den: Den) -> HomeAutomations.Automation? { den.read()?.items.first { $0.kind == kind }.flatMap { den.home[$0.id] } }
    private func steps(_ den: Den, _ id: String) -> [String] { den.home[id]?.draft.steps.map(\.channelID) ?? [] }
    /// The automations in use that turn it on as someone comes in.
    private func comingOn(_ light: String, _ den: Den) -> [String] {
        den.home.automations.filter { automation in
            guard automation.isEnabled, case .presence(_, true, _) = automation.draft.start else { return false }
            return automation.draft.steps.contains { $0.channelID == light && $0.turnsOn == true }
        }.map(\.id)
    }

    // MARK: Which lights are (L1, L2)

    @Test func onlyWhatBedtimeAloneTurnsOn() {
        #expect(night(den()) == [Sample.lamp])
        // Someone coming in turns it on, by the room's sensor or any other, or by a start that can't be read.
        for start in [AutomationDraft.Start.presence(sensorID: Sample.sensor, detected: true), .presence(sensorID: "hall", detected: true), .unknown("Something")] {
            let den = den { $0.append(AutomationDraft(triggerID: "x", name: "X", start: start, steps: [.init(channelID: Sample.lamp, on: true)])) }
            #expect(night(den).isEmpty, "\(start)")
            // Not while that's off.
            var all = den.home.automations
            all[all.count - 1].isEnabled = false
            den.home.set(all)
            #expect(night(den) == [Sample.lamp], "\(start)")
        }
        // Emptying, or a time, doesn't rule it out.
        #expect(night(den { $0.append(AutomationDraft(triggerID: "x", name: "X", start: .time(Self.time(21)), steps: [.init(channelID: Sample.lamp, on: true)])) }) == [Sample.lamp])
        // The morning scene turns it on; one that turns it off doesn't matter.
        for on in [true, false] {
            let den = den()
            den.addScene("up", "Good Morning", [.init(channelID: Sample.lamp, on: on)], kind: .wakeUp)
            #expect(night(den) == (on ? [] : [Sample.lamp]))
        }
        // Bedtime doesn't turn it on.
        let dark = den { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.night { drafts[index].steps.removeAll { $0.channelID == Sample.lamp } } }
        dark.home.scenes[0].steps.removeAll { $0.channelID == Sample.lamp }
        #expect(night(dark).isEmpty)
        // Another device's own light, and a room without a bedtime.
        let own = den()
        for index in own.home.room?.lights.indices ?? 0..<0 where own.home.room?.lights[index].channels[0].id == Sample.lamp { own.home.room?.lights[index].roomLightByDefault = false }
        #expect(night(own).isEmpty)
        let shared = den()
        shared.bedtimes = UsageBedtimes()
        #expect(night(shared).isEmpty)
    }

    @Test func aChoiceGoesFirst() {
        let den = den()
        den.standard.setLightRole(.main, of: Sample.lamp, in: den.roomID)
        #expect(night(den).isEmpty)
        den.standard.setLightRole(.nightLight, of: Sample.strip, in: den.roomID)
        #expect(night(den) == [Sample.strip])
        den.standard.setLightRole(nil, of: Sample.lamp, in: den.roomID)
        #expect(night(den) == [Sample.lamp, Sample.strip])
    }

    @Test func storedKindsStillRead() throws {
        let old = try JSONDecoder().decode(StandardRoomChoices.self, from: Data(#"{"lightRoles":{"a":"main","b":"secondary","c":"leftOut","d":"later"}}"#.utf8))
        #expect(old.lightRoles == ["a": .main, "b": .secondary, "c": .leftOut] && old.nightLights.isEmpty)
        var choices = StandardRoomChoices()
        (choices.lightRoles, choices.nightLights) = (["a": .nightLight, "b": .main], ["b", "c"])
        let read = try JSONDecoder().decode(StandardRoomChoices.self, from: JSONEncoder().encode(choices))
        #expect(read == choices)
        #expect(read.lightKinds == ["a": .nightLight, "b": .main, "c": .nightLight])
        // Home Usage counts it with the lamps.
        #expect(LightRole.counted(hasColor: false, chosen: .nightLight) == .secondary)
    }

    // MARK: Never as someone comes in (L3)

    @Test func noRowTurnsItOn() throws {
        // Every row, open or closed, and what a new one would do.
        let dens = [den(), den { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].triggerID = "gone"; drafts[index].start = .time(Self.time(9)) } }, splitDen()]
        dens[2].standard.setLightRole(.nightLight, of: Sample.lamp, in: dens[2].roomID)
        for (index, den) in dens.enumerated() {
            for plan in den.rows {
                let drafts = plan.changes.filter { $0.kind != .turnOff }.map { ($0.id, $0.draft) } + [plan.new].compactMap(\.self).map { ("", $0) }
                for (id, draft) in drafts {
                    guard case .presence(_, true, _) = draft.start else { continue }
                    let had = den.home[id]?.draft.steps.contains { $0.channelID == Sample.lamp } == true
                    #expect(had || !draft.steps.contains { $0.channelID == Sample.lamp && $0.turnsOn == true }, "\(index) \(plan.row)")
                }
                if plan.isOccupied { #expect(!plan.lights.contains { $0.id == Sample.lamp && plan.row != .nightLights }, "\(index) \(plan.row)") }
            }
            let read = den.read(), light = read?.lights.first { $0.id == Sample.lamp }
            #expect(read?.bedroomHome(for: .init(id: Sample.lamp, name: "Floor Lamp", channels: [Sample.lamp], light: light), on: true, read?.items ?? [])?.item == nil)
        }
    }

    @Test func oneMadeANightLightIsTakenOut() async throws {
        let den = BedroomBreaksTests.split(), before = den.readings
        #expect(!den.has(.nightLights))
        den.standard.setLightRole(.nightLight, of: Sample.lamp, in: den.roomID)
        let plan = try den.plan(.nightLights)
        #expect(plan.isReady && plan.new == nil && plan.title == "Turn On the Floor Lamp Only at Night")
        #expect(plan.lines.map(\.text) == ["Takes the Floor Lamp out of Turn On Lights When Dark"] || plan.lines.count == 1, "\(plan.lines)")
        await den.make(plan)
        #expect(steps(den, Sample.lights) == [Sample.strip] && comingOn(Sample.lamp, den).isEmpty && !den.has(.nightLights))
        await den.undo()
        #expect(den.readings == before && den.has(.nightLights))
        // Dismissed, it stays that way for this light only, and can be brought back.
        den.standard.dismiss(try den.plan(.nightLights))
        #expect(!den.has(.nightLights) && den.read()?.dismissedRows().contains { $0.row == .nightLights } == true)
        den.standard.setLightRole(.nightLight, of: Sample.strip, in: den.roomID)
        #expect(try den.plan(.nightLights).lights.map(\.id) == [Sample.strip])
    }

    /// The last light in it: the automation is turned off with its actions as they are.
    @Test func theLastOneTurnsItsAutomationOff() async throws {
        let den = BedroomBreaksTests.split { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].steps.removeAll { $0.channelID == Sample.strip } } }
        let before = den.readings
        den.standard.setLightRole(.nightLight, of: Sample.lamp, in: den.roomID)
        await den.make(try den.plan(.nightLights))
        #expect(den.home[Sample.lights]?.isEnabled == false && steps(den, Sample.lights) == [Sample.lamp])
        await den.undo()
        #expect(den.readings == before)
    }

    // MARK: Off in the morning (L4 to L6)

    @Test func theVacantOneTurnsItOff() async throws {
        let den = den(), before = den.readings, plan = try den.plan(.oneVacant)
        #expect(plan.title == "Add to Vacant" && plan.new == nil && plan.isAboutLights)
        #expect(plan.lights.first { $0.id == Sample.lamp }?.isIncluded == true)
        #expect(plan.say.contains("The Floor Lamp comes on with Bedtime, and nothing turns it off in the morning."), "\(plan.say)")
        await den.make(plan)
        let vacant = try #require(den.home[Sample.vacant])
        #expect(vacant.draft.steps.contains(.init(channelID: Sample.lamp, on: false)) && vacant.draft.conditions == [Self.day])
        #expect(!den.has(.oneVacant))
        await den.undo()
        #expect(den.readings == before && den.has(.oneVacant))
    }

    @Test func eachLightIsDismissedByItself() async throws {
        // The Ceiling Light too, which Bedtime turns on and the lights' own one doesn't.
        let den = den { drafts in
            for index in drafts.indices where [Sample.lights, Sample.vacant].contains(drafts[index].triggerID) { drafts[index].steps.removeAll { $0.channelID == Sample.ceiling } }
        }
        den.standard.setLightRole(.main, of: Sample.ceiling, in: den.roomID)
        var tweak = StandardTweak()
        tweak.lights[Sample.ceiling] = false
        #expect(Set(try den.plan(.oneVacant).lights.filter(\.isFromScene).map(\.id)) == [Sample.lamp, Sample.ceiling])
        await den.make(try den.plan(.oneVacant, tweak))
        #expect(!den.has(.oneVacant) && den.standard.choices(in: den.roomID).leftAlone == [StandardAsk.vacant.key(Sample.ceiling)])
        await den.undo()
        #expect(den.standard.choices(in: den.roomID).leftAlone.isEmpty)
        // Not Now remembers both, and not the row.
        let plan = try den.plan(.oneVacant)
        den.standard.dismiss(plan)
        #expect(!den.has(.oneVacant) && !den.standard.choices(in: den.roomID).dismissed.contains(.vacant))
        #expect(den.read()?.dismissedRows().contains { $0.row == .oneVacant } == true)
        // A third one is asked about, by itself.
        var all = den.home.automations
        for index in all.indices where all[index].id == Sample.vacant { all[index].draft.steps.removeAll { $0.channelID == Sample.glow } }
        den.home.set(all)
        den.home.scenes[0].steps.append(.init(channelID: Sample.glow, on: true))
        #expect(try den.plan(.oneVacant).lights.filter { $0.isFromScene && $0.isIncluded }.map(\.id) == [Sample.glow])
        den.standard.bringBack(plan)
        #expect(try Set(den.plan(.oneVacant).lights.filter { $0.isFromScene && $0.isIncluded }.map(\.id)) == [Sample.lamp, Sample.ceiling, Sample.glow])
    }

    /// The whole row was dismissed before: a light a scene leaves on is still asked about, and nothing else.
    @Test func aDismissedVacantStillAsksAboutANewLight() async throws {
        let den = den { drafts in
            for index in drafts.indices where drafts[index].triggerID == Sample.vacant { drafts[index].steps.removeAll { $0.channelID == Sample.humidifier } }
        }
        den.standard.change(den.roomID) { $0.dismissed.insert(.vacant) }
        let plan = try den.plan(.oneVacant)
        #expect(plan.isAboutLights && plan.lights.map(\.id) == [Sample.lamp])
        // Added, the rest of the row stays dismissed.
        await den.make(plan)
        #expect(steps(den, Sample.vacant).contains(Sample.lamp) && !steps(den, Sample.vacant).contains(Sample.humidifier))
        #expect(!den.has(.oneVacant) && den.standard.choices(in: den.roomID).dismissed.contains(.vacant))
        await den.undo()
        den.standard.dismiss(try den.plan(.oneVacant))
        #expect(!den.has(.oneVacant) && den.standard.choices(in: den.roomID).dismissed.contains(.vacant))
        let back = try #require(den.read()?.dismissedRows().first { $0.row == .oneVacant })
        den.standard.bringBack(back)
        #expect(try Set(den.plan(.oneVacant).lights.filter(\.isIncluded).map(\.id)) == [Sample.lamp, Sample.humidifier])
    }

    /// One that may turn it off as the room empties: then the row doesn't say that nothing does.
    @Test(arguments: [AutomationDraft.Start.unknown("Something"), .presence(sensorID: "other", detected: false)]) func itDoesntSayWhatItCantKnow(_ start: AutomationDraft.Start) throws {
        let den = den { $0.append(AutomationDraft(triggerID: "off", name: "Off", start: start, steps: [.init(channelID: Sample.lamp, on: false)])) }
        guard let plan = den.read()?.plan(.oneVacant) else { return }
        #expect(plan.say.contains("The Floor Lamp comes on with Bedtime.") && !plan.say.contains { $0.contains("nothing turns it off") }, "\(plan.say)")
    }

    @Test func theMorningSceneCounts() throws {
        // What it turns on is asked about too (L5).
        let den = den()
        den.addScene("up", "Good Morning", [.init(channelID: Sample.glow, on: true)], kind: .wakeUp)
        var all = den.home.automations
        for index in all.indices { all[index].draft.steps.removeAll { $0.channelID == Sample.glow } }
        den.home.set(all)
        let plan = try den.plan(.oneVacant)
        #expect(Set(plan.lights.filter(\.isFromScene).map(\.id)) == [Sample.lamp, Sample.glow])
        #expect(plan.say.contains { $0.hasSuffix("comes on with Good Morning, and nothing turns it off when the room is empty.") }, "\(plan.say)")
        // It doesn't set the night light, which is said (L6).
        #expect(plan.morning == MorningNote(text: "Good Morning doesn’t turn off the Floor Lamp.", sceneID: "up", channelIDs: [Sample.lamp]))
        // One that turns it off: nothing to add, and it isn't left on in the morning.
        den.home.scenes[1].steps.append(.init(channelID: Sample.lamp, on: false))
        let less = try den.plan(.oneVacant)
        #expect(less.morning == nil && !less.say.contains { $0.contains("off in the morning") })
        // One that can't be read says nothing.
        den.home.scenes[1].steps.removeLast()
        den.home.scenes[1].hasUnread = true
        #expect(try den.plan(.oneVacant).morning == nil)
    }

    // MARK: The split in a bedroom (L8 to L12)

    @Test(arguments: [false, true], [false, true]) func itMakesTwoOfOne(_ inDark: Bool, _ tv: Bool) async throws {
        let den = splitDen(door: true, tv: tv) { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].conditions.append(Self.open) } }
        let before = den.readings
        var tweak = StandardTweak()
        tweak.secondaryInDark = inDark
        let plan = try den.plan(.splitLights, tweak)
        #expect(plan.isReady && plan.hours == SuggestionHours(from: Self.time(6, 30), to: Self.time(20)))
        #expect(!plan.notes.contains { $0.contains("no TV") || $0.contains("HomeKit") }, "\(plan.notes)")
        // The others about the same automation wait (L11).
        #expect(!den.has(.darkLights) && !den.has(.lightLevel) && !den.rows.contains { if case .moveLights = $0.row { true } else { false } })
        await den.make(plan)
        let main = try #require(one(.darkLights, den)), secondary = try #require(one(.secondaryLights, den))
        let tvOff: [AutomationDraft.Condition] = tv ? [.television(id: "bedroom-tv", on: false)] : []
        #expect(main.id == Sample.lights && main.draft.steps.map(\.channelID) == [Sample.ceiling] && main.draft.conditions == [Self.day, Self.below, Self.open] + tvOff)
        #expect(Set(secondary.draft.steps.map(\.channelID)) == [Sample.lamp, Sample.strip] && secondary.draft.conditions == [Self.day] + (inDark ? [Self.below] : []) + [Self.open])
        for light in [Sample.lamp, Sample.strip, Sample.ceiling] { #expect(comingOn(light, den).count == 1) }
        // Nothing puts a secondary one back, or gives it a light level (L11).
        for plan in den.rows {
            #expect(plan.row != .splitLights && plan.row != .lightLevel, "\(plan.row)")
            for change in plan.changes where change.id == main.id { #expect(change.draft.steps.map(\.channelID) == [Sample.ceiling], "\(plan.row)") }
            if plan.isOccupied { #expect(!plan.lights.contains { [Sample.lamp, Sample.strip].contains($0.id) }, "\(plan.row)") }
        }
        await den.undo()
        #expect(den.readings == before && den.has(.splitLights))
    }

    @Test func withABreakItMakesFour() async throws {
        let den = splitDen(nap: true), before = den.readings
        let plan = try den.plan(.splitLights)
        #expect(plan.isReady && plan.notes.contains("Both stop for Nap, so there will be 4 automations in HomeKit. This app shows them as two."), "\(plan.notes)")
        await den.make(plan)
        let main = try #require(one(.darkLights, den)), secondary = try #require(one(.secondaryLights, den))
        #expect(main.form == Self.pair && secondary.form == Self.pair)
        #expect(main.draft.conditions.contains(Sample.nap.condition) && secondary.draft.conditions.contains(Sample.nap.condition))
        #expect(den.read()?.breaks().count == 1)
        await den.undo()
        #expect(den.readings == before && den.home[Sample.lights]?.form == Self.pair && den.read()?.breaks().map(\.value) == [Sample.nap])
    }

    @Test(arguments: ["make a scene", "make it", "change its actions", "turn it on"]) func aRefusalLeavesEveryLightWithOne(_ step: String) async throws {
        for nap in [false, true] {
            let den = splitDen(nap: nap), before = den.readings
            den.home.refuses = step
            await den.make(try den.plan(.splitLights))
            #expect(den.readings == before && den.home[Sample.lights]?.form == (nap ? Self.pair : .one))
            for light in [Sample.lamp, Sample.strip, Sample.ceiling] { #expect(comingOn(light, den) == [Sample.lights]) }
        }
        let den = splitDen(nap: true), before = den.readings
        (den.home.refuses, den.home.refusesOn) = ("change its actions", 2)
        await den.make(try den.plan(.splitLights))
        #expect(den.readings == before && den.result?.state != .done)
    }

    @Test func aNightLightIsInNeitherHalf() async throws {
        let den = splitDen()
        den.standard.setLightRole(.nightLight, of: Sample.lamp, in: den.roomID)
        let plan = try den.plan(.splitLights)
        #expect(!plan.lights.contains { $0.id == Sample.lamp } && plan.kept.contains { $0.name == "Floor Lamp" && $0.why.contains("night light") })
        #expect(plan.lines.contains { $0.text == "Takes the Floor Lamp out, since it’s a night light" }, "\(plan.lines)")
        await den.make(plan)
        #expect(comingOn(Sample.lamp, den).isEmpty && one(.darkLights, den)?.draft.steps.map(\.channelID) == [Sample.ceiling] && one(.secondaryLights, den)?.draft.steps.map(\.channelID) == [Sample.strip])
        await den.undo()
        #expect(comingOn(Sample.lamp, den) == [Sample.lights])
    }

    /// Without hours it gets the bedroom's day, for both.
    @Test func withoutHoursBothRunTheDay() async throws {
        let den = splitDen { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].conditions.removeAll(where: \.isHours) } }
        let plan = try den.plan(.splitLights), hours = AutomationDraft.Condition.between(Self.time(6, 30), Self.time(20))
        #expect(plan.new?.conditions.contains(hours) == true && plan.changes[0].draft.conditions.contains(hours))
    }

    @Test func itsRowsHaveTheirNames() async throws {
        let den = splitDen()
        await den.make(try den.plan(.splitLights))
        let room = try #require(den.home.room), known = den.standard.choices(in: den.roomID).standard
        #expect(StandardKind.isSplit(room.automations, in: room.name, known: known))
        let main = try #require(room.automations.first { $0.id == Sample.lights })
        // The card says the hours (F3.29, T6).
        let bullets = AutomationBullets.all(try #require(main.draft), said: [.start, .hours], AutomationVocabulary(room: room))
        #expect(bullets.first == "Only below 20 lux" && !bullets.contains { $0.contains("8:00") }, "\(bullets)")
        #expect(den.isWhole())
    }

    @Test func itsRowsSayTheDoor() async throws {
        let den = splitDen(door: true) { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].conditions.append(Self.open) } }
        await den.make(try den.plan(.splitLights))
        let room = try #require(den.home.room), known = den.standard.choices(in: den.roomID).standard
        for automation in room.automations where [.darkLights, .secondaryLights].contains(StandardKind.of(automation.id, automation.draft, in: room.name, known: known)) {
            let bullets = AutomationBullets.all(try #require(automation.draft), said: .start, AutomationVocabulary(room: room))
            #expect(bullets.contains("Only if the Bedroom Door is open"), "\(bullets)")
        }
    }

    /// From after sunset to the light level, for the main one and for the secondary ones only when asked.
    @Test func aSplitFromAfterSunset() async throws {
        let den = splitDen { drafts in for index in drafts.indices where drafts[index].triggerID == Sample.lights { drafts[index].conditions = [Self.day, .dark(true)] } }
        let before = den.readings
        await den.make(try den.plan(.splitLights))
        #expect(one(.darkLights, den)?.draft.conditions == [Self.day, Self.below] && one(.secondaryLights, den)?.draft.conditions == [Self.day])
        #expect(!den.has(.lightLevel))
        await den.undo()
        #expect(den.readings == before)
    }

    /// Another device's own light doesn't go to the main ones once they're split, and one that's off isn't a split.
    @Test func afterTheSplit() async throws {
        let den = splitDen()
        await den.make(try den.plan(.splitLights))
        for index in den.home.room?.lights.indices ?? 0..<0 where den.home.room?.lights[index].channels[0].id == Sample.glow { den.home.room?.lights[index].roomLightByDefault = false }
        den.home.edit(Sample.occupied) { $0.draft.steps.append(.init(channelID: Sample.glow, on: true)) }
        #expect(!den.rows.contains { if case .moveLights = $0.row { true } else { false } }, "\(den.rows.map(\.row))")
        let secondary = try #require(one(.secondaryLights, den)).id
        let read = try #require(den.read()), light = try #require(read.lights.first { $0.id == Sample.strip })
        let new = StandardRoom.Newcomer(id: Sample.strip, name: "Light Strip", channels: [Sample.strip], light: light)
        #expect(read.bedroomHome(for: new, on: true, read.items)?.item?.id == secondary)
        den.home.edit(secondary) { $0.isEnabled = false }
        // With that off, only Bedtime turns it on: a night light, unless someone says it isn't.
        #expect(night(den).contains(Sample.strip))
        den.standard.setLightRole(.secondary, of: Sample.strip, in: den.roomID)
        let after = try #require(den.read())
        #expect(!after.hasSecondaryOne(after.items) && after.bedroomHome(for: new, on: true, after.items)?.item?.id == Sample.lights)
    }

    // MARK: A shared room, and one without a day (L3)

    @Test func otherRoomsKeepItOutToo() throws {
        let den = try SharedRoomTests.Den(), lamp = SampleLivingRoom.lamp
        den.standard.setUse(SampleLivingRoom.use(.dusk), in: den.roomID)
        #expect(try den.plan(.dusk).lights.contains { $0.id == lamp } && !den.has(.nightLights))
        den.standard.setLightRole(.nightLight, of: lamp, in: den.roomID)
        #expect(try !den.plan(.dusk).lights.contains { $0.id == lamp })
        // Bedtime doesn't turn it on there, so the row doesn't say it comes on at night.
        #expect(try den.plan(.nightLights).title == "Don’t Turn On the Floor Lamp When Someone Comes In")
        // The older rows, before the room has a bedtime.
        var read = try #require(den.read())
        read.usesTemplate = false
        let without = try #require(read.lights(on: true, StandardTweak(), read.items))
        #expect(!without.lights.contains { $0.id == lamp })
        read.choices.lightRoles = [:]
        let with = try #require(read.lights(on: true, StandardTweak(), read.items))
        #expect(with.lights.contains { $0.id == lamp })
    }

    // MARK: Suggest Changes (L3, L11)

    private static let arrive = AutomationDraft(triggerID: "in", name: "Den Arrive", start: .presence(sensorID: SuggestionDen.sensor, detected: true),
                                                conditions: [.between(time(8), time(21))], steps: [.init(channelID: SuggestionDen.purifier, on: true, level: 20)])
    private static let lampsIn = AutomationDraft(triggerID: "lamps", name: "Den Lamps", start: arrive.start, conditions: arrive.conditions, steps: [.init(channelID: SuggestionDen.lamp, on: true)])

    private func facts(_ light: String, _ change: (inout HomeAutomations) -> Void) throws -> SuggestionFacts {
        var empty = SuggestionDen.emptyDen
        empty.steps.append(.init(channelID: light, on: false))
        var home = SuggestionDen.home([empty, Self.arrive, Self.lampsIn].map { SuggestionDen.automation($0) }, scenes: [])
        change(&home)
        return try SuggestionDen.facts(light, home: home)
    }

    @Test func aSuggestionNeverTurnsOneOn() throws {
        let on: [String: Any] = ["kind": "addLight", "automation": "Den Arrive", "power": "on", "level": 40], off: [String: Any] = ["kind": "addLight", "automation": "Empty Den", "power": "off"]
        let night = try facts(SuggestionDen.shelf) { $0.nightLights = [SuggestionDen.shelf] }
        #expect(night.text.contains("night light"))
        let read = try SuggestionReader.read(SuggestionDen.json([off, on]), night)
        #expect(!read.proposals.flatMap(\.changes).flatMap(\.settings).contains { $0.on })
        #expect(read.dropped.contains("Turning Shelf Light on with Den Arrive, which runs when someone comes in. It's a night light."), "\(read.dropped)")
    }

    @Test func aSecondaryLightGoesToItsOwn() throws {
        let on: [String: Any] = ["kind": "addLight", "automation": "Den Arrive", "power": "on", "level": 40]
        for isSecondary in [true, false] {
            let facts = try self.facts(SuggestionDen.shelf) { home in
                for index in home.automations.indices {
                    if home.automations[index].id == "in" { home.automations[index].standard = .lightsOn }
                    if home.automations[index].id == "lamps" { home.automations[index].standard = .secondaryLights }
                }
                if isSecondary { home.secondaryLights = [SuggestionDen.shelf] }
            }
            #expect((facts.isSecondary == true) == isSecondary)
            let read = try SuggestionReader.read(SuggestionDen.json([on]), facts)
            #expect(!isSecondary || !read.proposals.flatMap(\.changes).contains { $0.automationID == "in" }, "\(read.proposals.map(\.changes))")
        }
    }

    /// A card from before the light was a night light.
    @Test func anOlderCardIsRefused() async throws {
        var room = SuggestionDen.room()
        room.id = "night-den"
        let home = WritableHomeStore([SuggestionDen.emptyDen, Self.arrive].map { SuggestionDen.automation($0) }, room: room), kept = SuggestionStore(file: nil)
        let read = try #require(home.homeAutomations()), light = try #require(SuggestionLight.all(in: room, choices: RoomChoices()).first { $0.id == "spot" })
        let history = SuggestionDen.history(on: ["spot": SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
        let use = try #require(SuggestionDen.use("spot", history, now: SuggestionDen.at(6, 0)))
        let plan = SuggestionPlan(changes: [.add(automation: "in", [.init(light: "spot", on: true)])], facts: [.make(light, use: use, in: room, home: read)])
        kept.replace(["spot"], in: room.id, isRoom: true, with: Suggestion.make([plan], records: [:], roomID: room.id, room: "Den", date: .now))
        let id = try #require(kept.suggestions.first).id, shared = StandardSetStore.shared
        shared.setLightRole(.nightLight, of: "spot", in: room.id)
        defer { shared.setLightRole(nil, of: "spot", in: room.id) }
        await kept.make(id, in: home, role: .setup, pauses: { [] }) { _, _ in }
        #expect(home.saves.isEmpty && kept[id]?.outcome?.lines == ["That’s a night light now, so it doesn’t come on when someone comes in."], "\(String(describing: kept[id]?.outcome))")
    }

    @Test func suggestChangesKnowsThem() throws {
        let den = den(), room = try #require(den.home.room), home = try #require(den.home.homeAutomations())
        let locked = home.locking(in: room, den.standard.choices(in: den.roomID), bedtimes: den.bedtimes)
        #expect(locked.nightLights == [Sample.lamp] && locked.secondaryLights.isEmpty)
        // Without the bedtimes, only what someone chose.
        #expect(home.locking(in: room, den.standard.choices(in: den.roomID), bedtimes: nil).nightLights.isEmpty)
        for (id, isNight) in [(Sample.lamp, true), (Sample.strip, false)] {
            let light = try #require(den.read()?.lights.first { $0.id == id })
            let history = SuggestionDen.history(on: [id: SuggestionDen.recorded], occupied: [], recorded: SuggestionDen.recorded)
            let use = try #require(SuggestionDen.use(id, history, now: SuggestionDen.at(6, 0)))
            #expect((SuggestionFacts.make(light, use: use, in: room, home: locked).isNightLight == true) == isNight)
        }
    }
}
