import Foundation
import Testing
@testable import HomeApp

/// 15 - Match Lights: spot finding on made-up frames, matching on the virtual wall (a white
/// light, a color light, a light that can only dim), the stop rule, putting lights back, and the
/// scene's writes per light.
@MainActor
struct LightMatcherTests {
    private let members = VirtualWall.sampleMembers()

    private func spots(_ wall: VirtualWall) -> [String: SpotPoint] {
        Dictionary(uniqueKeysWithValues: wall.strips.map { ($0.id, $0.center) })
    }

    private func readings(_ wall: VirtualWall) -> [String: LinearRGB] {
        let frame = wall.frame()
        return spots(wall).mapValues { LightMatcher.reading(frame, at: $0) }
    }

    /// The match loop without a camera: each light stepped until it's done, as the session does.
    private func match(_ wall: inout VirtualWall, members: [MatchMember], target: MatchTarget)
        -> (goal: MatchGoal, progress: [String: MemberProgress]) {
        var goal = LightMatcher.goal(target, members: members, readings: readings(wall), settings: wall.settings)!
        var progress: [String: MemberProgress] = [:]
        for pass in 0..<2 {
            if pass == 1 { goal = LightMatcher.lowered(goal, members: members, readings: readings(wall), settings: wall.settings) }
            for member in members {
                var state = progress[member.id]
                    ?? MemberProgress(knob: LightMatcher.knob(for: member, isTarget: target == .member(member.id), goal: goal))
                if pass == 1 {
                    if LightMatcher.isMatched(readings(wall)[member.id]!, goal, brightnessOnly: state.knob == .brightnessOnly) {
                        state.outcome = .matched
                        progress[member.id] = state
                        continue
                    }
                    guard state.steps < LightMatcher.maxSteps else { continue }
                    state.outcome = nil
                }
                while state.outcome == nil {
                    guard let next = LightMatcher.step(member, setting: wall.settings[member.id]!, reading: readings(wall)[member.id]!,
                                                       goal: goal, progress: &state) else { break }
                    wall.settings[member.id] = next
                }
                progress[member.id] = state
            }
        }
        return (goal, progress)
    }

    // MARK: Find

    @Test func findsEachStripsPatch() {
        var wall = VirtualWall.sample()
        let saved = wall.settings
        for id in saved.keys { wall.settings[id]?.isOn = false }
        let dark = wall.frame()
        var lit: [String: WallFrame] = [:]
        for id in saved.keys {
            var alone = wall
            alone.settings[id]?.isOn = true
            lit[id] = alone.frame()
        }
        let found = LightMatcher.findSpots(dark: dark, lit: lit)
        #expect(found.count == 3)
        for strip in wall.strips {
            let spot = try! #require(found[strip.id])
            #expect(abs(spot.x - strip.center.x) < 0.05 && abs(spot.y - strip.center.y) < 0.05, "\(strip.id) at \(spot)")
        }
    }

    @Test func aLightThatAddsNothingHasNoSpot() {
        var wall = VirtualWall.sample()
        for id in wall.settings.keys { wall.settings[id]?.isOn = false }
        let dark = wall.frame()
        var left = wall
        left.settings[VirtualWall.leftID]?.isOn = true
        let found = LightMatcher.findSpots(dark: dark, lit: [VirtualWall.leftID: left.frame(), VirtualWall.tvID: dark])
        #expect(found[VirtualWall.leftID] != nil)
        #expect(found[VirtualWall.tvID] == nil)
        #expect(LightMatcher.fallbackSpot(index: 1, of: 3) == SpotPoint(x: 0.5, y: 0.5))
    }

    @Test func frameFromBGRAIsLinear() {
        // 4 × 2 pixels, all mid-gray 128 (sRGB) and one red cell.
        var bytes = [UInt8](repeating: 128, count: 4 * 2 * 4)
        for pixel in 0..<8 { bytes[pixel * 4 + 3] = 255 }
        let frame = bytes.withUnsafeBytes { LightMatcher.frame(bgra: $0, width: 4, height: 2, bytesPerRow: 16, columns: 2, rows: 1) }
        #expect(frame.pixels.count == 2)
        #expect(abs(frame.pixels[0].g - 0.2158) < 0.001)
    }

    // MARK: Match

