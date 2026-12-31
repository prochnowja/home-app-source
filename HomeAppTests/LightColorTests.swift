import Foundation
import Testing
@testable import HomeApp

/// 14 - Light Color: who gets color, the whites in range, a group's fan-out, the status words,
/// the row tint, and the Adaptive Lighting TLV8.
@MainActor
struct LightColorTests {
    private func color(_ supportsColor: Bool, _ range: ClosedRange<Int>?, adaptive: Bool = false,
                       mode: LightColor.Mode = .white, hue: Double = 0, saturation: Double = 0, kelvin: Int = 2700) -> LightColor {
        LightColor(supportsColor: supportsColor, whiteRange: range, supportsAdaptive: adaptive,
                   hue: hue, saturation: saturation, kelvin: kelvin, mode: mode)
    }

    private func channel(_ id: String, _ color: LightColor?, on: Bool = true) -> Channel {
        Channel(id: id, name: id, isOn: on, level: 50, color: color)
    }

    // MARK: Capability

    @Test func whiteRangeComesFromTheMiredsMetadata() {
        #expect(LightColor.whiteRange(minimumMireds: 153, maximumMireds: 500) == 2000...6536)
        #expect(LightColor.whiteRange(minimumMireds: 200, maximumMireds: 370) == 2703...5000)
        // HAP's own range when the light gives none.
        #expect(LightColor.whiteRange(minimumMireds: nil, maximumMireds: nil) == 2000...7143)
        #expect(LightColor.whiteRange(minimumMireds: 400, maximumMireds: 200) == nil)
    }

    @Test func miredsAreClampedToTheCharacteristic() {
        #expect(LightColor.mireds(kelvin: 2700, low: 153, high: 500) == 370)
        #expect(LightColor.mireds(kelvin: 1800, low: 153, high: 454) == 454)
        #expect(LightColor.mireds(kelvin: 9000, low: 153, high: 454) == 153)
    }

    @Test func modeFollowsWhatTheLightCanDo() {
        #expect(LightColor.inferMode(supportsColor: false, supportsWhite: true, hue: 0, saturation: 0, kelvin: 3000, adaptiveOn: false) == .white)
        #expect(LightColor.inferMode(supportsColor: true, supportsWhite: false, hue: 30, saturation: 60, kelvin: nil, adaptiveOn: false) == .color)
        #expect(LightColor.inferMode(supportsColor: true, supportsWhite: true, hue: 0, saturation: 90, kelvin: 2700, adaptiveOn: true) == .adaptive)
    }

