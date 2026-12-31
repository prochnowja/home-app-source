import CloudKit
import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// F3.38 - Room Template Editor (E6 to E13), against made-up homes only.
@MainActor
struct RoomTemplateTests {
    typealias Bedroom = SampleBedroom
    typealias Shared = SampleLivingRoom
    typealias Interior = SampleMotionRoom
    typealias Step = AutomationDraft.Step

    nonisolated private static func at(_ second: Double) -> Date { Date(timeIntervalSince1970: 1_770_000_000 + second) }

    /// A room of the other tests, read with a template.
    @MainActor final class Den {
        let home: WritableHomeStore
        let standard: StandardSetStore
        let suggestions = SuggestionStore(file: nil)
        private let base: () -> StandardRoom?
        var templates = RoomTemplates()
        /// Added to the room as it's read.
        var change: (inout StandardRoom) -> Void = { _ in }

        init(_ home: WritableHomeStore, _ standard: StandardSetStore, _ base: @escaping () -> StandardRoom?) { (self.home, self.standard, self.base) = (home, standard, base) }

        static func bedroom(_ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
            let den = BedroomTemplateTests.Den(change)
            return Den(den.home, den.standard) { den.read() }
        }
        static func shared(shades: [String] = [], _ change: (inout [AutomationDraft]) -> Void = { _ in }) throws -> Den {
            let den = try SharedRoomTests.Den(shades: shades, change)
            den.sun = Shared.sun
            return Den(den.home, den.standard) { den.read() }
        }
        /// With a plug that's shown as one, not as a light (F62).
        static func interior(_ state: Interior.State = .matchShared, _ change: (inout [AutomationDraft]) -> Void = { _ in }) -> Den {
            let den = InteriorTemplateTests.Den(state, room: { room in
                for index in room.air.indices where room.air[index].kind == .outlet { room.air[index].channels[0].lightByDefault = false }
            }, change)
            return Den(den.home, den.standard) { den.read() }
        }
        /// A Terrace with one light and no sensor.
        static func outside(_ drafts: AutomationDraft..., bedtimes: [LockBedtime] = [LockBedtime(id: "bedroom", name: "Bedroom", time: TimeOfDay(hour: 21, minute: 30))]) -> Den {
            let room = RoomSnapshot(id: "terrace", name: "Terrace", sensors: [], scenes: [], lights: [SampleStandardSet.device("string", "String Lights", .light, level: 50)], air: [], media: [])
            let home = WritableHomeStore(drafts.map { SuggestionDen.automation($0) }, room: room), standard = StandardSetStore(file: nil)
            return Den(home, standard) {
                guard let room = home.room, let now = home.homeAutomations() else { return nil }
                var read = StandardRoom(room: room, home: now, lights: SuggestionLight.all(in: room, choices: RoomChoices()), vocabulary: AutomationVocabulary(room: room), choices: standard.choices(in: room.id))
                (read.lockBedtimes, read.isOnlyLocks, read.isOutside) = (bedtimes, true, true)
                return read
            }
        }

        var roomID: String { home.room?.id ?? "" }
        func read() -> StandardRoom? {
            guard var read = base() else { return nil }
            read.templates = templates
            change(&read)
            return read
        }
        var page: TemplatePage { read()?.page ?? .home }
        func set(_ rule: TemplateRule, _ value: TemplateValue, _ new: Int?) { templates.set(page, rule, value, to: new, at: at(0)) }
        func set(_ rule: TemplateRule, isOn: Bool) { templates.set(page, rule, isOn: isOn, at: at(0)) }

