import SwiftUI
import UIKit

// 14 - Light Color (option B): swatches in the light's settings popover, and More's Color page
// with a hue and saturation wheel, a warm-to-cool bar and the Adaptive Lighting row.

/// How the settings popover changes a light's color: through the same writes as its row, so a
/// failure shows the same way. Set by the Lights sheet and the room card.
struct LightColorActions: Sendable {
    var write: @MainActor @Sendable ([ChannelWrite]) async -> [String]
    /// Setup only: tries to turn Adaptive Lighting on for one channel and says what happened.
    var testAdaptive: @MainActor @Sendable (String) async -> String
    /// Match Lights (15): creates or replaces a scene of that name with these writes.
    var saveScene: @MainActor @Sendable (String, [ChannelWrite]) async -> Bool
}

extension EnvironmentValues {
    @Entry var lightColorActions: LightColorActions? = nil
    @Entry var lightAccessoryStore: (any HomeStore)? = nil
}

extension LightColorActions {
    init(store: any HomeStore, send: @escaping @MainActor @Sendable ([ChannelWrite]) async -> [String]) {
        nonisolated(unsafe) let store = store
        self.init(write: send, testAdaptive: { channelID in await store.testAdaptive(channelID: channelID) },
                  saveScene: { name, writes in await store.saveScene(named: name, writes: writes) })
    }
}

/// Whether the app turns Adaptive Lighting on itself. HomeKit has no public way to; the TLV8
/// write (`HomeKitStore.testAdaptive`) is unproven until it's tried on real lights, so until then
/// the Adaptive swatch shows only while Adaptive is on ("set in Home") and More's row is a status
/// line (the brief's fallback).
enum AdaptiveLightingSupport {
    static let appCanTurnOn = false
}