    @Test func aColorLightReportingItsWhiteAsAColorReadsAsWhite() {
        let white = RGB(kelvin: 2700).hueSaturation
        #expect(LightColor.inferMode(supportsColor: true, supportsWhite: true, hue: white.hue, saturation: white.saturation,
                                     kelvin: 2700, adaptiveOn: false) == .white)
        #expect(LightColor.inferMode(supportsColor: true, supportsWhite: true, hue: 215, saturation: 85,
                                     kelvin: 2700, adaptiveOn: false) == .color)
    }

    // MARK: Swatches

    @Test func whitesOnlyInsideTheLightsRange() {
        let names = LightSwatches.swatches(color(false, 2700...6500)).map(\.name)
        #expect(names == ["2700K", "4000K", "6500K"])
    }

    @Test func colorsOnlyForAColorLight() {
        let names = LightSwatches.swatches(color(true, 2000...6500, mode: .color)).map(\.name)
        #expect(names == ["2200K", "2700K", "4000K", "6500K", "Red", "Orange", "Green", "Blue", "Purple", "Pink"])
        #expect(LightSwatches.swatches(color(true, nil, mode: .color)).count == 6)
    }

    @Test func aLightWithoutColorOrWhiteGetsNone() {
        let device = Device(id: "d", name: "Closet", kind: .light, reachable: true, channels: [channel("c", nil)])
        #expect(device.colorCapability == nil)
    }

    // MARK: Groups

    @Test func groupCombinesItsMembers() {
        let group = Device(id: "g", name: "Lamps", kind: .light, reachable: true, channels: [
            channel("a", color(false, 2700...5000)), channel("b", color(true, 2000...6500, adaptive: true)), channel("c", nil),
        ])
        let capability = try! #require(group.colorCapability)
        #expect(capability.supportsColor)
        #expect(capability.whiteRange == 2000...6500)
        #expect(capability.supportsAdaptive)
    }

    @Test func colorGoesOnlyToColorMembers() {
        let members = [channel("white", color(false, 2700...5000)), channel("rgb", color(true, 2000...6500)), channel("dim", nil)]
        let writes = LightColorFanOut.writes(.color(hue: 0, saturation: 90), to: members)
        #expect(writes.map(\.channelID) == ["rgb"])
        #expect(writes.first?.on == true)
    }

    @Test func whitesAreClampedToEachMembersRange() {
        let members = [channel("narrow", color(false, 2700...5000)), channel("wide", color(true, 2000...6500)), channel("dim", nil)]
        let warm = LightColorFanOut.writes(.white(kelvin: 2200), to: members)
        #expect(warm == [ChannelWrite(channelID: "narrow", on: true, color: .white(kelvin: 2700)),
                         ChannelWrite(channelID: "wide", on: true, color: .white(kelvin: 2200))])
        let cool = LightColorFanOut.writes(.white(kelvin: 6500), to: members)
        #expect(cool.map(\.color) == [.white(kelvin: 5000), .white(kelvin: 6500)])
    }

    @Test func groupSelectionOnlyWhenMembersAgree() {
        let same = Device(id: "g", name: "Lamps", kind: .light, reachable: true, channels: [
            channel("a", color(false, 2700...5000, kelvin: 2700)), channel("b", color(true, 2000...6500, kelvin: 2702)),
        ])
        #expect(same.sharedColorChoice == .white(kelvin: 2700))
        let differ = Device(id: "g", name: "Lamps", kind: .light, reachable: true, channels: [
            channel("a", color(false, 2700...5000, kelvin: 2700)), channel("b", color(true, 2000...6500, kelvin: 4000)),
        ])
        #expect(differ.sharedColorChoice == nil)
    }

    // MARK: Status

    @Test func statusNamesTheColor() {
        let red = Device(id: "d", name: "Lamp", kind: .light, reachable: true,
                         channels: [Channel(id: "c", name: "Lamp", isOn: true, level: 60,
                                            color: color(true, 2000...6500, mode: .color, hue: 0, saturation: 90))])
        #expect(red.popoverStatus == "On · 60% · Red")
        var warm = red
        warm.channels[0].color = color(true, 2000...6500, mode: .white, kelvin: 2700)
        #expect(warm.popoverStatus == "On · 60% · Warm White")
        var adaptive = red
        adaptive.channels[0].color?.mode = .adaptive
        #expect(adaptive.popoverStatus == "On · 60% · Adaptive")
        var off = red
        off.channels[0].isOn = false
        #expect(off.popoverStatus == "Off")
    }

    @Test(arguments: [(10.0, 90.0, "Red"), (28, 95, "Orange"), (215, 85, "Blue"), (330, 60, "Pink"), (350, 90, "Red"), (130, 20, "Soft Green")])
    func colorNames(hue: Double, saturation: Double, name: String) {
        #expect(LightColor.name(hue: hue, saturation: saturation) == name)
    }

    @Test func whiteNames() {
        #expect(LightColor.whiteName(2200) == "Warm White")
        #expect(LightColor.whiteName(4000) == "Neutral White")
        #expect(LightColor.whiteName(6500) == "Cool White")
    }

    // MARK: Tint

    @Test func tintMixesThirtyAndFortyPercentIntoTheSurface() {
        let tint = LightTint(RGB(red: 1, green: 0, blue: 0), hue: 0)
        let fill = tint.fill(dark: false), squircle = tint.squircle(dark: false)
        #expect(fill.red == 1 && abs(fill.green - 0.7) < 0.0001 && abs(fill.blue - 0.7) < 0.0001)
        #expect(abs(squircle.green - 0.6) < 0.0001)
        let dark = tint.fill(dark: true)
        let surface = LightTint.darkSurface
        #expect(abs(dark.red - (surface.red * 0.7 + 0.3)) < 0.0001)
        #expect(abs(dark.green - surface.green * 0.7) < 0.0001)
    }

    @Test func onlyAColorShowingLightIsTinted() {
        let red = channel("r", color(true, 2000...6500, mode: .color, hue: 0, saturation: 90))
        let white = channel("w", color(true, 2000...6500, mode: .white))
        let adaptive = channel("a", color(false, 2700...6500, mode: .adaptive))
        #expect(red.lightTint != nil)
        #expect(white.lightTint == nil)
        #expect(adaptive.lightTint == nil)
        let off = channel("o", color(true, 2000...6500, mode: .color, hue: 0, saturation: 90), on: false)
        #expect(Device(id: "d", name: "d", kind: .light, reachable: true, channels: [off]).lightTint == nil)
        #expect(Device(id: "g", name: "g", kind: .light, reachable: true, channels: [red, white]).lightTint == nil)
    }

    // MARK: Adaptive Lighting TLV8

    @Test func tlvRoundTripsAndJoinsFragments() {
        let long = Data(repeating: 7, count: 300)
        let encoded = AdaptiveLighting.encode([.init(type: 1, value: long), .init(type: 2, value: Data([9]))])
        #expect(encoded.count == 2 + 255 + 2 + 45 + 3)
        let decoded = AdaptiveLighting.decode(encoded)
        #expect(decoded == [.init(type: 1, value: long), .init(type: 2, value: Data([9]))])
    }

    @Test func instanceIDsFromTheSupportedConfiguration() {
        // As a light advertises it: brightness at IID 10, color temperature at IID 300.
        let brightness = AdaptiveLighting.encode([.init(type: 1, value: Data([10])), .init(type: 2, value: Data([1]))])
        let temperature = AdaptiveLighting.encode([.init(type: 1, value: Data([0x2C, 0x01])), .init(type: 2, value: Data([2]))])
        let data = AdaptiveLighting.encode(AdaptiveLighting.list(1, [brightness, temperature]))
        let ids = AdaptiveLighting.instanceIDs(supported: data)
        #expect(ids[.brightness] == 10)
        #expect(ids[.colorTemperature] == 300)
    }

    @Test func transitionRequestNamesTheLightsCharacteristics() throws {
        let request = AdaptiveLighting.transitionRequest(temperatureIID: 300, brightnessIID: 10, warmest: 454, coolest: 153,
                                                         start: Date(timeIntervalSinceReferenceDate: 0), sessionID: 1)
        let top = try #require(AdaptiveLighting.decode(request))
        #expect(top.map(\.type) == [0x02])
        let update = try #require(AdaptiveLighting.decode(top[0].value))
        let configuration = try #require(AdaptiveLighting.decode(update[0].value))
        #expect(configuration.map(\.type) == [0x01, 0x02, 0x03, 0x05, 0x06, 0x08])
        #expect(AdaptiveLighting.readUInt(configuration[0].value) == 300)
        let curve = try #require(AdaptiveLighting.decode(configuration[3].value))
        #expect(curve.filter { $0.type == 0x01 }.count == 25)
        #expect(curve.first { $0.type == 0x02 }.map { AdaptiveLighting.readUInt($0.value) } == 10)
    }

    @Test func dayCurveStaysInRangeAndIsCoolestAtMidday() {
        let curve = AdaptiveLighting.dayCurve(warmest: 454, coolest: 153)
        #expect(curve.allSatisfy { $0.mireds >= 153 && $0.mireds <= 454 })
        #expect(curve[0].mireds == 454)
        #expect(curve[13].mireds == 153)
    }

    // MARK: Sample home

    @Test func sampleHomeWritesAColor() async {
        let store = SampleHomeStore()
        let lamp = try! #require(store.room?.lights.first { $0.name == "Bedside Lamp" })
        _ = await store.write(LightColorFanOut.writes(.white(kelvin: 4000), to: lamp.channels))
        let after = store.room?.lights.first { $0.name == "Bedside Lamp" }?.channels.first?.color
        #expect(after?.mode == .white)
        #expect(after?.kelvin == 4000)
    }
}