        var plans: [StandardPlan] { read()?.rows() ?? [] }
        var dismissed: [StandardPlan] { read()?.dismissedRows() ?? [] }
        func has(_ row: StandardRow) -> Bool { plans.contains { $0.row == row } }
        func plan(_ row: StandardRow, _ tweak: StandardTweak = StandardTweak()) throws -> StandardPlan { try #require(read()?.plan(row, tweak), "\(plans.map(\.row))") }
        func make(_ plan: StandardPlan) async { await standard.make(plan, in: home, role: .setup, suggestions: suggestions, read: read, record: { _, _ in }) }
        func undo() async {
            guard let id = standard.results[roomID]?.last(where: { $0.undo != nil })?.id else { Issue.record("nothing to undo"); return }
            await standard.undo(id, of: roomID, in: home, role: .setup, suggestions: suggestions, read: read) { _, _ in }
        }
        /// Every step a waiting row would add or change to.
        var steps: [Step] { plans.flatMap { ($0.new?.steps ?? []) + $0.changes.flatMap(\.draft.steps) } }
        /// Those that no automation has yet.
        var newSteps: [Step] {
            let have = Dictionary(uniqueKeysWithValues: (read()?.items ?? []).map { ($0.id, $0.draft.steps) })
            // But for the wake-up, which has rules of its own.
            return plans.filter { $0.row != .goodMorning }.flatMap { plan in (plan.new?.steps ?? []) + plan.changes.flatMap { change in change.draft.steps.filter { have[change.id]?.contains($0) != true } } }
        }
        /// The plans that say something about one of these.
        func about(_ id: String) -> [StandardPlan] {
            plans.filter { plan in plan.lights.contains { $0.id == id } || plan.new?.steps.contains { $0.channelID == id } == true }
        }
        var readings: [String: SuggestionReading] { Dictionary(uniqueKeysWithValues: home.automations.map { ($0.id, SuggestionReading($0)) }) }
    }

    private static func all() throws -> [(String, Den)] {
        [("bedroom", .bedroom()), ("bare bedroom", .bedroom { $0 = $0.filter { $0.triggerID == Bedroom.night } }), ("shared", try .shared(shades: ["shade"])), ("bare shared", try .shared(shades: ["shade"]) { $0 = [] }),
         ("interior", .interior()), ("motion", .interior(.match)), ("outside", .outside())]
    }

    // MARK: Defaults (E7)

    @Test func nothingEditedIsTodaysRows() throws {
        for (name, den) in try Self.all() {
            let today = den.plans, dismissed = den.dismissed
            // Changed and put back, which keeps when.
            for page in TemplatePage.allCases {
                for part in page.parts {
                    for rule in page.rules(in: part) + page.types(in: part) {
                        den.templates.set(page, rule, isOn: page.starts(with: rule) != true, at: Self.at(1))
                        for value in rule.values(on: page) { den.templates.set(page, rule, value, to: 15, at: Self.at(1)) }
                    }
                }
                #expect(den.templates.isEdited(page))
                den.templates.reset(page, at: Self.at(2))
                #expect(!den.templates.isEdited(page))
            }
            #expect(den.templates.isUnedited && !den.templates.entries.isEmpty)
            #expect(den.plans == today && den.dismissed == dismissed, "\(name)")
        }
    }

    @Test func theDefaultsAreTheConstants() {
        #expect(TemplateRule.mainLights.usual(.level, on: .bedroom) == BedroomTemplate.mainLevel && TemplateRule.accentLights.usual(.level, on: .interior) == BedroomTemplate.accentLevel)
        #expect(TemplateRule.mainLights.usual(.level, on: .common) == 0 && TemplateRule.accentLights.usual(.level, on: .common) == 0)
        #expect(Double(TemplateRule.mainLights.usual(.lux, on: .bedroom)) == BedroomTemplate.lux && StandardRoom.usualLux == BedroomTemplate.lux)
        #expect(TemplateRule.purifiers.usual(.speed, on: .bedroom) == StandardRoom.quietSpeed && TemplateRule.motionOnly.usual(.gap, on: .interior) == RoomDayUse.Rule.motionGap)
        #expect(TemplateRule.mainEnd.usual(.end, on: .common) == StandardRoom.mainEnd.minutes)
        // Each default can be chosen again, and each rule is on a page once.
        for page in TemplatePage.allCases {
            let rules = page.parts.flatMap { page.rules(in: $0) + page.types(in: $0) }
            #expect(Set(rules).count == rules.count)
            for rule in rules {
                for value in rule.values(on: page) {
                    let usual = rule.usual(value, on: page)
                    #expect(value.options.contains(usual) || value.range?.contains(usual) == true || value == .level && usual == 0)
                    #expect(!rule.text(value, usual).isEmpty)
                }
            }
        }
    }

