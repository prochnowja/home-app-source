import SwiftUI

struct ThermostatPopover: View {
    let thermostats: [RoomThermostat]
    let thermostat: RoomThermostat
    @Binding var selection: String?
    let readings: [SensorReading]
    let store: any HomeStore

    @State private var updating = false
    @State private var failedChange: RoomThermostat.Change?
    @State private var showingReadings = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Automations › under its controls, as on every device's popover (31), then Remove from
        // Apple Home (item 4) last.
        DevicePopoverPages(source: .service(id: thermostat.id, name: thermostat.name),
                           removal: store.accessoryRemoval(for: .service(thermostat.id))) {
            ViewThatFits(in: .vertical) {
                content
                ScrollView {
                    content
                }
                .frame(maxHeight: 390)
            }
        }
        .popoverContent(width: 380, padding: 24, fitsHeight: false)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            AccessoryPopoverHeader(name: thermostat.name, systemImage: "thermometer.medium",
                                   color: thermostat.activityColor, tint: thermostat.activityTint,
                                   active: thermostat.isRunning, status: thermostat.status, large: true)

            if thermostats.count > 1 {
                Picker("Thermostat", selection: Binding(get: { thermostat.id }, set: { selection = $0 })) {
                    ForEach(thermostats) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .disabled(updating)
            }

            if thermostat.reachable {
                modeControl.disabled(updating)
                if !thermostat.visibleTargets.isEmpty {
                    if let bounds = thermostat.sliderBounds {
                        ThermostatSlider(thermostat: thermostat, bounds: bounds, updating: updating, update: update)
                            .id(thermostat.id)
                    } else {
                        fallbackTargets
                    }
                } else if let current = thermostat.currentTemperature {
                    LabeledContent("Current", value: RoomThermostat.temperature(current))
                }
            }
            if updating { ProgressView("Updating Thermostat") }
            if let failedChange {
                HStack {
                    Text("Couldn’t Update Thermostat").foregroundStyle(Theme.warning)
                    Spacer()
                    Button("Retry") { update(failedChange) }
                        .disabled(!canRetry(failedChange))
                }
            }

            if !readings.isEmpty {
                Divider()
                DisclosureGroup("Readings & Sources", isExpanded: $showingReadings) {
                    SensorReadingDetails(readings: readings, store: store)
                        .padding(.top, 12)
                }
            }
        }
        .onChange(of: thermostat.id) { failedChange = nil }
    }

    @ViewBuilder private var modeControl: some View {
        if thermostat.availableModes.isEmpty {
            LabeledContent("Mode", value: thermostat.mode?.label ?? String(localized: "Unknown"))
        } else {
            let modes = Picker("Mode", selection: Binding<RoomThermostat.Mode?>(
                get: { thermostat.mode },
                set: { if let mode = $0, mode != thermostat.mode { update(.mode(mode)) } }
            )) {
                if thermostat.mode == nil {
                    Text("Unknown").tag(nil as RoomThermostat.Mode?)
                } else if let mode = thermostat.mode, !thermostat.availableModes.contains(mode) {
                    Text(mode.label).tag(Optional(mode)).disabled(true)
                }
                ForEach(thermostat.availableModes, id: \.self) { mode in
                    Text(mode.label).tag(Optional(mode))
                }
            }
            if typeSize >= .xxxLarge || thermostat.mode == nil {
                modes.pickerStyle(.menu)
            } else {
                modes.pickerStyle(.segmented)
            }
        }
    }

    private var fallbackTargets: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current = thermostat.currentTemperature {
                LabeledContent("Current", value: RoomThermostat.temperature(current))
            }
            ForEach(thermostat.visibleTargets, id: \.self) { target in
                if let setpoint = thermostat.targets[target] {
                    if setpoint.writable {
                        Stepper {
                            targetLabel(target, setpoint)
                        } onIncrement: {
                            change(target, setpoint, direction: 1)
                        } onDecrement: {
                            change(target, setpoint, direction: -1)
                        }
                        .disabled(updating)
                    } else {
                        targetLabel(target, setpoint)
                    }
                }
            }
        }
    }

    private func targetLabel(_ target: RoomThermostat.Target, _ setpoint: RoomThermostat.Setpoint) -> some View {
        LabeledContent(target.label, value: RoomThermostat.temperature(setpoint.celsius))
    }

    private func change(_ target: RoomThermostat.Target, _ setpoint: RoomThermostat.Setpoint, direction: Double) {
        let next = setpoint.stepped(direction)
        if next != setpoint.celsius, thermostat.permits(target, value: next) { update(.target(target, next)) }
    }

    private func update(_ change: RoomThermostat.Change) {
        guard !updating, canRetry(change) else { return }
        updating = true
        failedChange = nil
        Task {
            if !(await store.updateThermostat(thermostat.id, change: change)) { failedChange = change }
            updating = false
        }
    }

    private func canRetry(_ change: RoomThermostat.Change) -> Bool {
        guard thermostat.reachable else { return false }
        switch change {
        case .mode(let mode): return mode != thermostat.mode && thermostat.availableModes.contains(mode)
        case .target(let target, let value):
            return thermostat.targets[target]?.celsius != value && thermostat.permits(target, value: value)
        }
    }
}

