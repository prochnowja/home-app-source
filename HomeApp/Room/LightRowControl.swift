import SwiftUI

// The light row (12d, light controls option A): a power squircle
// on the left as the quick on/off, and a wide row that fills from the left with the level, named
// on the left and its percent on the right. Drag or tap anywhere along it to set the level (which
// turns the light on); every 10% is sticky, with a light tick as the drag lands on one. A light
// without a dimmer is the squircle and a plain row with On or Off. Used by the Lights sheet, the
// automation builder's popover. In the sheet, a long press on the squircle opens the light's
// settings popover (Change Icon); the row itself only sets the level.

/// A row's colors while on: the light's gold, a purifier's teal (17), or a humidifier's blue (22b).
struct LightRowPalette {
    let fill: Color
    let squircle: Color
    let glyph: Color
    /// A mark drawn on the row (a humidifier's humidity now, 22).
    var accent: Color = Theme.light

    static let light = LightRowPalette(fill: Theme.levelFill, squircle: Theme.lampSquircle, glyph: Theme.lampGlyph)
    static let air = LightRowPalette(fill: Theme.airFill, squircle: Theme.airSquircle, glyph: Theme.airGlyph, accent: Theme.air)
    /// A humidifier's rows (22b): water blue.
    static let water = LightRowPalette(fill: Theme.waterFill, squircle: Theme.waterSquircle, glyph: Theme.waterGlyph, accent: Theme.water)
    /// A shade's step (F3.19): the pale blue of its glass in the shade popover.
    static let shade = LightRowPalette(fill: Theme.switchFill, squircle: Theme.switchFill, glyph: Theme.switchInk, accent: Theme.accent)
    /// A lock's or garage door's step (F3.32, L1).
    static let lock = LightRowPalette(fill: Theme.lockFill, squircle: Theme.lockFill, glyph: Theme.lockInk, accent: Theme.lockInk)
}

/// A humidifier's Target bar (22, option A): the level is the target humidity, in 5% stops inside
/// the device's range, 100% reads "Continuous". In the room's popover a small blue triangle on the
/// bar's top edge, captioned "Current 84%", marks the humidity now (22b).
struct HumidityBar: Equatable {
    var range: ClosedRange<Int> = 0...100
    var step: Int = 1
    /// The humidity now; nil hides its mark (an automation step's row).
    var current: Int?
}

struct LightRowControl: View {
    enum Size {
        case regular, member

        var side: CGFloat { self == .regular ? 52 : 44 }
        var corner: CGFloat { self == .regular ? 15 : 13 }
    }

    let name: String
    /// The light's own icon (its Change Icon choice, else its default), drawn in the power squircle.
    let symbol: String
    let isOn: Bool
    /// nil: no dimmer.
    let level: Int?
    var size: Size = .regular
    /// Drawn faded (the builder while Keep Current Level is on); still works.
    var faded = false
    /// Shown instead of the percent (an unreachable light's "No Response").
    var problem: String?
    /// Shown instead of On (a lock's "Locked", F3.32).
    var word: String?
    let setPower: (Bool) -> Void
    /// Called once a drag or tap settles, with the new level.
    var setLevel: ((Int) -> Void)?
    /// Called on each change during a drag (a group shows its members following).
    var previewLevel: ((Int?) -> Void)?
    /// The light whose settings a long press on the squircle opens; nil for none (the builder).
    var settings: Device?
    /// A color light showing a color (14): its fill and squircle take a soft mix of it; nil keeps
    /// the gold.
    var tint: LightTint?
    /// A tap on the row calls this instead of setting the level (an automation step opens its popover).
    var onTap: (() -> Void)?
    /// Gold for a light, teal for a purifier (17).
    var palette: LightRowPalette = .light
    /// A purifier in Auto (17): the row fills with stripes and reads "Auto"; a drag still sets a speed.
    var auto = false
    /// The level's step in percent (a purifier's speeds): the row snaps to it instead of the
    /// sticky 10% stops; nil keeps the stops.
    var levelStep: Double?
    /// A fan's row (18): its squircle's blades spin while it's on, at its speed, and a fan with
    /// two or three speeds reads Low / Medium / High instead of a percent.
    var fan = false
    /// A fan's light (18b): its icon's light turns gold while on; nil without one.
    var fanLightOn: Bool? = nil
    /// A humidifier's power squircle (22b): mist rises from its glyph while it's on.
    var mist = false
    /// A humidifier's Target bar (22); nil for any other row.
    var humidity: HumidityBar? = nil
    /// The squircle switches the power; false draws it as a plain icon (a humidifier's Mist row,
    /// whose power is the Target row's squircle).
    var squircleSwitches = true
    /// A shade's position (F3.19): 0 is closed, and it reads "Closed", "40% Open" or "Open".
    var shade = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var dragLevel: Int?
    @State private var width: CGFloat = 1
    @State private var engaged: Bool?
    @State private var stopTicks = 0

