import SwiftUI

// The Do section as a group (15h): its actions are a scene, so the top row is
// the scene's name, editable, and each step is a member row under it with the Lights sheet's gold
// bracket, the device's own squircle, its name, and the level on the right with the fill (no
// "On"). A tap on a row opens the step's popover; a drag sets the level; the squircle turns it
// on or off.

struct StepRows: View {
    @Binding var draft: AutomationDraft
    let vocabulary: AutomationVocabulary
    /// Its scene's icon, by what it's for (F3g, N7).
    var sceneSymbol = RoomScene.defaultSymbol

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @State private var lastRowHeight: CGFloat = 44
    private let spacing: CGFloat = 8
    private var side: CGFloat { min(52 * scale, 52 * 1.4) }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            SceneNameRow(draft: $draft, symbol: sceneSymbol, side: side)
            if !draft.steps.isEmpty { members }
            if let minutes = draft.turnOffAfterMinutes {
                DraftChip(label: Text("Turn Off After \(minutes) min"), systemImage: "timer") {
                    Text("Turn Off After").font(.headline)
                    Stepper(value: Binding(get: { minutes }, set: { draft.turnOffAfterMinutes = $0 }),
                            in: AutomationChecks.turnOffAfterRange, step: 5) {
                        Text("\(minutes) min")
                    }
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { draft.turnOffAfterMinutes = nil }
                }
            }
        }
    }

    private var members: some View {
        // The bracket runs from under the scene's squircle to the middle of the last step, as in LightGroupRows.
        let bracketX = side / 2 - 1.5
        let indent = side / 2 + 8
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(draft.steps.enumerated()), id: \.element.id) { index, _ in
                StepRow(draft: $draft, index: index, vocabulary: vocabulary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.lamp.opacity(0.55))
                            .frame(width: 8, height: 3)
                            .offset(x: -10)
                            .accessibilityHidden(true)
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lastRowHeight = $0 }
                    // A scene this app doesn't own is shown, not changed (M1).
                    .disabled(draft.lockedScene != nil)
            }
        }
        .padding(.leading, indent)
        .background(alignment: .topLeading) {
            GeometryReader { proxy in
                Capsule().fill(Theme.lamp.opacity(0.55))
                    .frame(width: 3, height: max(0, proxy.size.height + spacing - lastRowHeight / 2 + 1.5))
                    .offset(x: bracketX, y: -spacing)
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The scene's name: typed here, it renames the app's scene on Save. Home's own set shows "Set by
/// Home" until a save moves it to a scene of the app's own; a new automation's scene takes its name.
private struct SceneNameRow: View {
    @Binding var draft: AutomationDraft
    let symbol: String
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: side * 0.4, weight: .medium))
                .foregroundStyle(Theme.levelInk)
                .frame(width: side, height: side)
                .background(Theme.levelFill, in: shape)
                .accessibilityHidden(true)
            Group {
                if let locked = draft.lockedScene {
                    Text(locked)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(placeholder, text: Binding(get: { draft.sceneName ?? "" },
                                                         set: { draft.sceneName = $0.isEmpty ? nil : $0 }))
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                }
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: side)
            .background(Theme.surface, in: shape)
            .overlay { shape.strokeBorder(Theme.cardEdge, lineWidth: 0.5) }
            .accessibilityLabel(Text("Scene Name"))
        }
    }

    private var placeholder: String {
        draft.triggerID != nil ? String(localized: "Set by Home") : draft.name
    }
}

struct StepRow: View {
    @Binding var draft: AutomationDraft
    let index: Int
    let vocabulary: AutomationVocabulary
    @State private var showingPopover = false

