import SwiftUI

// 29 - Scene Editor: a scene's devices as the automation builder's step rows, and the room's other
// devices to add. Its own sheet.

/// What the scene list or a scene's page asks to open.
nonisolated enum SceneEditorRequest: Equatable, Sendable {
    case new
    case scene(String)
    /// That scene, with these added as off (F3k, L6).
    case turningOff([String], in: String)
}

extension SceneEditorModel {
    /// Why it can't be opened, said where it was asked for.
    struct Unavailable: Error, Equatable { var text: String }

    static func open(_ request: SceneEditorRequest, store: any HomeStore, vocabulary: AutomationVocabulary, room: RoomSnapshot,
                     usage: UsageLibrary?) throws(Unavailable) -> SceneEditorModel {
        switch request {
        case .new:
            return SceneEditorModel(newIn: vocabulary)
        case .scene(let id):
            guard let reading = store.sceneReading(id) else {
                throw Unavailable(text: store.triggerIDs == nil ? SceneSaveText.loading
                    : room.automationScenes.contains { $0.id == id } ? SceneSaveText.automations : SceneSaveText.gone)
            }
            let icons = SceneIcons.shared
            return SceneEditorModel(reading, icon: .init(symbol: icons.chosenSymbol(for: id), color: icons.choices[id]?.color),
                                    isBedtime: usage?.bedtimes.scene(in: UsageID.room(room.name)) == UsageID.scene(reading.name))
        case .turningOff(let lights, let id):
            let model = try open(.scene(id), store: store, vocabulary: vocabulary, room: room, usage: usage)
            model.turnOff(lights, in: vocabulary)
            return model
        }
    }
}

struct SceneEditor: View {
    @Bindable var model: SceneEditorModel
    let room: RoomSnapshot
    let store: any HomeStore
    let vocabulary: AutomationVocabulary
    let isVacuum: (String) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @State private var width: CGFloat = 0
    @State private var asksToClose = false
    @State private var asksToDelete = false
    @State private var deleteText = ""
    @State private var showsIcons = false

    private static let topID = "top"
    /// Two cards side by side take this much each; large text needs one column.
    private var isWide: Bool { width >= 500 && !typeSize.isAccessibilitySize }

