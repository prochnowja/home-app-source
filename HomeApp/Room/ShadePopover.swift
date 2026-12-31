import Observation
import SwiftUI

// 25 - Shade Popover (a window you drag): the
// name and position, warning icons at the top right only while something is wrong, the window with
// up and down arrows beside it, then the same rows as every device's popover.

struct ShadePopover: View {
    let fixture: RoomFixture
    let store: any HomeStore
    var removal: AccessoryRemoval?
    /// Opens a warning's popover by itself, for screenshots and tests.
    var opensWarning: AccessoryWarning.Kind?

    @State private var writer = ShadeWriter()
    /// The position under the finger; back to nil when the drag ends or is cancelled.
    @GestureState private var dragged: Int?

    var body: some View {
        // Scrolls only where it doesn't fit (large text, or the icon near the middle of an iPhone).
        ScrollView {
            DevicePopoverPages(source: .service(id: fixture.id, name: fixture.name), removal: removal) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 8) {
                        AccessoryPopoverTitle(name: fixture.name, status: ShadeLogic.status(fixture, dragged: dragged), large: true)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        AccessoryWarnings(warnings: ShadeLogic.warnings(fixture, failed: writer.failed), opens: opensWarning)
                    }
                    HStack(spacing: 10) {
                        window
                        VStack(spacing: 8) {
                            arrow(to: 100)
                            arrow(to: 0)
                        }
                        .frame(width: 60)
                    }
                    .frame(height: ShadeWindow.height)
                }
            }
            .popoverContent(width: 380, padding: 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationCompactAdaptation(.popover)
        .onChange(of: fixture.state) { writer.reported() }
        .task {
            // `-sampleShade failed` (debug): one move that doesn't work.
            guard SampleHomeStore.ShadeState.chosen == .failed else { return }
            try? await Task.sleep(for: .milliseconds(600))
            move(to: 100)
        }
    }

    // MARK: The window

    private var window: some View {
        ShadeWindow(position: dragged ?? fixture.state, mark: dragged == nil ? ShadeLogic.mark(fixture, asked: writer.asked) : nil,
                    follows: dragged == nil)
            .opacity(fixture.reachable ? 1 : 0.45)
            .contentShape(.rect)
            .gesture(drag, isEnabled: fixture.reachable && fixture.writable)
            .sensoryFeedback(.selection, trigger: dragged) { _, new in new.map(LightLevels.isStop) ?? false }
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue(windowValue)
            .accessibilityAdjustableAction { direction in
                guard let now = ShadeLogic.goal(fixture, asked: writer.asked) else { return }
                switch direction {
                case .increment: move(to: ShadeLogic.adjusted(now, up: true, step: fixture.positionStep))
                case .decrement: move(to: ShadeLogic.adjusted(now, up: false, step: fixture.positionStep))
                @unknown default: break
                }
            }
            .disabled(!fixture.reachable || !fixture.writable)
    }

    private var windowValue: String {
        guard fixture.reachable else { return String(localized: "No Response") }
        return (writer.asked ?? fixture.state).map(ShadeLogic.word) ?? String(localized: "Unknown")
    }

    /// Up or down anywhere on the window; it writes once, when the drag ends.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($dragged) { value, dragged, _ in dragged = position(at: value.location.y) }
            .onEnded { move(to: position(at: $0.location.y)) }
    }

    private func position(at y: CGFloat) -> Int {
        ShadeLogic.snap(ShadeWindow.raw(at: y), step: fixture.positionStep)
    }

    // MARK: The arrows

    private func arrow(to target: Int) -> some View {
        let role = ShadeLogic.arrow(to: target, fixture, asked: writer.asked)
        let label: LocalizedStringKey = role == .stop ? "Stop" : target == 100 ? "Open" : "Close"
        return Button {
            if role == .stop { writer.stop(fixture, store: store) } else { move(to: target) }
        } label: {
            Image(systemName: role == .stop ? "stop.fill" : target == 100 ? "chevron.up" : "chevron.down")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(role == .stop ? AnyShapeStyle(Theme.switchInk) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(role == .stop ? Theme.switchFill : Theme.off, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(role == .off ? 0.45 : 1)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(role == .off || role == .stop && writer.stopping)
        .accessibilityLabel(Text(label))
    }

    private func move(to target: Int) {
        writer.move(fixture, to: target, store: store)
    }
}

/// The window: glass in a frame, the shade hanging from the top, and an accent line where it's going.
private struct ShadeWindow: View {
    static let height: CGFloat = 176
    private static let frame: CGFloat = 5
    private static var glass: CGFloat { height - frame * 2 }

    /// nil draws no shade: its position isn't known.
    let position: Int?
    let mark: Int?
    /// Eases to each reported position; off while a finger moves it.
    let follows: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A height in the window as a position, before it's snapped.
    static func raw(at y: CGFloat) -> Double {
        Double(100 - (y - frame) / glass * 100)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Theme.switchFill
            Theme.windowFrame.frame(width: 3)
            if let position {
                // Fully open, its hem still shows at the top.
                Theme.shadeCloth
                    .overlay(alignment: .bottom) {
                        Theme.shadeHem.frame(height: 5)
                            .overlay { Capsule().fill(Theme.surface).frame(width: 30, height: 2) }
                    }
                    .frame(height: max(10, Self.glass * CGFloat(100 - position) / 100))
                    .animation(follows && !reduceMotion ? .easeOut(duration: 0.3) : nil, value: position)
            }
            if let mark {
                Capsule().fill(Theme.accent)
                    .frame(height: 3)
                    .padding(.horizontal, 6)
                    .offset(y: min(max(Self.glass * CGFloat(100 - mark) / 100, 3), Self.glass - 3) - 1.5)
            }
        }
        .frame(height: Self.glass)
        .padding(Self.frame)
        .background(Theme.windowFrame)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}

/// A shade's writes (25). One goes out at a time; a newer position asked for meanwhile goes next,
/// and only the last one. Stop doesn't wait.
@MainActor
@Observable
final class ShadeWriter {
    nonisolated enum Request: Equatable, Sendable {
        case move(Int), stop
    }

    /// The position asked for, until the shade has had a moment to report it.
    private(set) var asked: Int?
    /// The last thing that failed; gone at the next one that works, or when the shade moves (24).
    private(set) var failed: Request?
    private(set) var stopping = false
    @ObservationIgnored private var writing = false
    /// The last position sent; Stop clears it, so the same one asked for again goes out again.
    @ObservationIgnored private var sent: Int?
    @ObservationIgnored private let hold: Duration

    init(hold: Duration = .seconds(3)) {
        self.hold = hold
    }

    @discardableResult
    func move(_ shade: RoomFixture, to target: Int, store: any HomeStore) -> Task<Void, Never>? {
        guard shade.permits(target), ShadeLogic.goal(shade, asked: asked) != target else { return nil }
        asked = target
        guard !writing else { return nil }
        writing = true
        sent = nil
        return Task {
            while let next = asked, next != sent {
                sent = next
                if await store.updateFixture(shade.id, target: next) {
                    failed = nil
                } else if asked == next, sent == next {
                    failed = .move(next)
                    asked = nil
                }
            }
            writing = false
            try? await Task.sleep(for: hold)
            if !writing, asked == sent { asked = nil }
        }
    }

    @discardableResult
    func stop(_ shade: RoomFixture, store: any HomeStore) -> Task<Void, Never>? {
        guard !stopping else { return nil }
        asked = nil
        sent = nil
        stopping = true
        return Task {
            failed = await store.holdFixture(shade.id) ? nil : .stop
            stopping = false
        }
    }

    /// The shade's position changed, so what failed before is past.
    func reported() {
        failed = nil
    }
}
