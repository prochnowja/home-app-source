import Foundation
import Testing
import UIKit
@testable import HomeApp

/// 12d - Light controls (option A): sticky stops, a group keeping its members' relative levels,
/// and each light's chosen icon.
@MainActor
struct LightControlsTests {
    // MARK: Sticky stops

    @Test(arguments: [(47.0, 50), (53.0, 50), (50.0, 50), (97.5, 100), (8.0, 10), (13.0, 10)])
    func withinThreeOfAStopSnapsToIt(raw: Double, level: Int) {
        #expect(LightLevels.snap(raw) == level)
    }

    @Test(arguments: [(46.0, 46), (54.0, 54), (35.0, 35), (63.4, 63), (6.6, 7)])
    func outsideAStopIsTheNearestPercent(raw: Double, level: Int) {
        #expect(LightLevels.snap(raw) == level)
    }

    @Test func neverBelowOnePercentOrAboveOneHundred() {
        #expect(LightLevels.snap(-20) == 1)
        #expect(LightLevels.snap(0) == 1)
        #expect(LightLevels.snap(2.4) == 2)
        #expect(LightLevels.snap(140) == 100)
    }

    @Test func onlyMultiplesOfTenAreStops() {
        #expect(LightLevels.isStop(30))
        #expect(!LightLevels.isStop(31))
    }

    // MARK: Groups

    private let floor = Channel(id: "floor", name: "Floor Lamp", isOn: true, level: 50)
    private let lamp = Channel(id: "lamp", name: "Sunroom Lamp", isOn: true, level: 30)

    @Test func theGroupShowsItsBrightestMemberThatsOn() {
        var off = floor
        off.isOn = false
        #expect(LightLevels.groupLevel([floor, lamp]) == 50)
        #expect(LightLevels.groupLevel([off, lamp]) == 30)
        off.level = 80
        #expect(LightLevels.groupLevel([off]) == nil)
    }

    @Test func movingTheGroupKeepsTheMembersRelativeLevels() {
        let ratios = LightLevels.ratios([floor, lamp])
        #expect(LightLevels.groupWrites(ratios, to: 100) == [
            ChannelWrite(channelID: "floor", on: true, level: 100), ChannelWrite(channelID: "lamp", on: true, level: 60),
        ])
        #expect(LightLevels.groupWrites(ratios, to: 20) == [
            ChannelWrite(channelID: "floor", on: true, level: 20), ChannelWrite(channelID: "lamp", on: true, level: 12),
        ])
        // Never below 1%, which would read as off.
        #expect(LightLevels.groupWrites(ratios, to: 1).allSatisfy { $0.level == 1 })
    }

    @Test func aMemberThatsOffStaysOffWhileOthersAreOn() {
        var off = lamp
        off.isOn = false
        let relay = Channel(id: "relay", name: "Strip", isOn: true, level: nil)
        let writes = LightLevels.groupWrites(LightLevels.ratios([floor, off, relay]), to: 70)
        #expect(writes == [ChannelWrite(channelID: "floor", on: true, level: 70)])
    }

    @Test func withEveryMemberOffTheGroupTurnsThemAllOnInProportion() {
        var a = floor, b = lamp
        a.isOn = false
        b.isOn = false
        #expect(LightLevels.groupWrites(LightLevels.ratios([a, b]), to: 50) == [
            ChannelWrite(channelID: "floor", on: true, level: 50), ChannelWrite(channelID: "lamp", on: true, level: 30),
        ])
    }

    // MARK: Icons

    private func light(_ id: String, channels: Int = 1) -> Device {
        Device(id: id, name: id, kind: .light, reachable: true, unreachableSince: nil,
               channels: (0..<channels).map { Channel(id: "\(id).c\($0)", name: "\(id) \($0)", isOn: true, level: 50) })
    }

    private func freshDefaults() -> UserDefaults {
        let name = "LightControlsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func everyOfferedIconExistsInTheSDK() {
        for symbol in LightIcons.options {
            #expect(UIImage(systemName: symbol) != nil, "\(symbol)")
        }
    }

    @Test func aChosenIconIsKeptAcrossLaunchesAndDefaultGoesBack() {
        let defaults = freshDefaults()
        let sink = light("sink")
        LightIcons(defaults: defaults).set("lamp.ceiling.fill", for: sink)

        let relaunched = LightIcons(defaults: defaults)
        #expect(relaunched.symbol(for: sink) == "lamp.ceiling.fill")
        // The builder knows the light by its channel.
        #expect(relaunched.symbol(channelID: "sink.c0", kind: .light, default: "lightbulb.fill") == "lamp.ceiling.fill")

        relaunched.set(nil, for: sink)
        #expect(LightIcons(defaults: defaults).symbol(for: sink) == sink.systemImage)
        #expect(LightIcons(defaults: defaults).chosen(for: sink) == nil)
    }

    @Test func aGroupsIconStaysOnTheGroup() {
        let icons = LightIcons(defaults: nil)
        let group = light("lamps", channels: 2)
        icons.set("lamp.floor.fill", for: group)
        #expect(icons.symbol(for: group) == "lamp.floor.fill")
        #expect(icons.symbol(channelID: "lamps.c0", kind: .light, default: "lightbulb.fill") == "lightbulb.fill")
    }

    /// A group's member takes its own icon, chosen from its own settings, and keeps it when it
    /// shows as a row of its own (the same accessory, by its channel).
    @Test func aGroupMemberShowsItsOwnIcon() {
        let icons = LightIcons(defaults: nil)
        let group = light("lamps", channels: 2)
        icons.set("lightbulb.2.fill", for: group)
        let member = Device.groupMember(group.channels[0], reachable: true)
        #expect(icons.symbol(for: member) == "lightbulb.fill")

        icons.set("light.strip.2.fill", for: member)
        #expect(icons.symbol(for: member) == "light.strip.2.fill")
        #expect(icons.symbol(for: Device.groupMember(group.channels[1], reachable: true)) == "lightbulb.fill")
        #expect(icons.symbol(for: group) == "lightbulb.2.fill")
        let alone = Device(id: "accessory", name: "Shelf", kind: .light, reachable: true, unreachableSince: nil,
                           channels: [group.channels[0]])
        #expect(icons.symbol(for: alone) == "light.strip.2.fill")
    }

    /// Lights, purifiers (17) and fans (18) take a chosen icon; a TV keeps its kind's.
    @Test func onlyLightsTakeAChosenIcon() {
        let icons = LightIcons(defaults: nil)
        let tv = Device(id: "tv", name: "TV", kind: .television, reachable: true, unreachableSince: nil,
                        channels: [Channel(id: "tv.c", name: "TV", isOn: true, level: nil)])
        icons.set("lightbulb.fill", for: tv)
        #expect(icons.symbol(for: tv) == tv.systemImage)
        let fan = Device(id: "fan", name: "Fan", kind: .fan, reachable: true, unreachableSince: nil,
                         channels: [Channel(id: "fan.c", name: "Fan", isOn: true, level: 40)])
        icons.set("fan.ceiling.fill", for: fan)
        #expect(icons.symbol(for: fan) == "fan.ceiling.fill")
    }
}