    @Test func eachRoomGoesByItsOwnTemplate() throws {
        #expect(Den.bedroom().page == .bedroom && Den.interior().page == .interior && Den.outside().page == .outside)
        let shared = try Den.shared()
        #expect(shared.page == (shared.read()?.isInterior == true ? .interior : .common))
        // Another template's values change nothing here.
        let den = Den.bedroom(), today = den.plans
        den.templates.set(.interior, .mainLights, .level, to: 35, at: Self.at(0))
        den.templates.set(.common, .fansOn, isOn: true, at: Self.at(0))
        #expect(den.plans == today)
    }

    // MARK: Values (E7)

    @Test func matchTheTemplateGoesByTheEditedLevel() throws {
        let den = Den.interior(), today = try den.plan(.matchTemplate)
        den.set(.mainLights, .level, 85)
        let edited = try den.plan(.matchTemplate), id = BedroomTemplate.Difference.level.id(Interior.reading)
        #expect(today.lights.first { $0.id == id }?.level == BedroomTemplate.mainLevel)
        #expect(edited.lights.first { $0.id == id }?.level == 85)
        // What was left alone on purpose still isn't asked about.
        den.standard.dismiss(edited)
        #expect(!den.has(.matchTemplate))
    }

    @Test func aRoomAtTheEditedValuesMatches() {
        let den = Den.interior()
        #expect(den.read()?.look?.matches == false)
        // What the sample has: the main at 100, the shelf at 30 and at 20 at dusk, below 30 lux.
        den.home.edit(Interior.sunset) { $0.draft.steps[0].level = 30 }
        den.set(.mainLights, .level, 100)
        den.set(.accentLights, .level, 30)
        den.set(.mainLights, .lux, 30)
        #expect(!den.has(.matchTemplate))
        #expect(den.read()?.look?.matches == true)
    }

    @Test func theLuxOfANewRow() throws {
        let den = try Den.shared { $0 = [] }
        den.set(.mainLights, .lux, 45)
        let limits = den.plans.compactMap(\.new).flatMap(\.conditions).compactMap { if case .reading(_, _, let lux, _) = $0 { lux } else { nil } }
        #expect(!limits.isEmpty && Set(limits) == [45])
    }

    @Test func thePurifiersSpeed() throws {
        let den = Den.bedroom { $0 = $0.filter { $0.triggerID == Bedroom.night } }
        #expect(den.newSteps.contains { $0.channelID == Bedroom.purifier && $0.level == StandardRoom.quietSpeed })
        den.set(.purifiers, .speed, 60)
        #expect(den.newSteps.contains { $0.channelID == Bedroom.purifier && $0.level == 60 })
        #expect(!den.newSteps.contains { $0.channelID == Bedroom.purifier && $0.level == StandardRoom.quietSpeed })
    }

    @Test func aPurifierGoesOffInsteadOfToAuto() {
        let den = Den.bedroom(), sets = { den.newSteps.filter { $0.channelID == Bedroom.purifier && $0.mode == .auto } }
        den.set(.purifiersAuto, .auto, 0)
        #expect(sets().isEmpty)
    }

    @Test func whenTheShadesClose() throws {
        let den = try Den.shared(shades: ["shade"])
        #expect(try den.plan(.closeShade).new?.start == .sun(.sunset, offsetMinutes: 0))
        den.set(.shades, .shut, 20 * 60)
        #expect(try den.plan(.closeShade).new?.start == .time(TimeOfDay(hour: 20, minute: 0)))
        // Back at sunset on the row itself.
        #expect(try den.plan(.closeShade, StandardTweak(isAtSunset: true)).new?.start == .sun(.sunset, offsetMinutes: 0))
    }

    // MARK: Removed rules (E9)

