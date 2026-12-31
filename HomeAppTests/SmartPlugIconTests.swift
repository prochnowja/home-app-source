import Foundation
import Testing
import UIKit
@testable import HomeApp

/// 37 - Smart Plug Icons: a plain outlet takes a chosen icon, from one set it shares with a device
/// shown as a Switch.
@MainActor
struct SmartPlugIconTests {
    private func plug(_ id: String, kind: Device.Kind = .outlet) -> Device {
        Device(id: id, name: id.capitalized, kind: kind, reachable: true, unreachableSince: nil,
               channels: [Channel(id: "\(id).c", name: id.capitalized, isOn: true, level: nil, canBeFan: true, lightByDefault: false)],
               roomLightByDefault: false)
    }

    private func fixture(_ id: String, kind: RoomFixture.Kind = .outlet) -> RoomFixture {
        RoomFixture(id: "\(id).c", name: id.capitalized, kind: kind, reachable: true, state: 1, target: 1, writable: true)
    }

    /// Two plugs HomeKit lists as outlets, and one it lists as a switch.
    private func room() -> RoomSnapshot {
        RoomSnapshot(id: "room", name: "Room", sensors: [], scenes: [],
                     lights: [plug("gym"), plug("shelf"), plug("fountain", kind: .light)], air: [], media: [],
                     fixtures: [fixture("gym"), fixture("shelf"), fixture("fountain")])
    }

    private func context(_ room: RoomSnapshot, _ choices: RoomChoices = RoomChoices()) -> DeviceRoomContext {
        DeviceRoomContext(room: room, choices: choices, write: { _ in }, setEnabled: { _, _ in }, setShownAs: { _, _ in },
                          setRelay: { _, _ in })
    }

    private func vocabulary(_ room: RoomSnapshot, _ choices: RoomChoices = RoomChoices(), saved: SavedState = SavedState())
        -> AutomationVocabulary {
        AutomationVocabulary(room: room, shownAs: RoomArrangement.plugs(in: room, choices: choices, saved: saved))
    }

    private func slide(_ fixture: RoomFixture) -> SlidePopover {
        SlidePopover(fixture: fixture, writer: SlideWriter()) { _ in true }
    }

    // MARK: A1, A2, A5

    /// The picker stores through the row the popover finds; the card, the slide and the step all
    /// draw it, for a plug HomeKit lists as a switch too.
    @Test(arguments: ["gym", "fountain"])
    func aChosenIconShowsOnTheCardTheSlideAndTheStep(_ id: String) throws {
        let icons = LightIcons.shared
        let room = room(), outlet = fixture(id), other = fixture("shelf")
        let picker = LightIconPicker(device: context(room).device(service: outlet.id, name: outlet.name), plainOutlet: true) {}
        defer { icons.set(nil, for: picker.shown) }
        #expect(picker.shown.kind == .outlet && picker.shown.systemImage == Device.outletSymbol)
        #expect(slide(outlet).choosesIcon)

        icons.set("figure.run.treadmill", for: picker.shown)
        let step = try #require(vocabulary(room).target(outlet.id))
        #expect(outlet.symbol == "figure.run.treadmill")
        #expect(slide(outlet).symbol == "figure.run.treadmill")
        #expect(AutomationLabels.symbol(step) == "figure.run.treadmill")
        #expect(other.symbol == Device.outletSymbol, "other plugs are unchanged")

        icons.set(nil, for: picker.shown)
        #expect(outlet.symbol == Device.outletSymbol && slide(outlet).symbol == Device.outletSymbol)
        #expect(AutomationLabels.symbol(step) == Device.outletSymbol)
    }

    /// A HomeKit switch counted as one of the room's lights is a light: its set and its steps' icon.
    @Test func aSwitchAddedToTheRoomsLightsKeepsTheLightsIcons() throws {
        let room = room()
        var saved = SavedState()
        saved.includedLightIDs = ["fountain"]
        let step = try #require(vocabulary(room, saved: saved).target("fountain.c"))
        #expect(step.shownAs == nil && AutomationLabels.symbol(step) == "lightbulb.fill")
    }

    // MARK: A3

    @Test func everyPlugIconIsInTheSDKAndHasAName() {
        #expect(LightIcons.plugGroups.map(\.title)
                == ["Plugs", "Exercise", "Kitchen and Laundry", "Lights", "Around the House", "Holiday"])
        #expect(Set(LightIcons.plugOptions).count == LightIcons.plugOptions.count)
        #expect(Set(LightIcons.plugOptions.map(LightIcons.label)).count == LightIcons.plugOptions.count, "names repeat")
        for symbol in LightIcons.plugOptions {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol) isn't in the SDK")
            #expect(LightIcons.label(symbol) != symbol, "\(symbol) has no VoiceOver name")
        }
    }

    // MARK: A4

    @Test(arguments: ["gym", "fountain"])
    func aChoiceSurvivesShowAs(_ id: String) throws {
        let icons = LightIcons(defaults: nil)
        let room = room(), channelID = "\(id).c"
        let outlet = LightIconPicker(device: context(room).device(service: channelID, name: id), plainOutlet: true) {}.shown
        icons.set("tree.fill", for: outlet)

        let asSwitch = RoomChoices(switchChannelIDs: [channelID])
        let switched = try #require(RoomArrangement.arrange(room, asSwitch).switches.first)
        #expect(icons.symbol(for: switched) == "tree.fill")
        #expect(vocabulary(room, asSwitch).target(channelID)?.shownAs == .powerSwitch)

        icons.set("togglepower", for: switched)
        #expect(icons.symbol(outlet: channelID) == "togglepower")
    }

    /// Every icon a Switch could have before 37 still shows.
    @Test func earlierSwitchChoicesStillShow() {
        let icons = LightIcons(defaults: nil)
        let device = plug("gym", kind: .powerSwitch)
        for symbol in ["lightswitch.on.fill", "lightswitch.on", "switch.2", "switch.programmable.fill", "togglepower", "power",
                       "powerplug.fill", "poweroutlet.type.b.fill", "poweroutlet.strip.fill"] {
            icons.set(symbol, for: device)
            #expect(icons.chosen(for: device) == symbol)
        }
    }

    // MARK: A6

    @Test func onlyPlugsTakeThePlugIcons() {
        #expect(!slide(fixture("door", kind: .garageDoor)).choosesIcon)
        #expect(!slide(fixture("door", kind: .lock)).choosesIcon)
        #expect(LightIcons.options(for: .outlet) == LightIcons.plugOptions)
        #expect(LightIcons.options(for: .light) == LightIcons.options)
        #expect(LightIcons.options(for: .fan) == LightIcons.fanOptions)
        #expect(LightIcons.options(for: .purifier) == LightIcons.purifierOptions)
        #expect(LightIcons.options(for: .humidifier) == LightIcons.humidifierOptions)
        for kind in [Device.Kind.light, .fan, .purifier, .humidifier] { #expect(LightIcons.groups(for: kind).isEmpty) }
        #expect(!LightIcons.canChoose(.television) && !LightIcons.canChoose(.speaker))
    }
}