    private var scene: RoomScene? {
        guard let id = model.reading?.id else { return nil }
        return (room.scenes + room.homeScenes).first { $0.id == id }
    }
    private var part: RoomPart? { scene.flatMap(RoomParts.now(room, usage).part) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        nameCard
                        let others = model.others(in: vocabulary)
                        // By the width there is: ViewThatFits would measure the text unwrapped.
                        let layout = isWide && !others.isEmpty ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
                        layout {
                            devicesCard
                            if !others.isEmpty { othersCard(others) }
                        }
                        if !model.isNew, showsBedtime || model.canDelete { sceneCard }
                    }
                    .padding(16)
                    .id(Self.topID)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                    .disabled(model.isSaving)
                }
                .onChange(of: model.nameProblem) {
                    if model.nameProblem != nil { withAnimation { proxy.scrollTo(Self.topID, anchor: .top) } }
                }
                #if DEBUG
                .task { if SampleSceneEditor.state == .delete { proxy.scrollTo(Self.topID, anchor: .bottom) } }
                #endif
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.ground)
            .navigationTitle(model.isNew ? "New Scene" : "Edit Scene")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) {
                        if model.hasChanges { asksToClose = true } else { dismiss() }
                    }
                    .disabled(model.isSaving)
                    .confirmationDialog(model.isNew ? "Discard Scene?" : "Discard Changes?", isPresented: $asksToClose, titleVisibility: .visible) {
                        Button("Discard", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                if !model.isReadOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        if model.isSaving {
                            ProgressView().accessibilityLabel("Saving")
                        } else {
                            Button("Save", systemImage: "checkmark", role: .confirm, action: save).disabled(!model.canSave)
                        }
                    }
                }
            }
            .alert(model.failure?.isDelete == true ? "Couldn’t Delete Scene" : "Couldn’t Save Scene",
                   isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.clearFailure() } }), presenting: model.failure) { failure in
                Button("OK") { if failure.isStale { dismiss() } }
            } message: { Text($0.text) }
        }
        .interactiveDismissDisabled(model.hasChanges || model.isSaving)
        .presentationDetents([.large])
        .presentationSizing(.form)
        #if DEBUG
        .task { await SampleSceneEditor.act(on: model) { save() } delete: { askToDelete() } }
        #endif
    }

    private func save() {
        Task {
            let roomKey = UsageID.room(room.name)
            let saved = await model.save(in: store, defaultColor: part?.color ?? .standard) {
                if let scene { usage?.willRename(scene) }
            } setBedtime: { isOn, name, id in
                usage?.setBedtime(isOn ? UsageID.scene(name) : nil, in: roomKey, id: id)
            }
            if saved != nil { dismiss() }
        }
    }

    private func askToDelete() {
        deleteText = model.deleteText(in: store)
        asksToDelete = true
    }

    // MARK: The icon and name

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                iconButton.dynamicTypeSize(...DynamicTypeSize.accessibility1)
                if model.canRename {
                    TextField("Name", text: $model.draft.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .accessibilityLabel(Text("Scene Name"))
                } else {
                    Text(model.draft.name)
                        .fontWeight(.medium)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let problem = model.nameProblem {
                Text(problem).font(.footnote).foregroundStyle(Theme.over).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .groupCard()
    }

    private var iconButton: some View {
        let standard = part?.color ?? .standard, color = model.icon.color ?? standard
        let defaultSymbol = scene.map { SceneIcons.shared.defaultSymbol(for: $0, isVacuum: isVacuum($0.id), part: part) } ?? RoomScene.defaultSymbol
        let symbol = model.icon.symbol ?? defaultSymbol
        return Button { showsIcons = true } label: {
            IconSquare(systemImage: symbol, color: color.color, tint: color.tint, active: true, size: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(model.isReadOnly)
        .accessibilityLabel(Text("Change Icon"))
        .accessibilityValue(Text(SceneIcons.label(symbol)))
        .popover(isPresented: $showsIcons) {
            IconPickerPage(defaultSymbol: defaultSymbol, color: color.color, tint: color.tint, options: SceneIcons.options, label: SceneIcons.label,
                           chosen: model.icon.symbol,
                           pick: { symbol in
                               // Default takes the color with it, as in Change Icon.
                               model.icon = symbol == nil ? .init() : .init(symbol: symbol, color: model.icon.color)
                               showsIcons = false
                           },
                           done: { showsIcons = false }, defaultLook: (standard.color, standard.tint)) {
                SceneColorGrid(selected: color) { model.icon.color = $0 == standard ? nil : $0 }
            }
            .popoverContent(width: 320, fitsHeight: false)
        }
    }

    // MARK: Devices

    private var devicesCard: some View {
        card("Devices") {
            if !model.isReadOnly, !model.draft.steps.isEmpty {
                Button("Use Room Now") { withAnimation(.snappy) { model.useRoomNow(vocabulary) } }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityHint("Sets each device to how it is now")
            }
        } rows: {
            ForEach(Array(model.draft.steps.enumerated()), id: \.element.channelID) { index, _ in
                StepRow(draft: $model.draft, index: index, vocabulary: vocabulary)
            }
            .disabled(model.isReadOnly)
            if model.draft.steps.isEmpty, model.keptText == nil {
                note(Text("No devices yet."))
            }
            if let kept = model.keptText { note(Text("Kept as it is: \(kept).")) }
            if let runBy = model.runByText { note(Text(runBy)) }
            if model.isReadOnly {
                note(Text(SceneSaveText.readOnly))
                ChangeInHome()
            }
        }
    }

    private func othersCard(_ others: [AutomationVocabulary.Target]) -> some View {
        card("Other Devices in \(room.name)") {} rows: {
            ForEach(others) { target in
                OtherDeviceRow(target: target) { withAnimation(.snappy) { model.add(target, in: vocabulary) } }
            }
        }
    }

    private func card<Link: View, Rows: View>(_ title: LocalizedStringKey, @ViewBuilder link: () -> Link, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // The largest text puts the link under the title.
            let header = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
            header {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                link()
            }
            .frame(minHeight: 44)
            rows()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupCard()
    }

    private func note(_ text: Text) -> some View {
        text
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }

    // MARK: Bedtime and Delete

    private var showsBedtime: Bool { usage != nil && !model.isReadOnly }

    private var sceneCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsBedtime {
                Toggle(isOn: $model.isBedtime) {
                    // Turning it on here moves it, once it's saved.
                    sceneLabel("Bedtime Scene", note: usage.flatMap { room.otherBedtime(than: model.reading?.name ?? "", $0.bedtimes) },
                               systemImage: UsageBedtimes.Role.bedtime.symbol, color: Theme.accent)
                }
                    .frame(minHeight: 44)
            }
            if model.canDelete {
                Button(action: askToDelete) {
                    sceneLabel("Delete Scene", systemImage: "trash", color: Theme.over, title: Theme.over)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .confirmationDialog("Delete \(model.reading?.name ?? "")?", isPresented: $asksToDelete, titleVisibility: .visible) {
                    Button("Delete Scene", role: .destructive) {
                        Task { if await model.delete(in: store) { dismiss() } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(deleteText)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .groupCard()
    }

    private func sceneLabel(_ text: LocalizedStringKey, note: String? = nil, systemImage: String, color: Color, title: Color = .primary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(color)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(text).foregroundStyle(title)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a scene leaves on, and Edit Scene to change that (F3k, L6).
struct MorningNoteView: View {
    let note: MorningNote
    var color: Color = Theme.accent
    /// Opens the editor, or says why it can't.
    let edit: (SceneEditorRequest) throws(SceneEditorModel.Unavailable) -> Void

    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(note.text)
            Button {
                do throws(SceneEditorModel.Unavailable) {
                    try edit(note.request)
                    problem = nil
                } catch { problem = error.text }
            } label: {
                Text("Edit Scene").fontWeight(.medium).foregroundStyle(color).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let problem { Text(problem).foregroundStyle(Theme.over) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A device the scene doesn't set: outlined, the size of a step's row, with a + to add it.
private struct OtherDeviceRow: View {
    let target: AutomationVocabulary.Target
    let add: () -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    private var side: CGFloat { min(44 * scale, 44 * 1.4) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LightRowControl.Size.member.corner, style: .continuous)
        Button(action: add) {
            HStack(spacing: 8) {
                Image(systemName: AutomationLabels.symbol(target))
                    .font(.system(size: side * 0.4, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: side, height: side)
                    .background(Theme.off, in: shape)
                HStack(spacing: 8) {
                    // Under the name: beside it there's no room in one of two columns.
                    VStack(alignment: .leading, spacing: 0) {
                        Text(target.name).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        if !target.reachable {
                            Text("No Response").font(.caption.weight(.semibold)).foregroundStyle(Theme.over)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, 3)
                    Spacer(minLength: 8)
                    Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: side)
                .overlay { shape.strokeBorder(Theme.rowDivider, lineWidth: 1) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text("Add \(target.name)"))
        .accessibilityValue(target.reachable ? Text(verbatim: "") : Text("No Response"))
        .accessibilityAction(.default, add)
    }
}
