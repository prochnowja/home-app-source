import Foundation
import Observation

// 27 - Button and Remote Popovers: which press a finger on a key makes, and running what it starts.

/// One key's presses: a tap, a double tap or a hold, as the real button tells them apart. A tap is
/// immediate unless a double press is set up and on; then it waits a moment for a second one.
@MainActor
@Observable
final class RemoteKeyPress {
    /// A hold, while the finger is still down.
    static let hold: Duration = .milliseconds(500)
    /// How long a tap waits for a second one.
    static let second: Duration = .milliseconds(300)
    /// The button's own action can come just after its press ends.
    static let settle: Duration = .milliseconds(100)

    typealias Fire = @MainActor (AutomationDraft.ButtonPress) -> Void

    /// This press was a hold, so its end isn't a tap.
    private(set) var held = false
    @ObservationIgnored private var holding: Task<Void, Never>?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// The finger came down again while a tap waited: the two are a double tap once it lifts.
    @ObservationIgnored private var isSecond = false
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// The finger is down on the key.
    func down(_ fire: @escaping Fire) {
        settling?.cancel()
        settling = nil
        holding?.cancel()
        if waiting != nil {
            stopWaiting()
            isSecond = true
        }
        // Back on the key right after sliding off a hold: still that hold.
        guard !held else { return }
        holding = Task {
            do {
                try await sleep(Self.hold)
                try Task.checkCancellation()
                held = true
                // The tap before it was a press of its own after all.
                if isSecond {
                    isSecond = false
                    fire(.single)
                }
                fire(.long)
            } catch {}
        }
    }

    /// The key's action: the finger lifted on it. The quickest taps come without `down`.
    func tap(waits: Bool, _ fire: @escaping Fire) {
        stopHolding()
        guard !held else { return }
        if isSecond || waiting != nil {
            stopWaiting()
            isSecond = false
            fire(.double)
        } else if waits {
            waiting = Task {
                do {
                    try await sleep(Self.second)
                    try Task.checkCancellation()
                    waiting = nil
                    fire(.single)
                } catch {}
            }
        } else {
            fire(.single)
        }
    }

    /// The finger lifted, slid off, or began to scroll.
    func up(_ fire: @escaping Fire) {
        stopHolding()
        settling?.cancel()
        settling = Task {
            try? await sleep(Self.settle)
            guard !Task.isCancelled else { return }
            held = false
            // The second tap never came: the first one still counts.
            if isSecond {
                isSecond = false
                fire(.single)
            }
        }
    }

    /// The popover closed, or the key stopped pressing: a hold under way doesn't count. A tap
    /// already made still does.
    func stopHolding() {
        holding?.cancel()
        holding = nil
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }
}

/// Runs what a remote's keys start, and keeps what went wrong until a later press works.
@MainActor
@Observable
final class RemoteRunner {
    struct Failure: Equatable {
        var automations: [String]
        /// The devices that didn't respond; empty when HomeKit didn't say.
        var devices: [String]

        var warning: AccessoryWarning {
            .failed(String(localized: "Couldn’t Run \(automations.formatted(.list(type: .and)))"),
                    detail: devices.isEmpty ? String(localized: "HomeKit didn’t say why. Try it again.")
                        : String(localized: "\(devices.formatted(.list(type: .and))) didn’t respond."))
        }
    }

    /// How long a key's icon stays lit after a press.
    static let glow: Duration = .milliseconds(1200)

    private(set) var failure: Failure?
    /// The buttons whose icon is lit.
    private(set) var lit: Set<String> = []
    /// Every press that ran something, for the haptic.
    private(set) var runs = 0
    @ObservationIgnored private var glows: [String: Int] = [:]
    /// The press `failure` came from: an older press that ends later doesn't clear it.
    @ObservationIgnored private var failedRun = 0
    @ObservationIgnored private let sleep: @MainActor (Duration) async throws -> Void

    init(sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Runs every automation the press starts, all at once and each on its own.
    @discardableResult
    func press(_ press: AutomationDraft.ButtonPress, on key: RemoteKey,
               run: @escaping @MainActor (String) async -> AutomationRunResult) -> Task<Void, Never>? {
        let automations = key.runs(press)
        guard !automations.isEmpty else { return nil }
        runs += 1
        let ticket = runs
        glow(key.id, ticket: ticket)
        return Task {
            let results = automations.map { automation in (automation.name, Task { await run(automation.id) }) }
            var names: [String] = [], devices: Set<String> = [], ran = false
            for (name, result) in results {
                switch await result.value {
                case .ran: ran = true
                case .refused: break
                case .failed(let missing):
                    names.append(name)
                    devices.formUnion(missing)
                }
            }
            if !names.isEmpty {
                guard ticket >= failedRun else { return }
                failedRun = ticket
                failure = Failure(automations: names, devices: devices.sorted())
            } else if ran, ticket > failedRun {
                failure = nil
            }
        }
    }

    private func glow(_ id: String, ticket: Int) {
        lit.insert(id)
        glows[id] = ticket
        Task {
            try? await sleep(Self.glow)
            if glows[id] == ticket { lit.remove(id) }
        }
    }
}