private struct ThermostatSlider: View {
    struct Edit {
        let target: RoomThermostat.Target
        var value: Double
    }

    let thermostat: RoomThermostat
    let bounds: ClosedRange<Double>
    let updating: Bool
    let update: (RoomThermostat.Change) -> Void
    @GestureState private var dragging = false
    @State private var edit: Edit?
    /// The dragged value stays on the handle until the write and its readback finish.
    @State private var sent = false
    @State private var markerWidth: CGFloat = 0

    private let handleSize: CGFloat = 22
    private let trackHeight: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { labels }
                VStack(alignment: .leading, spacing: 4) { labels }
            }
            markerAndTrack
        }
        .padding(12)
        .background(Theme.off, in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: dragging) { _, active in
            if !active, !sent { edit = nil }
        }
        .onChange(of: updating) { _, busy in
            if !busy { sent = false; edit = nil }
        }
        .onChange(of: thermostat.mode) { sent = false; edit = nil }
    }

    @ViewBuilder private var labels: some View {
        ForEach(thermostat.visibleTargets, id: \.self) { target in
            if let value = value(for: target) {
                let label = Text("\(target.label) \(RoomThermostat.temperature(value))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ink(for: target))
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, alignment: target == .cooling ? .trailing : .leading)
                if thermostat.targets[target]?.writable == true {
                    label.accessibilityLabel(target.label)
                        .accessibilityValue(RoomThermostat.temperature(value, spoken: true))
                        .accessibilityAdjustableAction { direction in
                            adjust(target, direction: direction)
                        }
                } else {
                    label
                }
            }
        }
    }

    private var markerAndTrack: some View {
        VStack(spacing: 0) {
            if let current = thermostat.currentTemperature, current.isFinite {
                let temperature = RoomThermostat.temperature(current)
                // Align the arrow to the reading. Keep the text inside the available width at the edges.
                Color.clear.frame(height: 0)
                    .overlay(alignment: .topLeading) {
                        GeometryReader { proxy in
                            let fraction = fraction(for: current)
                            Text("Current \(temperature)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .fixedSize()
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { markerWidth = $0 }
                                .offset(x: max(0, min(proxy.size.width - markerWidth,
                                                     handleSize / 2 + (proxy.size.width - handleSize) * fraction - markerWidth / 2)))
                        }
                    }
                    .accessibilityHidden(true)
                Text("Current \(temperature)")
                    .font(.caption.weight(.semibold))
                    .hidden()
                    .accessibilityHidden(true)
            }
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - handleSize)
                let location: (Double) -> CGFloat = { handleSize / 2 + width * fraction(for: $0) }
                let heat = value(for: .heating)
                let cool = value(for: .cooling)
                let target = value(for: .temperature)
                let start = heat.map(location) ?? handleSize / 2
                let end = (cool ?? target ?? heat).map(location) ?? start

                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(Theme.chipText.opacity(0.18))
                        .frame(width: width, height: trackHeight)
                        .position(x: proxy.size.width / 2, y: 24)
                    if end > start, target != nil || (heat != nil && cool != nil) {
                        Capsule()
                            .fill(target == nil ? Theme.chipText.opacity(0.62) : ink(for: .temperature).opacity(0.62))
                            .frame(width: end - start, height: trackHeight)
                            .position(x: (start + end) / 2, y: 24)
                    }
                    if let current = thermostat.currentTemperature, current.isFinite {
                        Image(systemName: "triangle.fill")
                            .font(.system(size: 7))
                            .rotationEffect(.degrees(180))
                            .position(x: location(current), y: 8)
                    }
                    ForEach(thermostat.visibleTargets, id: \.self) { item in
                        if let value = value(for: item) {
                            if thermostat.targets[item]?.writable == true {
                                Circle()
                                    .fill(Theme.surface)
                                    .overlay(Circle().strokeBorder(ink(for: item), lineWidth: 2))
                                    .frame(width: handleSize, height: handleSize)
                                    .position(x: location(value), y: 24)
                            } else {
                                Capsule()
                                    .fill(ink(for: item))
                                    .frame(width: 3, height: 16)
                                    .position(x: location(value), y: 24)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 7)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { drag in
                        edit = dragEdit(drag, width: width, location: location)
                    }
                    .onEnded { drag in
                        if let finalEdit = dragEdit(drag, width: width, location: location),
                           finalEdit.value != thermostat.targets[finalEdit.target]?.celsius,
                           thermostat.reachable, thermostat.permits(finalEdit.target, value: finalEdit.value) {
                            sent = true
                            edit = finalEdit
                            update(.target(finalEdit.target, finalEdit.value))
                        } else {
                            edit = nil
                        }
                    }, isEnabled: !updating && thermostat.visibleTargets.contains { thermostat.targets[$0]?.writable == true })
            }
            .frame(height: 44)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(thermostat.currentTemperature.map {
            String(localized: "Current \(RoomThermostat.temperature($0, spoken: true))")
        } ?? String(localized: "Current temperature unavailable"))
    }

    private func dragEdit(_ drag: DragGesture.Value, width: CGFloat, location: (Double) -> CGFloat) -> Edit? {
        let handles = thermostat.visibleTargets.filter { thermostat.targets[$0]?.writable == true }
        let closest = handles.min {
            distance(to: $0, x: drag.startLocation.x, location: location)
                < distance(to: $1, x: drag.startLocation.x, location: location)
        }
        guard abs(drag.translation.width) > abs(drag.translation.height), let closest,
              distance(to: closest, x: drag.startLocation.x, location: location) <= 22 else { return nil }
        let target = edit?.target ?? closest
        let requested = bounds.lowerBound
            + Double((drag.location.x - handleSize / 2) / width) * (bounds.upperBound - bounds.lowerBound)
        return thermostat.draggedValue(for: target, requested: requested).map { Edit(target: target, value: $0) }
    }

    private func distance(to target: RoomThermostat.Target, x: CGFloat, location: (Double) -> CGFloat) -> CGFloat {
        guard let value = thermostat.targets[target]?.celsius else { return .infinity }
        return abs(location(value) - x)
    }

    private func value(for target: RoomThermostat.Target) -> Double? {
        guard thermostat.visibleTargets.contains(target) else { return nil }
        if let edit, edit.target == target { return edit.value }
        return thermostat.targets[target]?.celsius
    }

    private func fraction(for value: Double) -> CGFloat {
        CGFloat(min(1, max(0, (value - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound))))
    }

    private func ink(for target: RoomThermostat.Target) -> Color {
        switch target {
        case .heating: Theme.over
        case .cooling: Theme.accent
        case .temperature: thermostat.mode == .heat ? Theme.over : Theme.accent
        }
    }

    private func adjust(_ target: RoomThermostat.Target, direction: AccessibilityAdjustmentDirection) {
        guard !updating, let setpoint = thermostat.targets[target] else { return }
        let value: Double
        switch direction {
        case .increment: value = setpoint.stepped(1)
        case .decrement: value = setpoint.stepped(-1)
        @unknown default: return
        }
        if value != setpoint.celsius, thermostat.permits(target, value: value) { update(.target(target, value)) }
    }
}

