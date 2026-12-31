@preconcurrency import AVFoundation
import SwiftUI
import UIKit

// 15 - Match Lights, the scan screen: the camera's view
// of the wall with a ring per light, and beside it (below it on iPhone) a panel with the step,
// what's happening, Match To, a row per light, and the step's buttons.

/// Opens Match Lights over the screen for a group, from its settings popover.
extension View {
    func lightMatchCover(device: Device?, isPresented: Binding<Bool>) -> some View {
        modifier(LightMatchCover(device: device, isPresented: isPresented))
    }
}

private struct LightMatchCover: ViewModifier {
    let device: Device?
    @Binding var isPresented: Bool
    @Environment(\.lightColorActions) private var actions

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented) {
            if let device, let actions {
                MatchLightsScreen {
                    LightMatchSession(device: device, source: WallCamera(),
                                      writer: LightMatchWriter(write: actions.write, saveScene: actions.saveScene))
                }
            }
        }
    }
}

/// The screen: makes its session once, keeps the screen awake while it's open, and stops a scan
/// (putting the lights back) if the app goes to the background.
struct MatchLightsScreen: View {
    let makeSession: () -> LightMatchSession
    /// Debug screenshots: run the scan on its own up to this step.
    var autoRun: AutoRun?

    enum AutoRun: String { case find, match, done }

    @State private var session: LightMatchSession?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let session {
                MatchLightsView(session: session) { close(session) }
            } else {
                Color.black
            }
        }
        .task {
            guard session == nil else { return }
            let session = makeSession()
            self.session = session
            UIApplication.shared.isIdleTimerDisabled = true
            await session.prepare()
            await run(session)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let session { Task { await session.close() } }
        }
        .onChange(of: scenePhase) { _, phase in
            guard let session else { return }
            switch phase {
            case .background:
                // A few seconds to put the lights back before the app is suspended.
                let task = UIApplication.shared.beginBackgroundTask(withName: "Match Lights")
                Task {
                    await session.appWillLeave()
                    UIApplication.shared.endBackgroundTask(task)
                }
            case .active:
                Task { await session.appDidReturn() }
            default:
                break
            }
        }
    }

    private func close(_ session: LightMatchSession) {
        Task {
            await session.close()
            dismiss()
        }
    }

    private func run(_ session: LightMatchSession) async {
        guard let autoRun else { return }
        session.startScan()
        while session.phase == .finding { try? await Task.sleep(for: .milliseconds(100)) }
        guard autoRun != .find, session.phase == .found else { return }
        session.target = .member(VirtualWall.rightID)
        session.updateGoal()
        session.startMatch()
    }
}

struct MatchLightsView: View {
    @Bindable var session: LightMatchSession
    let close: () -> Void

    @State private var bridge = PreviewBridge()

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 700
            if wide {
                HStack(spacing: 0) {
                    wall
                    Divider()
                    MatchLightsPanel(session: session)
                        .frame(width: 360)
                }
            } else {
                VStack(spacing: 0) {
                    wall
                        .frame(height: geometry.size.height * 0.42)
                    MatchLightsPanel(session: session)
                }
            }
        }
        .background(Theme.surface)
    }

    // MARK: The wall

    private var wall: some View {
        ZStack {
            Color.black
            preview
            WallRings(session: session, bridge: bridge)
        }
        .overlay(alignment: .top) { topBar }
        .clipped()
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(edges: [.top, .bottom, .leading])
    }

    @ViewBuilder private var preview: some View {
        if let camera = session.source as? WallCamera {
            if session.cameraReady {
                WallCameraPreview(engine: camera.engine, bridge: bridge)
            }
        } else if let virtual = session.source as? VirtualWallSource {
            VirtualWallPreview(source: virtual)
        }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            Label {
                Text(session.pillText)
            } icon: {
                Circle()
                    .fill(session.isRunning || session.phase == .found ? Color(light: 0xFFD60A, dark: 0xFFD60A) : .white.opacity(0.6))
                    .frame(width: 8, height: 8)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            Spacer(minLength: 12)
            Button(session.exitTitle, action: close)
                .buttonStyle(.glass)
                .disabled(session.restoring)
        }
        .padding(.horizontal, 16)
        .safeAreaPadding(.top)
        .padding(.top, 12)
    }
}