    var body: some View {
        if draft.steps.indices.contains(index) {
            let step = draft.steps[index]
            let target = vocabulary.target(step.channelID)
            let kind = target?.styled ?? .light
            // A shade's is pale blue, filled as far as it's open (F3.19).
            let shade = kind == .shade
            // A lock's only locks, and a garage door's only closes, so its squircle switches nothing (F3.32, L2).
            let secures = step.secured != nil
            let on = secures || (shade ? (step.position ?? 0) > 0 : step.on != false)
            let purifier = kind == .purifier
            // A humidifier's row is teal, filled to its target, "Continuous" or Off (22).
            let humidifier = kind == .humidifier
            let humidity = humidifier ? target?.humidifier : nil
            // A fan's row is teal too, its speed or Off (18).
            let air = purifier || kind == .fan || humidifier
            LightRowControl(name: target?.name ?? String(localized: "Device"),
                            symbol: target.map { AutomationLabels.symbol($0) } ?? AutomationLabels.symbol(kind),
                            isOn: on,
                            level: secures ? nil : shade ? step.position ?? 0 : on ? (humidifier ? step.target ?? humidity?.target : step.level) : nil,
                            size: .member,
                            // A humidifier step that keeps its target shows the target now, faded.
                            faded: humidifier && on && step.target == nil,
                            problem: target?.reachable == false ? String(localized: "No Response") : nil,
                            word: step.secured.map(AutomationText.secured),
                            setPower: { if secures { showingPopover = true } else { setOn($0) } },
                            setLevel: secures ? nil : shade ? { draft.steps[index].position = $0 } : humidifier ? (humidity?.target == nil ? nil : { value in
                                draft.steps[index].on = true
                                draft.steps[index].target = value
                            }) : target?.hasLevel == true ? { level in
                                draft.steps[index].on = true
                                draft.steps[index].level = level
                                // A speed is Manual (17).
                                if draft.steps[index].mode == .auto { draft.steps[index].mode = .manual }
                            } : nil,
                            tint: on ? Self.tint(step.color) : nil,
                            onTap: { showingPopover = true },
                            // A purifier's row is teal: its speed, "Auto" striped, or Off (17).
                            // A humidifier's is water blue (22b).
                            palette: secures ? .lock : shade ? .shade : humidifier ? .water : air ? .air : .light,
                            auto: purifier && on && step.mode == .auto,
                            levelStep: humidifier ? nil : target?.levelStep, fan: kind == .fan,
                            humidity: humidity.map { HumidityBar(range: $0.targetRange, step: $0.targetStep) }, squircleSwitches: !secures, shade: shade)
            .popover(isPresented: $showingPopover) {
                VStack(alignment: .leading, spacing: 12) {
                    StepPopover(draft: $draft, index: index, vocabulary: vocabulary)
                }
                .popoverContent()
            }
            .task { await openForScreenshot(kind) }
        }
    }

    /// `-samplePurifierStep`, `-sampleFanStep` or `-sampleHumidifierStep` with `-sampleHome`
    /// (debug): a purifier's, fan's or humidifier's step popover opens, for screenshots (17, 18, 22).
    private func openForScreenshot(_ kind: Device.Kind) async {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-sampleHome"),
              kind == .purifier && arguments.contains("-samplePurifierStep")
                || kind == .fan && arguments.contains("-sampleFanStep")
                || kind == .humidifier && arguments.contains("-sampleHumidifierStep") else { return }
        try? await Task.sleep(for: .milliseconds(800))
        showingPopover = true
        #endif
    }

    private func setOn(_ on: Bool) {
        guard draft.steps[index].secured == nil else { return }
        if vocabulary.target(draft.steps[index].channelID)?.kind == .shade {
            draft.steps[index].position = on ? 100 : 0
            return
        }
        draft.steps[index].on = on
        if !on {
            draft.steps[index].level = nil
            draft.steps[index].color = nil
            draft.steps[index].mode = nil
            draft.steps[index].swing = nil
            draft.steps[index].reversed = nil
            draft.steps[index].target = nil
            draft.steps[index].mute = nil
        }
    }

    /// From what the step sends: a color tints the row; a white keeps the gold, as in the room.
    static func tint(_ color: LightColorChoice?) -> LightTint? {
        guard case .color(let hue, let saturation)? = color else { return nil }
        return LightTint(RGB(hue: hue, saturation: saturation), hue: hue)
    }
}