    @Test func whiteLightConvergesWithColorTemperature() {
        var wall = VirtualWall.sample()
        // Left is white-only, too cool and too bright.
        var whiteOnly = members
        whiteOnly[0].color = LightColor(supportsColor: false, whiteRange: 2000...6500, kelvin: 4000, mode: .white)
        wall.settings[VirtualWall.leftID] = LightSetting(isOn: true, level: 100, color: .white(kelvin: 4000))
        let (goal, progress) = match(&wall, members: whiteOnly, target: .member(VirtualWall.rightID))
        #expect(progress[VirtualWall.leftID]?.outcome == .matched)
        #expect(LightMatcher.isMatched(readings(wall)[VirtualWall.leftID]!, goal))
        #expect(wall.settings[VirtualWall.leftID]!.level! < 100)
        guard case .white(let kelvin) = wall.settings[VirtualWall.leftID]!.color else {
            Issue.record("stays a white")
            return
        }
        #expect(kelvin < 4000)
    }

    @Test func colorLightConvergesWithHueAndSaturation() {
        var wall = VirtualWall.sample()
        let (goal, progress) = match(&wall, members: members, target: .member(VirtualWall.rightID))
        #expect(progress[VirtualWall.tvID]?.knob == .color)
        #expect(progress[VirtualWall.tvID]?.outcome == .matched)
        #expect(LightMatcher.isMatched(readings(wall)[VirtualWall.tvID]!, goal))
        // The target itself is left alone when nothing is dimmer than it.
        #expect(wall.settings[VirtualWall.rightID] == VirtualWall.sample().settings[VirtualWall.rightID])
    }