    @Test func aRemovedRuleSuggestsNothingAndComesBack() throws {
        let den = try Den.shared(shades: ["shade"]), today = den.plans, before = den.readings
        #expect(den.has(.closeShade))
        den.set(.shades, isOn: false)
        #expect(!den.has(.closeShade) && !den.dismissed.contains { $0.row == .closeShade })
        #expect(den.readings == before)
        den.set(.shades, isOn: true)
        #expect(den.plans == today)
    }

    @Test func withoutMainLightsNoRowTurnsThemOn() throws {
        for (name, den) in try Self.all() where den.page != .outside {
            den.set(.mainLights, isOn: false)
            den.set(.accentLights, isOn: false)
            guard let read = den.read() else { continue }
            let channels = Set(read.lights.flatMap(\.channelIDs)), known = Set(read.items.flatMap(\.draft.steps).filter { $0.turnsOn == true }.map(\.channelID))
            // One that's on by itself already may be moved or split, never one that wasn't.
            #expect(!den.steps.contains { $0.turnsOn == true && channels.contains($0.channelID) && !known.contains($0.channelID) }, "\(name)")
            #expect(!den.has(.darkLights) && !den.has(.matchTemplate), "\(name)")
        }
    }

    @Test func aRemovedPurifierRule() {
        let den = Den.bedroom()
        den.set(.purifiers, isOn: false)
        #expect(!den.has(.quietPurifier))
        #expect(!den.newSteps.contains { $0.channelID == Bedroom.purifier && $0.level == StandardRoom.quietSpeed })
        den.set(.purifiersAuto, isOn: false)
        #expect(!den.newSteps.contains { $0.channelID == Bedroom.purifier && $0.mode == .auto })
    }

    @Test func lockRulesAreTheWholeHomes() throws {
        let den = LockUpTests.Den(), night = StandardRow.lockUp(.lockNight), leaving = StandardRow.lockUp(.lockLeaving)
        #expect(den.rows == [night, leaving])
        var read = try #require(den.read())
        read.templates.set(.home, .lockNight, isOn: false, at: Self.at(0))
        #expect(read.rows().map(\.row) == [leaving] && !read.dismissedRows().contains { $0.row == night })
        read.templates.set(.home, .lockNight, isOn: true, at: Self.at(1))
        #expect(read.rows().map(\.row) == [night, leaving])
    }

    // MARK: Device types (E8)

    @Test func anAddedFanGoesIntoTheOccupiedOne() async throws {
        // Without the lights, which would be split from it first.
        let den = Den.bedroom { drafts in
            for index in drafts.indices where drafts[index].triggerID == Bedroom.occupied { drafts[index].steps.removeAll { $0.channelID != Bedroom.purifier } }
        }
        #expect(den.about(Bedroom.fan).allSatisfy { !$0.row.isTypes })
        den.set(.fansOn, isOn: true)
        let before = den.readings
        let plan = try #require(den.plans.first { plan in plan.lights.contains { $0.id == Bedroom.fan && $0.part == .occupied } }, "\(den.plans.map(\.row))")
        #expect(plan.lights.first { $0.id == Bedroom.fan }?.isIncluded == true)
        #expect(den.plans.count { $0.lights.contains { $0.id == Bedroom.fan && $0.part == .occupied } } == 1)
        await den.make(plan)
        // Asked once, and Undo puts everything back.
        #expect(!den.plans.contains { $0.lights.contains { $0.id == Bedroom.fan && $0.part == .occupied } })
        await den.undo()
        #expect(den.readings == before)
    }

    @Test func aRoomWithoutOneHasNoRow() {
        let den = Den.bedroom(), today = den.plans
        // The Bedroom has no plug.
        den.set(.plugsOn, isOn: true)
        den.set(.plugsSunset, isOn: true)
        den.set(.plugsOff, isOn: true)
        #expect(den.plans == today)
    }

