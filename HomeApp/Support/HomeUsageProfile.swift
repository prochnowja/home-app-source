import SwiftUI

#if DEBUG
/// `-sampleHomeUsageProfile` (debug, with `-sampleHome`; P3d): opens Home Usage from Rooms and goes
/// through it by itself, the same way every time, measuring the main thread: how long each pass of its
/// run loop took (drawing included), the processor time it used, and how often each view's body ran.
/// Writes counts and times to `HomeUsageProfile.txt` in the app's Documents; nothing about a home.
/// Best with `-sampleLargeHome -sampleHomeUsageDays 1`, in an optimized build.
@MainActor
final class HomeUsageProfile {
    enum Step {
        case open, range(HomeUsageRange), kind(HomeUsageKind), nextPart, nextLights, square((row: Int, hour: Int)?), trend(Int?), hour(Int?), type(HomeUsageType), nextReading, reading(HomeUsageReading), fan(Bool?), airRoom(Bool), changes(HomeUsageShownChanges?), lightRoom(Bool), light
    }

    static let isOn = ProcessInfo.processInfo.arguments.contains("-sampleHomeUsageProfile")
    static let shared = HomeUsageProfile()
    static let step = Notification.Name("HomeUsageProfile.step")

    private var bodies: [String: Int] = [:]
    private var passes: [Double] = []
    /// The processor time of each pass, which other work on the computer doesn't stretch.
    private var busy: [Double] = []
    private var began: CFTimeInterval = 0, beganTime = 0.0
    private var report: [String] = []
    private var frames: [Double] = []

    /// A view's body ran.
    static func body(_ name: String) {
        guard isOn else { return }
        shared.bodies[name, default: 0] += 1
    }