extension RoomThermostat {
    var tileTarget: String {
        guard reachable, mode != .off else { return status }
        let values = visibleTargets.compactMap { target in
            targets[target].map { Self.temperature($0.celsius) }
        }
        if values.count == 2 { return values.joined(separator: "–") }
        guard let value = values.first else { return status }
        switch visibleTargets.first {
        case .heating: return String(localized: "Heat to \(value)")
        case .cooling: return String(localized: "Cool to \(value)")
        default: return String(localized: "Target \(value)")
        }
    }

    var status: String {
        guard reachable else { return String(localized: "No Response") }
        if mode == .off { return String(localized: "Off") }
        switch activity {
        case .heat: return String(localized: "Heating")
        case .cool: return String(localized: "Cooling")
        case .off: return String(localized: "Idle")
        default: return String(localized: "Unknown")
        }
    }

    var isRunning: Bool { reachable && mode != .off && (activity == .heat || activity == .cool) }

    var activityColor: Color {
        guard isRunning else { return Theme.chipText }
        return activity == .heat ? Theme.over : Theme.accent
    }

    var activityTint: Color {
        guard isRunning else { return Theme.off }
        return activity == .heat ? Theme.overBackground : Theme.accent.opacity(0.14)
    }

    static func temperature(_ celsius: Double, spoken: Bool = false) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: spoken ? .wide : .narrow, usage: .weather,
                                    numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
}

extension RoomThermostat.Mode {
    var label: String {
        switch self {
        case .off: String(localized: "Off")
        case .heat: String(localized: "Heat")
        case .cool: String(localized: "Cool")
        case .auto: String(localized: "Auto")
        }
    }
}

extension RoomThermostat.Target {
    var label: String {
        switch self {
        case .temperature: String(localized: "Target")
        case .heating: String(localized: "Heat To")
        case .cooling: String(localized: "Cool To")
        }
    }
}