    @Test func aPlugStartsSwitchedOff() throws {
        let den = Den.interior()
        den.set(.plugsOn, isOn: true)
        let plans = den.plans.filter { $0.lights.contains { $0.id == "den-plug" && $0.part == .occupied } }
        let plan = try #require(plans.first, "\(den.plans.map(\.row))")
        #expect(plans.count == 1 && plan.lights.first { $0.id == "den-plug" }?.isIncluded == false)
        #expect(!den.steps.contains { $0.channelID == "den-plug" })
        // Chosen on the row.
        let chosen = try den.plan(plan.row, StandardTweak(lights: ["den-plug": true]))
        let steps: [Step] = (chosen.new?.steps ?? []) + chosen.changes.flatMap(\.draft.steps)
        #expect(steps.contains { $0.channelID == "den-plug" && $0.on == true })
    }

    @Test func dismissedByDevice() throws {
        let den = Den.interior()
        den.set(.plugsOn, isOn: true)
        let row = StandardRow.types(.occupied)
        den.standard.dismiss(try den.plan(row))
        #expect(!den.has(row) && den.dismissed.contains { $0.row == row })
        den.standard.change(den.roomID) { $0.leftAlone = [] }
        #expect(den.has(row))
    }

    /// The lights at dusk would never be asked about once the plug had made the part's automation.
    @Test func theLightsAtDuskComeFirst() throws {
        let den = Den.interior { $0.removeAll { $0.triggerID == Interior.sunset } }
        #expect(den.has(.dusk))
        den.set(.plugsSunset, isOn: true)
        #expect(try !den.has(.types(.sunset)) && den.plan(.dusk).lights.contains { $0.id == "den-plug" && !$0.isIncluded })
        // Not read yet.
        den.change = { $0.use = nil }
        #expect(!den.has(.types(.sunset)))
    }

    @Test func aPlugInTheAccentLightsScene() throws {
        let den = Den.interior { $0.removeAll { $0.triggerID == Interior.sunset } }, today = try den.plan(.dusk)
        #expect(today.share != nil && today.say.contains { $0.contains("same scene") })
        den.set(.plugsSunset, isOn: true)
        #expect(try den.plan(.dusk).share == today.share)
        let chosen = try den.plan(.dusk, StandardTweak(lights: ["den-plug": true]))
        #expect(chosen.share == nil && !chosen.say.contains { $0.contains("same scene") })
        #expect(chosen.new?.steps == (today.new?.steps ?? []) + [Step(channelID: "den-plug", on: true)])
    }

    /// One made by hand takes them, and a locked one isn't gone around with another.
    @Test func oneMadeByHandIsThePartsOwn() throws {
        let den = Den.interior { drafts in
            for index in drafts.indices where drafts[index].triggerID == Interior.sunset { (drafts[index].name, drafts[index].sceneName) = ("Den Evening", "Den Evening") }
        }
        den.set(.plugsSunset, isOn: true)
        #expect(!den.plans.contains { $0.row.isTypes && $0.new != nil })
        den.standard.change(den.roomID) { $0.locks[Interior.sunset] = true }
        #expect(!den.has(.types(.sunset)))

        let air = Den.interior { $0.append(AutomationDraft(triggerID: "air", name: "Den Air", start: .presence(sensorID: Interior.occupancy, detected: true), steps: [.init(channelID: "den-fan", on: true, level: 25)])) }
        air.set(.plugsOn, isOn: true)
        #expect(!air.plans.contains { $0.row.isTypes && $0.new != nil })
        air.standard.change(air.roomID) { $0.locks["air"] = true }
        #expect(!air.has(.types(.occupied)))
    }

    @Test func aFanDismissedWithAddVacantStaysAway() throws {
        let den = Den.interior { $0.removeAll { $0.triggerID == Interior.vacant } }
        den.set(.fansOff, isOn: true)
        let plan = try den.plan(.oneVacant)
        #expect(plan.lights.contains { $0.id == "den-fan" && $0.isIncluded } && !den.has(.types(.vacant)))
        den.standard.dismiss(plan)
        #expect(!den.has(.oneVacant) && !den.has(.types(.vacant)))
    }