    private var window: UIWindow? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first }

    func run(rooms: [SampleHomeStore], library: UsageLibrary?) async {
        watch()
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func ticks(_ count: Int) async {
            // Readings arrive again, as a home's do.
            let ticking = rooms.filter { $0.room?.sensors.isEmpty == false }
            guard !ticking.isEmpty else { return }
            for index in 0..<count {
                ticking[index % ticking.count].sampleTick()
                await wait(0.4)
            }
        }
        await wait(3)
        await measure("Rooms, before opening (3 s)") { await wait(3) }
        await measure("Rooms, scroll") { await scroll() }
        await measure("Open") {
            send(.open)
            await wait(2.5)
        }
        await measure("Open, still (3 s)") { await wait(3) }
        await measure("12 accessory updates") { await ticks(12) }
        await measure("Scroll") { await scroll() }
        await measure("Scroll, 12 accessory updates") {
            async let updates: Void = ticks(12)
            await scroll()
            await updates
        }
        for range in [HomeUsageRange.week, .quarter, .month] {
            await measure("Switch to \(range.days) Days") {
                send(.range(range))
                await wait(2)
            }
        }
        await measure("Open 2 types") {
            for type in [HomeUsageType.lights, .doors] {
                send(.type(type))
                await wait(1)
            }
        }
        await measure("Open and close 3 hours") {
            for hour in [7, 18, 20] {
                send(.hour(hour))
                await wait(0.9)
                send(.hour(nil))
                await wait(0.8)
            }
        }
        await measure("Pick Lights") {
            send(.kind(.lights))
            await wait(1.5)
        }
        await measure("Cycle the squircle 3 times") {
            for _ in 0..<3 {
                send(.nextPart)
                await wait(1)
            }
        }
        await measure("Open and close 3 squares") {
            for hour in [7, 18, 20] {
                send(.square((row: 2, hour: hour)))
                await wait(0.9)
                send(.square(nil))
                await wait(0.8)
            }
        }
        await measure("Open and close 3 bars") {
            for bar in [1, 3, 5] {
                send(.trend(bar))
                await wait(0.9)
                send(.trend(nil))
                await wait(0.8)
            }
        }
        await measure("10 iCloud checks, nothing new") {
            for _ in 0..<10 {
                library?.sampleChecked(hasNewData: false)
                await wait(0.3)
            }
        }
        await measure("3 iCloud checks, new data") {
            for _ in 0..<3 {
                library?.sampleChecked(hasNewData: true)
                await wait(1.5)
            }
        }
        // Last, so the steps before it are the same as in older builds.
        await measure("Pick Air") {
            send(.kind(.air))
            await wait(1.5)
        }
        await measure("Cycle the reading 3 times") {
            for _ in 0..<3 {
                send(.nextReading)
                await wait(1)
            }
        }
        // Zones (F36).
        await measure("Air Quality to Zones and back 3 times") {
            for _ in 0..<3 {
                for reading in [HomeUsageReading.airQuality, .zones] {
                    send(.reading(reading))
                    await wait(1)
                }
            }
        }
        send(.reading(.zones))
        await wait(1)
        await measure("Fan On, Fan Off, All Hours in the home's Zones") {
            for state in [true, false, nil] {
                send(.fan(state))
                await wait(1)
            }
        }
        // The Air page (F63).
        await measure("Open and close 3 days of the air") {
            for bar in [1, 9, 25] {
                send(.trend(bar))
                await wait(0.9)
                send(.trend(nil))
                await wait(0.8)
            }
        }
        await measure("Scroll the air") { await scroll() }
        await measure("Open and close a room's air") {
            for isOpen in [true, false] {
                send(.airRoom(isOpen))
                await wait(1)
            }
        }
        // Main and secondary lights (F41).
        send(.kind(.lights))
        await wait(1.5)
        await measure("Cycle the lights 3 times") {
            for _ in 0..<3 {
                send(.nextLights)
                await wait(1)
            }
        }
        // What changed (F50).
        await measure("Open and close the changes, then one, 3 times") {
            for _ in 0..<3 {
                for shown in [HomeUsageShownChanges.list, .change("")] {
                    send(.changes(shown))
                    await wait(1)
                    send(.changes(nil))
                    await wait(0.8)
                }
            }
        }
        // The Lights page (F50).
        send(.kind(.lights))
        await wait(1.5)
        await measure("Scroll the lights") { await scroll() }
        await measure("Open and close a room") {
            for isOpen in [true, false] {
                send(.lightRoom(isOpen))
                await wait(1)
            }
        }
        await measure("Open a light") {
            send(.light)
            await wait(2)
        }
        await measure("Scroll the light") { await scroll() }
        // The Doors page (F54), with the most bars.
        send(.kind(.doors))
        await wait(1.5)
        for range in [HomeUsageRange.month, .quarter] {
            await measure("Doors, switch to \(range.days) Days") {
                send(.range(range))
                await wait(2)
            }
        }
        await measure("Scroll the doors' 90 days") { await scroll() }
        await measure("Cycle the doors 3 times") {
            for _ in 0..<3 {
                send(.nextPart)
                await wait(1)
            }
        }
        report.append("Window \(window?.bounds.size ?? .zero)")
        report.append("Done")
        save()
    }

    private func send(_ step: Step) { NotificationCenter.default.post(name: Self.step, object: step) }

    private func measure(_ name: String, _ action: () async -> Void) async {
        (bodies, passes, busy, frames) = ([:], [], [], [])
        let cpu = Self.mainThreadTime()
        await action()
        let used = Self.mainThreadTime() - cpu
        let late = passes.filter { $0 > 0.033 }
        report.append("\(name): main thread \(Self.ms(used)), busiest pass \(Self.ms(busy.max() ?? 0)), passes over 33 ms \(busy.count { $0 > 0.033 }), over 16 ms \(busy.count { $0 > 0.016 })"
            + "; by the clock longest \(Self.ms(passes.max() ?? 0)), over 33 ms \(late.count)"
            + (frames.isEmpty ? "" : ", frames \(frames.count), late frames \(frames.count { $0 > 0.034 })")
            + " | " + bodies.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
        save()
    }

    private func save() {
        try? report.joined(separator: "\n").write(to: .documentsDirectory.appending(path: "HomeUsageProfile.txt"), atomically: true, encoding: .utf8)
    }

    /// From when the main thread wakes until it has nothing left to do, Core Animation's commit too.
    private func watch() {
        let woke = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, -2_000_001) { _, _ in
            MainActor.assumeIsolated { (self.began, self.beganTime) = (CACurrentMediaTime(), Self.mainThreadTime()) }
        }
        let rests = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in
            MainActor.assumeIsolated {
                if self.began > 0 {
                    self.passes.append(CACurrentMediaTime() - self.began)
                    self.busy.append(Self.mainThreadTime() - self.beganTime)
                }
                self.began = 0
            }
        }
        for observer in [woke, rests] { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    /// Down and back up, 2.5 seconds each way.
    private func scroll() async {
        // What's in front: the sheet, or the screen on top of the stack.
        var controller = window?.rootViewController
        while let next = controller?.presentedViewController { controller = next }
        func stacks(_ controller: UIViewController) -> [UINavigationController] {
            // Only the tab that shows.
            if let tabs = controller as? UITabBarController { return tabs.selectedViewController.map(stacks) ?? [] }
            return ((controller as? UINavigationController).map { [$0] } ?? []) + controller.children.flatMap(stacks)
        }
        let front = controller.flatMap { stacks($0).last?.topViewController ?? $0 }?.view
        func scrollViews(_ view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        guard let front = front.map(scrollViews)?.first(where: { $0.bounds.width > 300 && $0.bounds.height > 300 }) else {
            report.append("Nothing scrolls")
            return
        }
        // Room to scroll where all of it fits, as in portrait: the same views move either way.
        front.contentInset.bottom += 500
        defer { front.contentInset.bottom -= 500 }
        let top = -front.adjustedContentInset.top
        let bottom = max(front.contentSize.height - front.bounds.height + front.adjustedContentInset.bottom, top + 300)
        let mover = Mover { [weak self] elapsed, gap in
            self?.frames.append(gap)
            let there = elapsed.truncatingRemainder(dividingBy: 5) / 2.5
            front.contentOffset.y = top + (bottom - top) * (there < 1 ? there : 2 - there)
        }
        mover.start()
        try? await Task.sleep(for: .seconds(5))
        mover.stop()
        front.contentOffset.y = top
        report.append("(scrolled \(Int(bottom - top)) points)")
    }

    private final class Mover: NSObject {
        let move: (Double, Double) -> Void
        var link: CADisplayLink?
        var first: CFTimeInterval = 0, last: CFTimeInterval = 0

        init(_ move: @escaping (Double, Double) -> Void) { self.move = move }

        func start() {
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        func stop() { link?.invalidate() }

        @objc private func tick(_ link: CADisplayLink) {
            if first == 0 { (first, last) = (link.timestamp, link.timestamp) }
            move(link.timestamp - first, link.timestamp - last)
            last = link.timestamp
        }
    }

    private static func ms(_ seconds: Double) -> String { "\((seconds * 1000).formatted(.number.precision(.fractionLength(0)).grouping(.never))) ms" }

    private static func mainThreadTime() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
}

extension View {
    /// Does a step of `-sampleHomeUsageProfile`; nothing otherwise.
    @ViewBuilder func homeUsageStep(_ action: @escaping (HomeUsageProfile.Step) -> Void) -> some View {
        if HomeUsageProfile.isOn {
            onReceive(NotificationCenter.default.publisher(for: HomeUsageProfile.step)) { note in
                if let step = note.object as? HomeUsageProfile.Step { action(step) }
            }
        } else { self }
    }
}
#endif