    @Test func aLightThatCanOnlyDimCapsTheBrightness() {
        var wall = VirtualWall.sample()
        // The TV strip is plain (no color) and the dimmest at 100%: everyone comes down to it.
        var plain = members
        plain[1].color = nil
        wall.settings[VirtualWall.tvID] = LightSetting(isOn: true, level: 100, color: nil)
        wall.strips[1].cast = LinearRGB(r: 1, g: 1, b: 1)
        wall.strips[1].gain = 0.2
        let before = readings(wall)
        let goal = LightMatcher.goal(.member(VirtualWall.rightID), members: plain, readings: before, settings: wall.settings)!
        #expect(abs(goal.luminance - before[VirtualWall.tvID]!.luminance) < 1e-9)
        #expect(LightMatcher.knob(for: plain[1], isTarget: false, goal: goal) == .brightnessOnly)
        let (_, progress) = match(&wall, members: plain, target: .member(VirtualWall.rightID))
        // The target is dimmed too (brightness only), and the TV strip stays at 100%.
        #expect(wall.settings[VirtualWall.rightID]!.level! < 100)
        #expect(wall.settings[VirtualWall.tvID]!.level == 100)
        for (id, state) in progress { #expect(state.outcome == .matched, "\(id)") }
    }

    @Test func averageAndWarmWhiteGoals() {
        let wall = VirtualWall.sample()
        let average = LightMatcher.goal(.average, members: members, readings: readings(wall), settings: wall.settings)!
        let warm = LightMatcher.goal(.warmWhite, members: members, readings: readings(wall), settings: wall.settings)!
        #expect(average.prefersWhite)
        #expect(warm.prefersWhite)
        // Warm White averages only the lights with whites (not the lavender TV strip).
        #expect(warm.color.b < average.color.b)
    }

    // MARK: Stop rule

    @Test func stopsWhenMatchedOrOutOfSteps() {
        let goal = MatchGoal(color: LinearRGB(r: 1, g: 0.8, b: 0.5).normalized, luminance: 0.3, prefersWhite: true)
        let same = goal.color.scaled(0.3)
        #expect(LightMatcher.isMatched(same, goal))
        #expect(!LightMatcher.isMatched(same.scaled(1.1), goal))
        #expect(LightMatcher.isMatched(LinearRGB(r: 0.5, g: 0.5, b: 0.9).scaled(0.3 / 0.53), goal, brightnessOnly: true))

        var progress = MemberProgress(knob: .white)
        let member = members[0]
        let setting = LightSetting(isOn: true, level: 80, color: .white(kelvin: 2700))
        #expect(LightMatcher.step(member, setting: setting, reading: same, goal: goal, progress: &progress) == nil)
        #expect(progress.outcome == .matched)

        progress = MemberProgress(knob: .white, steps: LightMatcher.maxSteps)
        #expect(LightMatcher.step(member, setting: setting, reading: same.scaled(2), goal: goal, progress: &progress) == nil)
        #expect(progress.outcome == .closeEnough)
    }

    // MARK: Undo, Cancel, scene

    private func session(_ wall: VirtualWallSource) -> LightMatchSession {
        LightMatchSession(groupName: "Shelf Lights", symbol: "light.strip.2.fill", members: members, saved: wall.wall.settings,
                          source: wall, writer: LightMatchWriter(write: { await wall.write($0) }, saveScene: { _, _ in true }),
                          timing: .init(settleCamera: .milliseconds(10), settleFind: .milliseconds(10),
                                        settleStep: .milliseconds(10), nudgeGap: .milliseconds(10), framesPerReading: 1))
    }

    private func wait(_ session: LightMatchSession, until phase: LightMatchSession.Phase) async {
        for _ in 0..<400 where session.phase != phase { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func undoPutsEveryLightBack() async {
        let wall = VirtualWallSource()
        wall.delay = .milliseconds(1)
        let saved = wall.wall.settings
        let session = session(wall)
        session.startScan()
        await wait(session, until: .found)
        #expect(session.phase == .found)
        session.startMatch()
        await wait(session, until: .done)
        #expect(session.phase == .done)
        #expect(wall.wall.settings != saved)
        session.nudge(VirtualWall.leftID, .dimmer)
        await session.undo()
        #expect(wall.wall.settings == saved)
        #expect(session.phase == .stopped)
        #expect(!wall.locked)
    }

    @Test func cancelDuringFindPutsEveryLightBack() async {
        var start = VirtualWall.sample()
        start.settings[VirtualWall.tvID]?.isOn = false
        let wall = VirtualWallSource(wall: start)
        wall.delay = .milliseconds(30)
        let saved = start.settings
        let session = LightMatchSession(groupName: "Shelf Lights", symbol: "light.strip.2.fill", members: members, saved: saved,
                                        source: wall, writer: LightMatchWriter(write: { await wall.write($0) }, saveScene: { _, _ in true }),
                                        timing: .init(settleCamera: .milliseconds(10), settleFind: .milliseconds(80),
                                                      settleStep: .milliseconds(10), nudgeGap: .milliseconds(10), framesPerReading: 1))
        session.startScan()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(session.phase == .finding)
        await session.stop()
        #expect(session.phase == .stopped)
        #expect(wall.wall.settings == saved)
        #expect(!wall.locked)
    }

    @Test func sceneWritesFollowEachLightsCapability() {
        let plain = MatchMember(id: "plain", name: "Plain", color: nil, hasLevel: true)
        let whiteOnly = MatchMember(id: "white", name: "White",
                                    color: LightColor(supportsColor: false, whiteRange: 2700...5000, mode: .white), hasLevel: true)
        let colorOnly = MatchMember(id: "color", name: "Color", color: LightColor(supportsColor: true, whiteRange: nil, mode: .color),
                                    hasLevel: false)
        let settings: [String: LightSetting] = [
            "plain": LightSetting(isOn: true, level: 60, color: .white(kelvin: 2700)),
            "white": LightSetting(isOn: true, level: 70, color: .white(kelvin: 2200)),
            "color": LightSetting(isOn: true, level: 80, color: .color(hue: 30, saturation: 40)),
        ]
        let writes = LightMatcher.writes(settings, members: [plain, whiteOnly, colorOnly])
        #expect(writes == [
            ChannelWrite(channelID: "plain", on: true, level: 60, color: nil),
            ChannelWrite(channelID: "white", on: true, level: 70, color: .white(kelvin: 2700)),
            ChannelWrite(channelID: "color", on: true, level: nil, color: .color(hue: 30, saturation: 40)),
        ])
        // Adaptive can't be written back: left out.
        let adaptive = LightMatcher.writes(["white": LightSetting(isOn: false, level: 50, color: .adaptive)], members: [whiteOnly])
        #expect(adaptive == [ChannelWrite(channelID: "white", on: false, level: 50, color: nil)])
    }

    @Test func nudgesStayInRange() {
        let left = members[0]
        let white = LightSetting(isOn: true, level: 98, color: .white(kelvin: 2000))
        #expect(LightMatcher.nudged(white, left, .warmer) == white)
        #expect(LightMatcher.nudged(white, left, .cooler).color == .white(kelvin: 2100))
        #expect(LightMatcher.nudged(white, left, .brighter).level == 100)
        let color = LightSetting(isOn: true, level: 50, color: .color(hue: 300, saturation: 40))
        #expect(LightMatcher.nudged(color, members[1], .warmer).color == .color(hue: 304, saturation: 40))
    }

    @Test func onlyGroupsWithTwoColorLightsCanMatch() {
        func channel(_ id: String, _ color: LightColor?) -> Channel { Channel(id: id, name: id, isOn: true, level: 50, color: color) }
        let white = LightColor(supportsColor: false, whiteRange: 2700...5000, mode: .white)
        let group = Device(id: "g", name: "Shelf", kind: .light, reachable: true, unreachableSince: nil,
                           channels: [channel("a", white), channel("b", white), channel("c", nil)])
        #expect(group.canMatchLights)
        var one = group
        one.channels = [channel("a", white), channel("c", nil)]
        #expect(!one.canMatchLights)
    }
}