    @Test func aRemovedDuskRuleSaysNothingOfIt() throws {
        let den = Den.interior(), atDusk = BedroomTemplate.Difference.dusk.id("")
        #expect(try den.plan(.matchTemplate).lights.contains { $0.id.hasPrefix(atDusk) })
        den.set(.dusk, isOn: false)
        #expect(!den.plans.contains { plan in plan.row == .oneScene || plan.lights.contains { $0.id.hasPrefix(atDusk) } || plan.changes.contains { $0.id == Interior.sunset } })
    }

    @Test func neverASecondOneForAPart() throws {
        for (name, den) in try Self.all() {
            for part in den.page.parts { for rule in den.page.types(in: part) { den.set(rule, isOn: true) } }
            let kinds = den.plans.compactMap { plan in plan.new == nil ? nil : plan.row.setsUp ?? plan.typeKind }
            #expect(Set(kinds).count == kinds.count, "\(name): \(kinds)")
            let have = Set(den.read()?.items.compactMap(\.kind) ?? [])
            #expect(!den.plans.contains { plan in plan.row.isTypes && plan.new != nil && plan.typeKind.map(have.contains) == true }, "\(name)")
        }
    }

    @Test func oneThatCantTakeThemIsLeftAlone() throws {
        for state in ["off", "unread", "locked"] {
            let den = Den.bedroom()
            den.set(.fansOn, isOn: true)
            den.home.set(den.home.automations.map { automation in
                guard automation.id == Bedroom.occupied else { return automation }
                var automation = automation
                if state == "off" { automation.isEnabled = false }
                if state == "unread" { automation.draft.start = .unknown(AutomationMapping.unseenStart) }
                return automation
            })
            if state == "locked" { den.standard.change(den.roomID) { $0.locks[Bedroom.occupied] = true } }
            #expect(!den.plans.contains { $0.row.isTypes && $0.changes.contains { $0.id == Bedroom.occupied } }, "\(state)")
        }
    }

    // MARK: Outside (E8)

    @Test func outsideHasNothingUntilItsAdded() async throws {
        let den = Den.outside()
        #expect(den.plans.isEmpty)
        den.set(.lightsSunset, isOn: true)
        den.set(.lightsBedtime, isOn: true)
        #expect(den.plans.map(\.row) == [.types(.sunset), .types(.bedtime)])
        let sunset = try den.plan(.types(.sunset)), night = try den.plan(.types(.bedtime))
        #expect(sunset.new?.start == .sun(.sunset, offsetMinutes: 0) && sunset.new?.conditions.isEmpty == true && sunset.new?.steps.first?.turnsOn == true)
        // By the bedtime the locks go by.
        #expect(night.new?.start == .time(TimeOfDay(hour: 21, minute: 30)) && night.new?.steps.first?.on == false)
        let before = den.readings
        await den.make(sunset)
        #expect(!den.has(.types(.sunset)) && den.has(.types(.bedtime)))
        await den.undo()
        #expect(den.readings == before)
    }

    @Test func whichRoomsAreOutside() {
        func room(_ name: String) -> RoomSnapshot { RoomSnapshot(id: name, name: name, sensors: [], scenes: [], lights: [SampleStandardSet.device("l", "Light", .light, level: 50)], air: [], media: []) }
        var templates = RoomTemplates()
        #expect(StandardRoom.isOutside(room("Terrace")) && !StandardRoom.isOutside(room("Hall")))
        #expect(!StandardRoom.hasOutsideTypes(room("Terrace"), templates))
        templates.set(.outside, .lightsSunset, isOn: true, at: Self.at(0))
        #expect(StandardRoom.hasOutsideTypes(room("Terrace"), templates) && !StandardRoom.hasOutsideTypes(room("Hall"), templates))
    }

    // MARK: Keeping it (E11)

