import Foundation

nonisolated struct RoomThermostat: Identifiable, Equatable, Sendable {
    enum Mode: Int, CaseIterable, Sendable {
        case off = 0, heat = 1, cool = 2, auto = 3
    }

    enum Target: CaseIterable, Sendable {
        case temperature, heating, cooling
    }

    enum Change: Sendable {
        case mode(Mode)
        case target(Target, Double)
    }

    struct Setpoint: Equatable, Sendable {
        var celsius: Double
        var bounds: ClosedRange<Double>?
        var step: Double = 0.5
        var writable: Bool = true

        func stepped(_ direction: Double) -> Double {
            fitted(celsius + direction * step)
        }

        func fitted(_ value: Double) -> Double {
            let origin = bounds?.lowerBound ?? 0
            let rounded = origin + ((value - origin) / step).rounded() * step
            guard let bounds else { return rounded }
            return min(max(rounded, bounds.lowerBound), bounds.upperBound)
        }
    }

    let id: String
    let name: String
    var reachable: Bool
    var mode: Mode?
    var activity: Mode?
    var availableModes: [Mode] = []
    var currentTemperature: Double?
    var targets: [Target: Setpoint] = [:]

    var visibleTargets: [Target] {
        switch mode {
        case .off: []
        case .auto: [.heating, .cooling].filter { targets[$0] != nil }
        default: targets[.temperature] == nil ? [] : [.temperature]
        }
    }

    var sliderBounds: ClosedRange<Double>? {
        let targets = visibleTargets
        let bounds = targets.compactMap { self.targets[$0]?.bounds }
        guard bounds.count == targets.count, let lower = bounds.map(\.lowerBound).min(),
              let upper = bounds.map(\.upperBound).max(), lower.isFinite, upper.isFinite, lower < upper else { return nil }
        return lower...upper
    }

    /// Stop a dragged handle at the last supported value before the other threshold.
    func draggedValue(for target: Target, requested: Double) -> Double? {
        guard requested.isFinite, let setpoint = targets[target] else { return nil }
        let fitted = setpoint.fitted(requested)
        if permits(target, value: fitted) { return fitted }
        let other: Target
        switch target {
        case .heating: other = .cooling
        case .cooling: other = .heating
        case .temperature: return nil
        }
        guard let threshold = targets[other]?.celsius else { return nil }
        let origin = setpoint.bounds?.lowerBound ?? 0
        let index = (threshold - origin) / setpoint.step
        let adjacent = target == .heating ? ceil(index) - 1 : floor(index) + 1
        let direction = target == .heating ? -1.0 : 1.0
        let candidate = setpoint.fitted(origin + adjacent * setpoint.step)
        if permits(target, value: candidate) { return candidate }
        let next = setpoint.fitted(origin + (adjacent + direction) * setpoint.step)
        return permits(target, value: next) ? next : nil
    }

    func permits(_ target: Target, value: Double) -> Bool {
        guard reachable, value.isFinite, visibleTargets.contains(target), targets[target]?.writable == true else { return false }
        // Treat floating-point representations of the same temperature as equal.
        let tolerance = 1e-9
        switch target {
        case .temperature: return true
        case .heating: return targets[.cooling].map { $0.celsius - value > tolerance } ?? true
        case .cooling: return targets[.heating].map { value - $0.celsius > tolerance } ?? true
        }
    }
}