    private var shownLevel: Int? { dragLevel ?? level }
    private var shownOn: Bool { dragLevel != nil || isOn }
    private var shownAuto: Bool { auto && dragLevel == nil && isOn && problem == nil }
    private var side: CGFloat { min(size.side * scale, size.side * 1.4) }

    var body: some View {
        // Bottom-aligned, so the squircle sits beside the bar under a humidifier's Current mark.
        HStack(alignment: .bottom, spacing: 8) {
            // Not disabled while it isn't responding: its settings still open.
            LightPowerSquircle(name: name, symbol: symbol, isOn: isOn && problem == nil, size: size, side: side,
                               settings: settings, tint: tint, palette: palette,
                               spin: fan ? FanSpeed.spinSpeed(shownAuto ? nil : shownLevel) : nil,
                               lightOn: fanLightOn, mist: mist, shade: shade, decorative: !squircleSwitches,
                               toggle: problem == nil ? { setPower(!isOn) } : nil)
            if let current = humidity?.current, problem == nil {
                // The humidity now, above the bar (22b), so it never covers Target or the percent.
                VStack(spacing: 0) {
                    CurrentHumidityMark(current: current, width: width, color: palette.accent)
                    row
                }
            } else {
                row
            }
        }
        .opacity(faded ? 0.55 : 1)
        .sensoryFeedback(.selection, trigger: stopTicks)
    }

    @ViewBuilder private var row: some View {
        let shape = RoundedRectangle(cornerRadius: size.corner, style: .continuous)
        HStack(spacing: 8) {
            Text(name)
                .font(size == .regular ? .body.weight(.medium) : .callout.weight(.medium))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Text(valueText)
                .font(problem != nil ? .caption.weight(.semibold) : .subheadline)
                .foregroundStyle(problem != nil ? Theme.over : .secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: side)
        .background(alignment: .leading) {
            if shownAuto {
                AutoStripes(color: palette.fill)
            } else if level != nil, problem == nil {
                ZStack(alignment: .leading) {
                    (tint?.fillColor ?? palette.fill)
                        .frame(width: shownOn ? width * CGFloat(shownLevel ?? 0) / 100 : 0)
                    LightTicks(step: tickStep)
                }
            }
        }
        .background(Theme.surface)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.cardEdge, lineWidth: 0.5) }
        .contentShape(shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(drag, isEnabled: level != nil && problem == nil)
        .onTapGesture(coordinateSpace: .local) { location in
            if let onTap { return onTap() }
            guard level != nil, problem == nil else { return setPower(!isOn) }
            settle(snap(location.x / width * 100))
        }
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            guard level != nil, problem == nil else { return }
            let now = isOn ? (level ?? 0) : 0
            switch direction {
            case .increment: settle(adjusted(now, up: true))
            case .decrement: settle(adjusted(now, up: false))
            @unknown default: break
            }
        }
    }

    private var valueText: String {
        if let problem { return problem }
        if let word { return word }
        if shade { return ShadeLogic.word(shownLevel ?? 0) }
        guard shownOn else { return String(localized: "Off") }
        if shownAuto { return String(localized: "Auto") }
        guard let shownLevel else { return String(localized: "On") }
        if humidity != nil { return HumidifierLogic.targetText(shownLevel) }
        return fan ? FanSpeed.text(shownLevel, step: levelStep) : "\(shownLevel)%"
    }

    /// Where the faint marks sit: at a humidifier's target stops (22b: 5%, or its coarser step),
    /// a purifier's speeds, else every 10%.
    private var tickStep: Double {
        if let humidity { return Double(max(HumidifierLogic.stop, humidity.step)) }
        return PurifierSpeed.usesDeviceStep(levelStep) ? levelStep ?? 10 : 10
    }

    /// VoiceOver's value (A8 of 22): a humidifier's target, then the humidity now.
    private var accessibilityValue: String {
        guard let current = humidity?.current, problem == nil else { return valueText }
        return valueText + ", " + String(localized: "Now \(current)%")
    }

    /// A drag or tap position as a level: a humidifier's 5% target stops (22), else the
    /// purifier's step or the sticky 10% stops.
    private func snap(_ raw: Double) -> Int {
        if shade { return ShadeLogic.snap(raw, step: levelStep) }
        guard let humidity else { return PurifierSpeed.snap(raw, step: levelStep) }
        return HumidifierLogic.snapTarget(raw, range: humidity.range, step: humidity.step)
    }

    private func adjusted(_ level: Int, up: Bool) -> Int {
        if shade { return ShadeLogic.adjusted(level, up: up, step: levelStep) }
        guard let humidity else { return PurifierSpeed.adjusted(level, up: up, step: levelStep) }
        return HumidifierLogic.adjustedTarget(level, up: up, range: humidity.range, step: humidity.step)
    }

    /// Sideways drags set the level; one that starts mostly up or down is left to the scroll view.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { value in
                if engaged == nil {
                    engaged = abs(value.translation.width) >= abs(value.translation.height)
                }
                guard engaged == true else { return }
                let new = snap(value.location.x / width * 100)
                if new != dragLevel {
                    if humidity != nil || PurifierSpeed.isStop(new, step: levelStep) { stopTicks += 1 }
                    dragLevel = new
                    previewLevel?(new)
                }
            }
            .onEnded { _ in
                defer { engaged = nil }
                guard engaged == true, let dragLevel else { return }
                settle(dragLevel)
            }
    }

    private func settle(_ new: Int) {
        dragLevel = new
        setLevel?(new)
        previewLevel?(nil)
        // Hold the new level until the light reports it, so the row doesn't jump back.
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if dragLevel == new { dragLevel = nil }
        }
    }
}