// MARK: Rings

/// A ring per light on its patch of wall: the target's in yellow, a dot of the measured color
/// inside, its name under it. While the spots are found they can be dragged.
private struct WallRings: View {
    let session: LightMatchSession
    let bridge: PreviewBridge

    var body: some View {
        GeometryReader { geometry in
            let _ = bridge.revision
            ZStack {
                ForEach(session.members) { member in
                    if let spot = session.spots[member.id], let point = point(for: spot, in: geometry.size) {
                        ring(member)
                            .position(point)
                            .gesture(drag(member.id, size: geometry.size), isEnabled: session.phase == .found)
                    }
                }
            }
            .coordinateSpace(.named("wall"))
        }
    }

    private func ring(_ member: MatchMember) -> some View {
        let isTarget = session.target == .member(member.id)
        let dot = session.latest[member.id].map { Color(rgb: $0.display) } ?? .clear
        return Circle()
            .strokeBorder(isTarget ? Color(light: 0xFFD60A, dark: 0xFFD60A) : .white, lineWidth: 2.5)
            .frame(width: 46, height: 46)
            .overlay { Circle().fill(dot).frame(width: 18, height: 18).overlay { Circle().stroke(.white, lineWidth: 1.5) } }
            .shadow(color: .black.opacity(0.4), radius: 1)
            .contentShape(.circle.inset(by: -10))
            .overlay(alignment: .top) {
                Text(isTarget ? String(localized: "\(member.name) · Target") : member.name)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.7), in: .capsule)
                    .fixedSize()
                    .offset(y: 52)
            }
            .opacity(session.found.contains(member.id) || session.phase == .finding ? 1 : 0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isTarget ? Text("\(member.name), target spot") : Text("\(member.name) spot"))
    }

    private func drag(_ id: String, size: CGSize) -> some Gesture {
        DragGesture(coordinateSpace: .named("wall"))
            .onChanged { value in
                if let spot = spot(for: value.location, in: size) { session.moveSpot(id, to: spot) }
            }
            .onEnded { _ in
                Task { await session.refreshReadings() }
            }
    }

    private func point(for spot: SpotPoint, in size: CGSize) -> CGPoint? {
        if session.source is WallCamera { return bridge.viewPoint(for: spot) }
        return CGPoint(x: spot.x * size.width, y: spot.y * size.height)
    }

    private func spot(for point: CGPoint, in size: CGSize) -> SpotPoint? {
        if session.source is WallCamera { return bridge.spot(for: point) }
        guard size.width > 0, size.height > 0 else { return nil }
        return SpotPoint(x: point.x / size.width, y: point.y / size.height)
    }
}

// MARK: Panel