    @Test func twoDevicesChangesComeTogether() {
        var pad = RoomTemplates(), phone = RoomTemplates()
        pad.set(.bedroom, .mainLights, .level, to: 60, at: Self.at(10))
        pad.set(.bedroom, .shades, isOn: false, at: Self.at(10))
        phone.set(.bedroom, .mainLights, .level, to: 50, at: Self.at(20))
        phone.set(.common, .fansOn, isOn: true, at: Self.at(5))
        let both = pad.merged(with: phone)
        #expect(both == phone.merged(with: pad))
        #expect(both.value(.bedroom, .mainLights, .level) == 50 && !both.has(.bedroom, .shades) && both.has(.common, .fansOn))
        // A later reset wins over the change it's of.
        var reset = both
        reset.reset(.bedroom, at: Self.at(30))
        #expect(reset.merged(with: pad).value(.bedroom, .mainLights, .level) == BedroomTemplate.mainLevel && pad.merged(with: reset).has(.bedroom, .shades))
        // Nor does a clock that's behind lose a change.
        var late = both
        late.set(.bedroom, .mainLights, .level, to: 40, at: Self.at(1))
        #expect(late.merged(with: both).value(.bedroom, .mainLights, .level) == 40)
    }

    @Test func aNewerVersionIsLeftAsItIs() throws {
        let newer = Data(#"{"version":\#(RoomTemplates.current + 1),"entries":{}}"#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RoomTemplates.self, from: newer) }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "templates.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try newer.write(to: file)
        let store = RoomTemplateStore(file: file)
        #expect(store.now.isUnedited)
        store.set(.bedroom, .mainLights, .level, to: 55)
        #expect(try Data(contentsOf: file) == newer)
    }

    @Test func theFileComesBack() {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "templates.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let store = RoomTemplateStore(file: file)
        var changes = 0
        store.changed = { changes += 1 }
        store.set(.interior, .motionOnly, .gap, to: 25)
        store.set(.interior, .motionOnly, .gap, to: 25)
        #expect(changes == 1 && RoomTemplateStore(file: file).now == store.now)
        // What came from another device isn't sent back.
        var other = RoomTemplates()
        other.set(.interior, .purifiers, isOn: false, at: .now)
        store.take(other)
        #expect(changes == 1 && !store.now.has(.interior, .purifiers) && store.now.value(.interior, .motionOnly, .gap) == 25)
        #expect(RoomTemplateStore(file: file).now == store.now)
    }

    @Test func sharedOnceICloudHasAnswered() async throws {
        let container = HomeData.container(inMemory: true), store = await Task.detached { UsageStore(modelContainer: container) }.value
        var mine = RoomTemplates(), theirs = RoomTemplates()
        mine.set(.bedroom, .mainLights, .level, to: 60, at: Self.at(10))
        theirs.set(.common, .shades, isOn: false, at: Self.at(5))
        #expect(try await store.settleTemplates(mine) == nil)
        try await store.askedForShared()
        let first = try #require(try await store.settleTemplates(mine))
        #expect(first.all == mine && first.isNew)
        #expect(await store.pending().saves.contains(UsageStore.templatesName))
        #expect(try await store.settleTemplates(mine)?.isNew == false)
        // Another device's: both stay, and what it didn't have is sent.
        try await store.mergeShared(.init(name: UsageStore.templatesName, payload: try UsagePayload.encode(theirs), systemFields: Data([1])))
        #expect(await store.templates() == mine.merged(with: theirs))
        #expect(await store.pending().saves.contains(UsageStore.templatesName))
        // A newer version's record isn't written over.
        let newer = try UsagePayload.encode(["version": RoomTemplates.current + 1])
        try await store.mergeShared(.init(name: UsageStore.templatesName, payload: newer, systemFields: Data([2])))
        #expect(try await store.settleTemplates(mine) == nil)
        #expect(await store.payload(UsageStore.templatesName) == newer)
    }

    @Test func nothingInItNamesTheHome() throws {
        var templates = RoomTemplates()
        for page in TemplatePage.allCases { for part in page.parts { for rule in page.rules(in: part) { templates.set(page, rule, isOn: false, at: Self.at(0)) } } }
        for key in templates.entries.keys {
            let parts = key.split(separator: "/").map(String.init)
            #expect(parts.count == 3 && TemplatePage(rawValue: parts[0]) != nil && TemplateRule(rawValue: parts[1]) != nil && parts[2] == "on")
        }
    }
}

private extension StandardRow {
    var isTypes: Bool { if case .types = self { true } else { false } }
}