/// A humidifier's humidity now, over its Target bar (22b: fill = target, the humidity now
/// marked above): a small triangle pointing down onto the bar's top edge at the reading, and a tiny
/// "Current 84%" over it, kept inside the bar's ends. Hidden from VoiceOver, which reads the
/// reading with the target.
struct CurrentHumidityMark: View {
    let current: Int
    /// The bar's width.
    let width: CGFloat
    let color: Color

    @State private var captionWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .caption2) private var triangle: CGFloat = 9

    /// Where something `size` wide starts so it's centered on `x`, kept inside 0...`width`.
    static func leading(centeredOn x: CGFloat, size: CGFloat, in width: CGFloat) -> CGFloat {
        min(max(x - size / 2, 0), max(width - size, 0))
    }

    var body: some View {
        let x = width * CGFloat(min(max(current, 0), 100)) / 100
        VStack(alignment: .leading, spacing: 1) {
            Text("Current \(current)%")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { captionWidth = $0 }
                .offset(x: Self.leading(centeredOn: x, size: captionWidth, in: width))
            DownTriangle()
                .fill(color)
                .frame(width: triangle, height: triangle * 0.6)
                .offset(x: Self.leading(centeredOn: x, size: triangle, in: width))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A triangle pointing down.
private nonisolated struct DownTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Faint marks at every 10% along the bottom of a light row, or at each of a purifier's speeds.
private struct LightTicks: View {
    /// In percent.
    var step: Double = 10

    var body: some View {
        Canvas { context, size in
            let count = max(1, Int((100 / step).rounded()))
            for mark in 1..<max(count, 2) where Double(mark) * step < 99.5 {
                let x = size.width * CGFloat(Double(mark) * step / 100) - 1
                let rect = CGRect(x: x, y: size.height - 10, width: 2, height: 4)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .style(.secondary.opacity(0.35)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// A purifier row in Auto (17): the whole row in the fill's color, striped, as in the mockup.
private struct AutoStripes: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            // 135° stripes, 8pt of color then 6pt clear.
            var path = Path()
            var x = -size.height
            while x < size.width + size.height {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                path.addLine(to: CGPoint(x: x + size.height + 8, y: 0))
                path.addLine(to: CGPoint(x: x + 8, y: size.height))
                path.closeSubpath()
                x += 14
            }
            context.fill(path, with: .color(color))
        }
        .opacity(0.9)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The power squircle, showing the light's own icon in the room card's style: the light gold fill
/// with one amber glyph while it's on (solid gold with a dark glyph in dark mode), gray while it's
/// off or not responding. Tap turns it on or off; holding it opens the light's settings as soon as
/// the hold is long enough, with a light tap of haptics, before the finger lifts.
struct LightPowerSquircle: View {
    let name: String
    let symbol: String
    let isOn: Bool
    let size: LightRowControl.Size
    let side: CGFloat
    var settings: Device?
    var tint: LightTint?
    var palette: LightRowPalette = .light
    /// A fan's spin rate (18); nil for anything else.
    var spin: Double? = nil
    /// A fan's light (18b): gold on its icon while on.
    var lightOn: Bool? = nil
    /// A humidifier (22b): mist rises from its glyph while it's on.
    var mist = false
    /// A shade's (F3.19): it's open or closed, not on or off.
    var shade = false
    /// Drawn as a plain icon, not a button (a humidifier's Mist row, 22).
    var decorative = false
    /// nil: it can't be switched (not responding).
    let toggle: (() -> Void)?

    @State private var showingSettings = false
    @State private var showingMatch = false
    @State private var holds = 0

    var body: some View {
        if decorative {
            glyph.accessibilityHidden(true)
        } else {
            button
        }
    }

    private var button: some View {
        Button(action: tap) { glyph }
            .buttonStyle(LightSquircleStyle(hold: holdAction))
            .sensoryFeedback(.impact(weight: .light), trigger: holds)
            .accessibilityLabel(shade ? Text(verbatim: name) : Text("\(name) Power"))
            .accessibilityValue(shade ? (isOn ? Text("Open") : Text("Closed")) : isOn ? Text("On") : Text("Off"))
            .accessibilityAddTraits(.isToggle)
            .accessibilityActions { settingsAction }
            .animation(.easeOut(duration: 0.15), value: isOn)
            .popover(isPresented: $showingSettings) { settingsPopover }
            .lightMatchCover(device: settings, isPresented: $showingMatch)
            .task { await openForScreenshot() }
    }

    private var glyph: some View {
        let shape = RoundedRectangle(cornerRadius: size.corner, style: .continuous)
        // A purifier that's on animates its airflow (17d) in its popover, still in Do.
        return DeviceSymbol(name: symbol, active: isOn, animates: size != .member, spin: spin, lightOn: lightOn, mist: mist)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: side * 0.4, weight: .semibold))
            .foregroundStyle(isOn ? (tint?.glyphColor ?? palette.glyph) : Color.secondary)
            .frame(width: side, height: side)
            .background(isOn ? (tint?.squircleColor ?? palette.squircle) : Theme.off, in: shape)
            .contentShape(shape)
    }

    @ViewBuilder private var settingsAction: some View {
        if settings != nil {
            Button("Show Light Settings") { showingSettings = true }
        }
    }

    @ViewBuilder private var settingsPopover: some View {
        if let settings {
            LightSettingsPopover(device: settings, matchLights: openMatch)
                .popoverContent(width: 380, padding: 24, fitsHeight: false)
        }
    }

    /// `-samplePopover "<name>"` with `-sampleHome` (debug): opens this light's settings, for screenshots.
    private func openForScreenshot() async {
        #if DEBUG
        guard settings != nil, ProcessInfo.processInfo.arguments.contains("-sampleHome"),
              UserDefaults.standard.string(forKey: "samplePopover") == name else { return }
        try? await Task.sleep(for: .milliseconds(600))
        showingSettings = true
        #endif
    }

    private var holdAction: (() -> Void)? {
        guard settings != nil else { return nil }
        return { openSettings() }
    }

    private func tap() {
        toggle?()
    }

    private func openSettings() {
        holds += 1
        showingSettings = true
    }

    /// The popover closes first; the full-screen scan opens once it's gone.
    private func openMatch() {
        showingSettings = false
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            showingMatch = true
        }
    }
}

/// Tap to switch; a hold of 0.4s calls `hold` the moment it's reached, while still pressed. With
/// no `hold`, a slow press is a tap.
private struct LightSquircleStyle: PrimitiveButtonStyle {
    let hold: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .gesture(LongPressGesture(minimumDuration: 0.4).exclusively(before: TapGesture()).onEnded { result in
                if case .first = result, let hold {
                    hold()
                } else {
                    configuration.trigger()
                }
            })
    }
}

// MARK: Groups

/// A group of lights: one row for the group, which sets every member and keeps their relative
/// levels, and a squircle on its right that shows or hides the members' rows (hidden at first).
/// The members sit under it, indented, joined by a thin gold bracket, ending where the group's
/// row ends.
struct LightGroupRows: View {
    let name: String
    /// The group's icon (its Change Icon choice, else two bulbs).
    let symbol: String
    let members: [Channel]
    /// The group as a light, for its settings popover; nil for none.
    var settings: Device?
    let reachable: Bool
    var problem: String?
    let write: ([ChannelWrite]) async -> Void

    @State private var expanded = LightGroupRows.startsExpanded

    /// `-sampleExpandGroups` with `-sampleHome`: groups open, for screenshots.
    private static var startsExpanded: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains("-sampleExpandGroups")
        #else
        false
        #endif
    }
    /// Set during a group drag: each member's share of the brightest, and the level shown.
    @State private var ratios: [String: Double]?
    @State private var preview: Int?
    @State private var pendingOn: [String: Bool] = [:]
    @State private var lastRowHeight: CGFloat = 44

    private let spacing: CGFloat = 8
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var side: CGFloat { min(52 * scale, 52 * 1.4) }
    private var memberSide: CGFloat { min(44 * scale, 44 * 1.4) }

    private var isOn: Bool { members.contains { pendingOn[$0.id] ?? $0.isOn } }
    private var dimmable: Bool { members.contains { $0.level != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(spacing: spacing) {
                groupRow
                expandButton
            }
            if expanded {
                memberRows
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: expanded)
        .onChange(of: members) { pendingOn = [:] }
    }

    private var groupRow: LightRowControl {
        let level: Int? = dimmable ? (LightLevels.groupLevel(members) ?? lastLevel) : nil
        let setLevel: ((Int) -> Void)? = dimmable ? { (value: Int) in setGroupLevel(value) } : nil
        return LightRowControl(name: name, symbol: symbol, isOn: isOn, level: level, problem: problem,
                               setPower: { (on: Bool) in setGroupPower(on) }, setLevel: setLevel,
                               previewLevel: { (value: Int?) in
                                   if value != nil, ratios == nil { ratios = LightLevels.ratios(members) }
                                   preview = value
                               }, settings: settings, tint: settings?.lightTint)
    }

    /// The level the group row shows while every member is off: its brightest member's last level.
    private var lastLevel: Int { members.compactMap(\.level).max() ?? 100 }

    private var expandButton: some View {
        Button { expanded.toggle() } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: side * 0.3, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 180 : 0))
                .foregroundStyle(expanded ? Theme.levelInk : Color.secondary)
                .frame(width: side, height: side)
                .background(expanded ? Theme.levelFill : Theme.off,
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Hide \(name)'s Lights" : "Show \(name)'s Lights")
        .accessibilityValue("\(members.count) lights")
    }

    private var memberRows: some View {
        // The bracket runs from under the group's power squircle to the middle of the last member.
        let bracketX = side / 2 - 1.5
        let indent = side / 2 + 8 // the member's tick reaches back to the bracket
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(members) { member in
                let previewed = preview.flatMap { level in ratios?[member.id].map { RoomLightsLogic.scaledLevel(level, $0) } }
                let light = Device.groupMember(member, reachable: reachable)
                LightRowControl(name: member.name, symbol: light.icon,
                                isOn: previewed != nil || (pendingOn[member.id] ?? member.isOn),
                                level: member.level.map { previewed ?? $0 }, size: .member,
                                problem: reachable ? nil : problem,
                                setPower: { on in setPower(on, for: [member]) },
                                setLevel: member.level == nil ? nil : { level in
                                    Task { await write([ChannelWrite(channelID: member.id, on: true, level: level)]) }
                                }, settings: settings == nil ? nil : light, tint: member.lightTint)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.lamp.opacity(0.55))
                        .frame(width: 8, height: 3)
                        .offset(x: -10)
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lastRowHeight = $0 }
            }
        }
        .padding(.leading, indent)
        .padding(.trailing, side + spacing)
        .background(alignment: .topLeading) {
            GeometryReader { proxy in
                Capsule().fill(Theme.lamp.opacity(0.55))
                    .frame(width: 3, height: max(0, proxy.size.height + spacing - lastRowHeight / 2 + 1.5))
                    .offset(x: bracketX, y: -spacing)
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name)'s Lights")
    }

    private func setGroupPower(_ on: Bool) {
        setPower(on, for: members)
    }

    private func setPower(_ on: Bool, for channels: [Channel]) {
        for channel in channels { pendingOn[channel.id] = on }
        let requests = channels.map { ChannelWrite(channelID: $0.id, on: on, level: nil) }
        Task {
            await write(requests)
            for channel in channels { pendingOn[channel.id] = nil }
        }
    }

    private func setGroupLevel(_ level: Int) {
        let shares = ratios ?? LightLevels.ratios(members)
        ratios = nil
        let requests = LightLevels.groupWrites(shares, to: level)
        Task { await write(requests) }
    }
}