private struct MatchLightsPanel: View {
    @Bindable var session: LightMatchSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(session.title)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    StepBar(step: session.stepIndex)
                    Text(session.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if session.showsTarget { targetPicker }
                    VStack(spacing: 0) {
                        ForEach(session.members) { member in
                            Divider()
                            MemberRow(session: session, member: member)
                        }
                    }
                    if session.phase == .done { nudges }
                    if !session.failures.isEmpty { FailedChip(names: session.failures) }
                    if session.sceneFailed {
                        Text("HomeKit didn't save the scene. Try again.")
                            .font(.footnote)
                            .foregroundStyle(Theme.over)
                    }
                }
                .padding(18)
            }
            .scrollBounceBehavior(.basedOnSize)
            buttons
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .padding(.top, 8)
        }
        .background(Theme.surface)
    }

    private var targetPicker: some View {
        LabeledContent("Match To") {
            Picker("Match To", selection: $session.target) {
                ForEach(session.members) { member in
                    Text(member.name).tag(MatchTarget.member(member.id))
                }
                Text("Average of All").tag(MatchTarget.average)
                if session.canWarmWhite { Text("Warm White 2700K").tag(MatchTarget.warmWhite) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
        .font(.subheadline)
        .disabled(!(session.phase == .ready || session.phase == .found))
        .onChange(of: session.target) { session.updateGoal() }
    }

    private var nudges: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Still looks off to your eye? Nudge a light.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(session.members) { member in
                HStack(spacing: 6) {
                    Text(member.name)
                        .font(.subheadline)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    nudgeButton(member, .warmer, "Warmer", "flame")
                    nudgeButton(member, .cooler, "Cooler", "snowflake")
                    nudgeButton(member, .dimmer, "Dimmer", "sun.min")
                    nudgeButton(member, .brighter, "Brighter", "sun.max")
                }
            }
        }
        .padding(.top, 4)
    }

    private func nudgeButton(_ member: MatchMember, _ nudge: MatchNudge, _ title: LocalizedStringKey, _ symbol: String) -> some View {
        let setting = session.current[member.id]
        let changes = setting.map { LightMatcher.nudged($0, member, nudge) != $0 } ?? false
        return Button {
            session.nudge(member.id, nudge)
        } label: {
            Image(systemName: symbol)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 9))
        .disabled(!changes)
        .help(Text(title))
        .accessibilityLabel(Text("\(Text(title)), \(member.name)"))
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 10) {
            if session.restoring {
                wideButton(prominent: true) {} label: {
                    HStack(spacing: 8) { ProgressView(); Text("Putting Lights Back…") }
                }
                .disabled(true)
            } else {
                switch session.phase {
                case .ready:
                    wideButton(prominent: true) { session.startScan() } label: { Text("Start Scan") }
                case .finding:
                    wideButton(prominent: true) {} label: {
                        HStack(spacing: 8) { ProgressView(); Text("Finding…") }
                    }
                    .disabled(true)
                case .found:
                    wideButton(prominent: true) { session.startMatch() } label: { Text("Match") }
                case .matching:
                    wideButton(prominent: false) { Task { await session.stop() } } label: { Text("Stop") }
                case .done:
                    wideButton(prominent: false) { Task { await session.undo() } } label: { Text("Undo") }
                    if session.sceneSaved {
                        wideButton(prominent: true) {} label: { Label("Saved", systemImage: "checkmark") }
                            .disabled(true)
                    } else {
                        wideButton(prominent: true) { Task { await session.saveScene() } } label: {
                            if session.savingScene { ProgressView() } else { Text("Save Scene") }
                        }
                        .disabled(session.savingScene)
                    }
                case .stopped:
                    wideButton(prominent: true) { session.startScan() } label: { Text("Scan Again") }
                case .unavailable:
                    EmptyView()
                }
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func wideButton(prominent: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        let button = Button(action: action) { label().frame(maxWidth: .infinity) }
            .buttonBorderShape(.roundedRectangle(radius: 14))
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

/// Three bars: Find, Match, Done.
private struct StepBar: View {
    let step: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3) { index in
                Capsule()
                    .fill(index <= step ? Theme.accent : Theme.field)
                    .frame(height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Step \(step + 1) of 3"))
    }
}

/// A light's row: its icon, name and what's happening to it, the before → now dots the camera
/// measured, and a tag.
private struct MemberRow: View {
    let session: LightMatchSession
    let member: MatchMember

    var body: some View {
        let state = session.rowState(member)
        HStack(spacing: 10) {
            IconSquare(systemImage: session.symbol, color: Theme.lampGlyph, tint: Theme.lampSquircle, active: true, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(member.name).font(.subheadline)
                Text(state.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let before = session.before[member.id] {
                HStack(spacing: 3) {
                    dot(before)
                    Image(systemName: "arrow.forward").font(.caption2).foregroundStyle(.tertiary)
                    dot(session.latest[member.id] ?? before)
                }
                .accessibilityHidden(true)
            }
            if let tag = state.tag {
                Text(tag.text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tag.color)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        }
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }

    private func dot(_ reading: LinearRGB) -> some View {
        Circle()
            .fill(Color(rgb: reading.display))
            .frame(width: 20, height: 20)
            .overlay { Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5) }
    }
}

// MARK: Words

extension LightMatchSession {
    struct RowTag {
        var text: String
        var color: Color
    }

    var stepIndex: Int {
        switch phase {
        case .matching: 1
        case .done: 2
        default: 0
        }
    }

    var showsTarget: Bool {
        switch phase {
        case .ready, .finding, .found: true
        default: false
        }
    }

    var title: String {
        switch phase {
        case .ready, .finding, .found: String(localized: "Find Each Light")
        case .matching: String(localized: "Matching")
        case .done: String(localized: "Matched")
        case .stopped: String(localized: "Lights Put Back")
        case .unavailable: String(localized: "Can't Scan")
        }
    }

    var exitTitle: String {
        switch phase {
        case .done: String(localized: "Done")
        case .stopped, .unavailable: String(localized: "Close")
        default: String(localized: "Cancel")
        }
    }

    var pillText: String {
        let position = active.flatMap { id in members.firstIndex { $0.id == id } }.map { $0 + 1 }
        switch phase {
        case .ready: return cameraReady || !(source is WallCamera) ? String(localized: "Point at the wall · hold still") : String(localized: "Starting camera…")
        case .finding:
            if let position, let id = active, let name = member(id)?.name {
                return String(localized: "Finding \(name) · \(position) of \(members.count)")
            }
            return String(localized: "Camera locked · hold still")
        case .found: return String(localized: "Camera locked · drag a ring to move it")
        case .matching:
            if let position { return String(localized: "Matching \(position) of \(members.count)") }
            return String(localized: "Matching")
        case .done: return String(localized: "Done · camera unlocked")
        case .stopped: return String(localized: "Stopped")
        case .unavailable: return String(localized: "Camera unavailable")
        }
    }

    var statusText: String {
        switch phase {
        case .ready:
            var text = String(localized: "Stand where you usually sit, point the camera at the wall and hold it still. The scan turns each light on alone for a moment to find the patch of wall it lights.")
            if !adaptiveNames.isEmpty {
                text += " " + String(localized: "Adaptive Lighting stays off for \(adaptiveNames.formatted()) after this; turn it back on in Home.")
            }
            return text
        case .finding:
            return String(localized: "Turning each light on alone to find the patch of wall it lights.")
        case .found:
            return String(localized: "Move a ring if it landed on a shelf, pick what to match to, then tap Match.")
        case .matching:
            return String(localized: "Adjusting one light at a time and checking the wall again. About a minute; the lights will shift a little.")
        case .done:
            let close = members.filter { progress[$0.id]?.outcome == .closeEnough }.map(\.name)
            if close.isEmpty {
                return String(localized: "Every patch is within a just-visible difference of the target. Save it as a scene to reuse it from Siri or Home, or tap Done to keep it as it is.")
            }
            return String(localized: "\(close.formatted()) got as close as it could. Nudge it below if it still looks off, then save it as a scene or tap Done.")
        case .stopped:
            return failures.isEmpty ? String(localized: "Your lights are back the way they were.")
                : String(localized: "Some lights didn't respond and may not be back the way they were.")
        case .unavailable(let problem):
            return problem
        }
    }

    func rowState(_ member: MatchMember) -> (detail: String, tag: RowTag?) {
        let isTarget = target == .member(member.id)
        let targetTag = RowTag(text: String(localized: "Target"), color: Theme.good)
        switch phase {
        case .ready, .unavailable:
            return (LightMatcher.settingText(saved[member.id] ?? LightSetting(isOn: false, level: nil, color: nil)), nil)
        case .finding:
            if active == member.id { return (String(localized: "Finding…"), nil) }
            return (spots[member.id] == nil ? String(localized: "Waiting") : String(localized: "Found"), nil)
        case .found:
            guard found.contains(member.id) else {
                return (String(localized: "Not found · drag its ring"), RowTag(text: String(localized: "Move"), color: Theme.warning))
            }
            if isTarget { return (String(localized: "Found · target"), targetTag) }
            guard let goal, let reading = before[member.id] else { return (String(localized: "Found"), nil) }
            let (tag, text) = LightMatcher.describe(reading, goal)
            return (text, Self.tag(tag))
        case .matching, .done, .stopped:
            let text = LightMatcher.changeText(from: saved[member.id] ?? LightSetting(isOn: false, level: nil, color: nil),
                                               to: current[member.id] ?? LightSetting(isOn: false, level: nil, color: nil))
            if phase == .stopped { return (text, nil) }
            if isTarget, progress[member.id]?.outcome != nil || phase == .done { return (text, targetTag) }
            switch progress[member.id]?.outcome {
            case .matched: return (text, Self.tag(.match))
            case .closeEnough: return (text, Self.tag(.closeEnough))
            case nil:
                if active == member.id { return (text, Self.tag(.working)) }
                return (text, isTarget ? targetTag : nil)
            }
        }
    }

    private static func tag(_ tag: MatchTag) -> RowTag {
        switch tag {
        case .target: RowTag(text: String(localized: "Target"), color: Theme.good)
        case .match: RowTag(text: String(localized: "Match"), color: Theme.good)
        case .closeEnough: RowTag(text: String(localized: "Close"), color: Theme.good)
        case .bright: RowTag(text: String(localized: "Bright"), color: Theme.warning)
        case .dim: RowTag(text: String(localized: "Dim"), color: Theme.warning)
        case .offColor: RowTag(text: String(localized: "Off Color"), color: Theme.warning)
        case .working: RowTag(text: String(localized: "Working"), color: Theme.accent)
        case .notFound: RowTag(text: String(localized: "Move"), color: Theme.warning)
        }
    }
}

extension Color {
    nonisolated init(rgb: RGB) {
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

// MARK: Previews of the wall

/// Converts between the preview's points and the camera's own (capture-device) points, which is
/// what the frames use. `revision` changes when the layout or rotation does.
@MainActor
@Observable
final class PreviewBridge {
    @ObservationIgnored weak var layer: AVCaptureVideoPreviewLayer?
    private(set) var revision = 0

    func bump() { revision += 1 }

    func viewPoint(for spot: SpotPoint) -> CGPoint? {
        layer?.layerPointConverted(fromCaptureDevicePoint: CGPoint(x: spot.x, y: spot.y))
    }

    func spot(for point: CGPoint) -> SpotPoint? {
        guard let converted = layer?.captureDevicePointConverted(fromLayerPoint: point) else { return nil }
        return SpotPoint(x: converted.x, y: converted.y)
    }
}

private struct WallCameraPreview: UIViewRepresentable {
    let engine: CaptureEngine
    let bridge: PreviewBridge

    func makeUIView(context: Context) -> WallPreviewView {
        let view = WallPreviewView()
        view.previewLayer.session = engine.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.bridge = bridge
        bridge.layer = view.previewLayer
        view.followRotation(of: engine.device)
        return view
    }

    func updateUIView(_ view: WallPreviewView, context: Context) {}
}

final class WallPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    // swiftlint:disable:next force_cast
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    weak var bridge: PreviewBridge?
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var observation: NSKeyValueObservation?

    /// Keeps the preview level as the iPad turns (the rotation coordinator's angle).
    func followRotation(of device: AVCaptureDevice?) {
        guard let device else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        self.coordinator = coordinator
        observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.applyRotation() }
        }
    }

    private func applyRotation() {
        guard let coordinator, let connection = previewLayer.connection else { return }
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        bridge?.bump()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        Task { @MainActor [weak self] in self?.bridge?.bump() }
    }
}

/// The virtual wall (Debug), drawn from its frames: soft light on a wall, with dark shelves and a
/// TV in front like the mockup's.
private struct VirtualWallPreview: View {
    let source: VirtualWallSource

    var body: some View {
        let frame = source.frame
        ZStack {
            Canvas { context, size in
                let width = size.width / CGFloat(frame.columns), height = size.height / CGFloat(frame.rows)
                for row in 0..<frame.rows {
                    for column in 0..<frame.columns {
                        let pixel = frame[column, row]
                        let color = Color(red: LightMatcher.encoded(pixel.r * 1.6), green: LightMatcher.encoded(pixel.g * 1.6),
                                          blue: LightMatcher.encoded(pixel.b * 1.6))
                        context.fill(Path(CGRect(x: CGFloat(column) * width, y: CGFloat(row) * height,
                                                 width: width + 0.5, height: height + 0.5)), with: .color(color))
                    }
                }
            }
            .blur(radius: 10)
            Canvas { context, size in
                func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ hex: UInt32, radius: CGFloat = 0) {
                    let rect = CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(Color(rgb: RGB(hex: hex))))
                }
                box(0.02, 0.4, 0.27, 0.6, 0x2B2620)
                box(0.70, 0.33, 0.28, 0.67, 0x2B2620)
                box(0.36, 0.5, 0.28, 0.22, 0x0E0F11, radius: 3)
                box(0, 0.86, 1, 0.14, 0x2F2A23)
            }
        }
        .accessibilityHidden(true)
    }
}