extension Color {
    init(_ rgb: RGB) {
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    /// One color in light mode and another in dark.
    nonisolated init(light: RGB, dark: RGB) {
        self.init(uiColor: UIColor { @Sendable traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
}

extension LightTint {
    var fillColor: Color { Color(light: fill(dark: false), dark: fill(dark: true)) }
    var squircleColor: Color { Color(light: squircle(dark: false), dark: squircle(dark: true)) }
    var glyphColor: Color { Color(light: glyph(dark: false), dark: glyph(dark: true)) }
}

// MARK: Swatches

/// The swatches under the popover's header: Adaptive (while it's on, or when the app can turn it
/// on), the whites in the light's range, the colors for a color light, then More. 44pt circles,
/// six to a row (fewer at large text sizes), a small name under each, the light's own one ringed
/// in the accent.
struct LightColorSwatches: View {
    let capability: LightColor
    let selected: LightColorChoice?
    let enabled: Bool
    let pick: (LightColorChoice) -> Void
    let more: () -> Void

    @ScaledMetric(relativeTo: .caption2) private var scale: CGFloat = 1
    @State private var width: CGFloat = 332
    @State private var explainingAdaptive = false

    private var side: CGFloat { min(44 * scale, 58) }
    private var showsAdaptive: Bool {
        capability.supportsAdaptive && (AdaptiveLightingSupport.appCanTurnOn || capability.mode == .adaptive)
    }
    private var columnCount: Int {
        // Each cell needs its circle and ring, or its label at the current text size.
        let cell = max(side + 6, 46 * scale)
        return min(6, max(3, Int((width + 6) / (cell + 6))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columnCount), spacing: 10) {
                if showsAdaptive { adaptiveSwatch }
                ForEach(LightSwatches.swatches(capability)) { swatch in
                    let isSelected = selected?.matches(swatch.choice) == true
                    cell(swatch.name, selected: isSelected) { pick(swatch.choice) } circle: {
                        Circle().fill(Color(swatch.rgb))
                    }
                }
                cell(String(localized: "More"), selected: false, accessibility: String(localized: "More Colors"), action: more) {
                    ZStack {
                        Circle().fill(AngularGradient(colors: Self.hues, center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)))
                        Circle().fill(Theme.surface).padding(7)
                        Image(systemName: "ellipsis").font(.system(size: side * 0.32, weight: .bold)).foregroundStyle(.secondary)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
            if explainingAdaptive {
                Text("Adaptive Lighting is on, set in the Home app. Picking a color or white turns it off.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: explainingAdaptive)
    }

    static let hues: [Color] = stride(from: 0.0, through: 360, by: 60).map { Color(RGB(hue: $0, saturation: 85)) }

    private var adaptiveSwatch: some View {
        let on = capability.mode == .adaptive
        return cell(String(localized: "Adaptive"), selected: on,
                    accessibility: AdaptiveLightingSupport.appCanTurnOn ? String(localized: "Adaptive")
                        : String(localized: "Adaptive (set in Home)")) {
            if AdaptiveLightingSupport.appCanTurnOn { pick(.adaptive) } else { explainingAdaptive.toggle() }
        } circle: {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(RGB(hex: 0xFFB061)), Color(RGB(hex: 0xFFF1DC)), Color(RGB(hex: 0xD6E2FF))],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "sun.max.fill").font(.system(size: side * 0.42, weight: .semibold))
                    .foregroundStyle(Color(RGB(hex: 0x8A5A00)))
            }
        }
    }

    private func cell<Circle: View>(_ name: String, selected: Bool, accessibility: String? = nil, action: @escaping () -> Void,
                                    @ViewBuilder circle: () -> Circle) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                circle()
                    .frame(width: side, height: side)
                    .overlay { SwiftUI.Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                    .padding(3)
                    .overlay {
                        if selected { SwiftUI.Circle().strokeBorder(Theme.accent, lineWidth: 2) }
                    }
                Text(name)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(accessibility ?? name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: More

/// More's page, inside the same popover (like Change Icon): Back and "Color", Color / White for a
/// light with both, the wheel or the warm-to-cool bar, and the Adaptive Lighting row.
struct LightColorPage: View {
    let capability: LightColor
    let selected: LightColorChoice?
    let enabled: Bool
    let pick: (LightColorChoice) -> Void
    let done: () -> Void

    @State private var tab: LightColor.Mode = .color

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Back", systemImage: "chevron.backward", action: done)
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                Text("Color").font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }
            if capability.supportsColor && capability.supportsWhite {
                Picker("Color or White", selection: $tab) {
                    Text("Color").tag(LightColor.Mode.color)
                    Text("White").tag(LightColor.Mode.white)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Group {
                if tab == .color && capability.supportsColor {
                    HueSaturationWheel(selected: selectedColor, dimmed: capability.mode == .adaptive) { hue, saturation in
                        pick(.color(hue: hue, saturation: saturation))
                    }
                } else if let range = capability.whiteRange {
                    WhiteTemperatureBar(range: range, kelvin: selectedKelvin, dimmed: capability.mode == .adaptive) { kelvin in
                        pick(.white(kelvin: kelvin))
                    }
                }
            }
            .disabled(!enabled)
            if capability.supportsAdaptive {
                Divider()
                AdaptiveLightingRow(on: capability.mode == .adaptive)
            }
        }
        .onAppear {
            tab = capability.supportsColor && (capability.mode == .color || !capability.supportsWhite) ? .color : .white
        }
    }

    private var selectedColor: (hue: Double, saturation: Double) {
        if case let .color(hue, saturation) = selected { return (hue, saturation) }
        return (capability.hue, capability.saturation)
    }

    private var selectedKelvin: Int {
        if case let .white(kelvin) = selected { return kelvin }
        return capability.kelvin ?? 2700
    }
}

/// The fallback (14, decision 3): a status line, not a switch, while the app can't turn it on.
private struct AdaptiveLightingRow: View {
    let on: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.max.fill")
                .font(.body.weight(.medium))
                .foregroundStyle(Color(light: 0xE08A00, dark: 0xF5B44A))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Adaptive Lighting")
                Text(on ? "On · Set in Home" : "Off · Set in Home")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// A hue and saturation wheel: red at the top, around clockwise, white at the middle. Drag or tap
/// to choose; the light changes when the finger lifts.
struct HueSaturationWheel: View {
    let selected: (hue: Double, saturation: Double)
    var dimmed = false
    let pick: (Double, Double) -> Void

    @State private var dragging: (hue: Double, saturation: Double)?
    private let diameter: CGFloat = 230

    private var shown: (hue: Double, saturation: Double) { dragging ?? selected }

    var body: some View {
        let radius = diameter / 2
        let angle = shown.hue * .pi / 180
        let distance = shown.saturation / 100 * radius
        ZStack {
            Circle().fill(AngularGradient(colors: stride(from: 0.0, through: 360, by: 30).map { Color(RGB(hue: $0, saturation: 100)) },
                                          center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)))
            Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
            Circle()
                .fill(Color(RGB(hue: shown.hue, saturation: shown.saturation)))
                .frame(width: 30, height: 30)
                .overlay { Circle().strokeBorder(.white, lineWidth: 3) }
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .position(x: radius + sin(angle) * distance, y: radius - cos(angle) * distance)
        }
        .frame(width: diameter, height: diameter)
        .opacity(dimmed && dragging == nil ? 0.35 : 1)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in dragging = Self.point(value.location, radius: radius) }
            .onEnded { value in
                let point = Self.point(value.location, radius: radius)
                dragging = point
                pick(point.hue, point.saturation)
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if dragging?.hue == point.hue, dragging?.saturation == point.saturation { dragging = nil }
                }
            })
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Color")
        .accessibilityValue(LightColor.name(hue: shown.hue, saturation: shown.saturation))
        .accessibilityAdjustableAction { direction in
            let step: Double = direction == .increment ? 15 : -15
            pick((shown.hue + step + 360).truncatingRemainder(dividingBy: 360), max(shown.saturation, 60))
        }
    }

    /// The hue and saturation under a point of the wheel.
    private static func point(_ location: CGPoint, radius: CGFloat) -> (hue: Double, saturation: Double) {
        let dx = location.x - radius, dy = location.y - radius
        let hue = (atan2(dx, -dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        let saturation = min(1, hypot(dx, dy) / radius) * 100
        return (hue.rounded(), saturation.rounded())
    }
}

/// A 52pt warm-to-cool bar across the light's own range, like the light rows: its name and kelvin
/// on the left, a white tick where it is. Drag or tap to choose; the light changes on lift.
struct WhiteTemperatureBar: View {
    let range: ClosedRange<Int>
    let kelvin: Int
    var dimmed = false
    let pick: (Int) -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var dragging: Int?
    @State private var width: CGFloat = 1

    private var shown: Int { dragging ?? min(max(kelvin, range.lowerBound), range.upperBound) }
    private var span: Double { Double(max(range.upperBound - range.lowerBound, 1)) }

    var body: some View {
        let height = min(52 * scale, 52 * 1.4)
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let fraction = (Double(shown - range.lowerBound) / span)
        HStack {
            Text("\(LightColor.whiteName(shown)) · \(LightColor.kelvinText(shown))")
                .font(.body.weight(.medium))
                .foregroundStyle(Color(RGB(hex: 0x1A1A1A)))
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: height)
        .background {
            LinearGradient(colors: stride(from: 0.0, through: 1, by: 0.25).map {
                Color(RGB(kelvin: range.lowerBound + Int(span * $0)))
            }, startPoint: .leading, endPoint: .trailing)
        }
        .overlay(alignment: .leading) {
            Capsule().fill(.white)
                .frame(width: 6)
                .padding(.vertical, 6)
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                .offset(x: min(max(width * fraction, 6), width - 6) - 3)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.cardEdge, lineWidth: 0.5) }
        .opacity(dimmed && dragging == nil ? 0.35 : 1)
        .contentShape(shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in dragging = kelvin(at: value.location.x) }
            .onEnded { value in
                let chosen = kelvin(at: value.location.x)
                dragging = chosen
                pick(chosen)
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if dragging == chosen { dragging = nil }
                }
            })
        .accessibilityElement()
        .accessibilityLabel("White")
        .accessibilityValue("\(LightColor.whiteName(shown)), \(LightColor.kelvinText(shown))")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 250 : -250
            pick(min(max(shown + step, range.lowerBound), range.upperBound))
        }
    }

    /// The kelvin under a point, to the nearest 50.
    private func kelvin(at x: CGFloat) -> Int {
        let fraction = min(max(Double(x / width), 0), 1)
        let raw = Double(range.lowerBound) + span * fraction
        return min(max(Int((raw / 50).rounded()) * 50, range.lowerBound), range.upperBound)
    }
}
