import SwiftData
import SwiftUI

/// The room's scene selector (16, option A): a squircle at the top right of the room card and the
/// room view's header, with the active scene's symbol in its color, or a gray `circle.dashed`
/// when none is active. A tap lists the room's scenes, then its automations' scenes; a long press
/// or a right-click opens the page of the scene shown (F23a, F3.34), with Change Icon.
struct RoomSceneSelector: View {
    let room: RoomSnapshot
    let store: any HomeStore
    /// A pinned scene marked "Use Vacuum Symbol" (C3) keeps that default.
    let isVacuum: (String) -> Bool

    @State private var presented = RoomSceneSelector.opensPopover
    @State private var page: RoomScenesPopover.Page = .list
    /// The editor (29), and the one to open once the popover has closed.
    @State private var asked: SceneEditorModel?
    @State private var editor: SceneEditorModel?
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @Environment(\.deviceRoom) private var deviceRoom
    @ScaledMetric(relativeTo: .body) private var diameter = 52.0

    private let icons = SceneIcons.shared
    private var size: CGFloat { min(diameter, 66) }

    var body: some View {
        let shown = SceneSelection.shown(room.scenes + room.automationScenes)
        let part = shown.flatMap(RoomParts.now(room, usage).part)
        let color = shown.map { icons.color(for: $0, part: part) }
        Button {
            page = .list
            presented = true
        } label: {
            Image(systemName: shown.map { icons.symbol(for: $0, isVacuum: isVacuum($0.id), part: part) } ?? SceneSelection.noSceneSymbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(color?.color ?? Color.secondary)
                .frame(width: size, height: size)
                .background(color?.tint ?? Theme.off, in: RoomShortcutShape())
                .overlay(alignment: .bottomTrailing) {
                    if let color, shown?.source != nil { AutomationSceneBadge(size: size, color: color.color, tint: color.tint) }
                }
                .contentShape(RoomShortcutShape())
        }
        .buttonStyle(RoomShortcutStyle { showDetails(shown) })
        .onSecondaryClick { showDetails(shown) }
        .accessibilityLabel(SceneSelection.accessibilityLabel(shown, automationScenes: room.automationScenes))
        .accessibilityHint("Shows the room's scenes")
        .accessibilityActions {
            if let shown {
                Button("Scene Details") { showDetails(shown) }
            }
        }
        .onAppear {
            #if DEBUG
            // `-sampleSceneIcon` with `-sampleScenes`: open on Change Icon for the scene shown.
            if Self.opensPopover, ProcessInfo.processInfo.arguments.contains("-sampleSceneIcon"), let shown {
                page = .icon(shown.id)
            }
            // `-sampleScenePage "<name>"` with `-sampleScenes`: open on that scene's page (F23a).
            if Self.opensPopover, let name = UserDefaults.standard.string(forKey: "sampleScenePage"),
               let scene = (room.scenes + room.automationScenes).first(where: { $0.name == name }) {
                page = .scene(scene.id)
            }
            // `-sampleSceneEditor <state>` (29).
            if let request = SampleSceneEditor.request(in: room) { editor = try? .open(request, store: store, vocabulary: vocabulary, room: room, usage: usage) }
            #endif
        }
        .popover(isPresented: $presented) {
            RoomScenesPopover(room: room, store: store, isVacuum: isVacuum, shownID: shown?.id, page: $page) {
                presented = false
            } edit: { request throws(SceneEditorModel.Unavailable) in
                asked = try .open(request, store: store, vocabulary: vocabulary, room: room, usage: usage)
                presented = false
            }
            .popoverContent(width: 320, fitsHeight: false)
            .onDisappear {
                if let asked { editor = asked }
                asked = nil
            }
        }
        .sheet(item: $editor) { SceneEditor(model: $0, room: room, store: store, vocabulary: vocabulary, isVacuum: isVacuum) }
    }

    /// The page of the scene shown, or the list when none is.
    private func showDetails(_ shown: RoomScene?) {
        page = shown.map { .scene($0.id) } ?? .list
        presented = true
    }

    /// The room's devices, with this device's choices for what's hidden.
    private var vocabulary: AutomationVocabulary {
        deviceRoom?.vocabulary ?? AutomationVocabulary(room: room)
    }

    /// `-sampleScenes` with `-sampleHome` (Debug): the room view opens with the list showing, for screenshots.
    private static var opensPopover: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-sampleHome") && arguments.contains("-sampleScenes")
        #else
        false
        #endif
    }
}

/// The selector's list (16): Scenes, then From Automations by the automation's name. A tap runs
/// the scene; a long press or a right-click opens its page in the same popover, like a light's settings.
struct RoomScenesPopover: View {
    enum Page: Equatable { case list, scene(String), icon(String) }

    let room: RoomSnapshot
    let store: any HomeStore
    let isVacuum: (String) -> Bool
    let shownID: String?
    @Binding var page: Page
    let close: () -> Void
    /// Closes this and opens the Scene Editor (29), or says why it can't.
    let edit: (SceneEditorRequest) throws(SceneEditorModel.Unavailable) -> Void

    @State private var running: String?
    @State private var failed: String?
    /// The scene the editor couldn't open, and why.
    @State private var notOpened: (id: String, why: String)?

    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @Environment(\.modelContext) private var context
    /// Goes to the room's list of automations, which asks before anything unsaved there is lost (F3.34).
    @Environment(\.requestAutomation) private var requestAutomation
    /// What a scene sets and its place in the room's day, read while its page is open.
    @State private var facts: ScenePageFacts?
    /// Large text leaves no room for the offered scene's name; its page says it.
    @Environment(\.dynamicTypeSize) private var typeSize

    private let icons = SceneIcons.shared
    private var parts: RoomParts { .now(room, usage) }

    var body: some View {
        switch page {
        case .icon(let id):
            if let scene = (room.scenes + room.automationScenes).first(where: { $0.id == id }) {
                SceneIconPicker(scene: scene, isVacuum: isVacuum(scene.id), part: parts.part(of: scene)) { page = .scene(id) }
            }
        case .scene(let id):
            if let scene = (room.scenes + room.automationScenes).first(where: { $0.id == id }) {
                ViewThatFits(in: .vertical) {
                    scenePage(scene).fixedSize(horizontal: false, vertical: true)
                    ScrollView { scenePage(scene) }
                }
                .task(id: factsKey(scene)) { await readFacts(scene) }
            } else {
                // Deleted or changed elsewhere while its page was open.
                scrollingList
            }
        case .list: scrollingList
        }
    }

    /// Its own height while it fits; past that it scrolls.
    private var scrollingList: some View {
        ViewThatFits(in: .vertical) {
            list.fixedSize(horizontal: false, vertical: true)
            ScrollView { list }
        }
        .frame(maxHeight: 600)
    }

    private func scenePage(_ scene: RoomScene) -> some View {
        let isAutomation = room.automationScenes.contains { $0.id == scene.id }
        return ScenePage(scene: scene, name: isAutomation ? SceneSelection.automationLabel(scene.name) : AccentNames.shown(scene.name), room: room,
                         isVacuum: isVacuum(scene.id), changeIcon: { page = .icon(scene.id) }, back: { page = .list },
                         isHomeLoaded: store.access == .ready && store.triggerIDs != nil,
                         home: { store.homeAutomations()?.marking(RoomLightsEditing.all(in: context).map { RoomLightsEditing.pauses(of: $0) }) },
                         rename: { await store.renameScene(scene.id, to: $0) },
                         edit: isAutomation || scene.source != nil ? nil : {
                             do throws(SceneEditorModel.Unavailable) { try edit(.scene(scene.id)) } catch { notOpened = (scene.id, error.text) }
                         },
                         notEditable: notOpened?.id == scene.id ? notOpened?.why : nil,
                         sets: facts(of: scene)?.sets ?? [], setTime: setTime(scene), hide: hide(scene),
                         isHidden: standard.choices(in: room.id).hiddenScenes.contains(scene.id))
    }

    // MARK: Its place in the room's day (F3.34)

    private var standard: StandardSetStore { .shared }

    private struct FactsKey: Equatable {
        var scene: RoomScene
        var hidden: Set<String>
        var triggers: Set<String>?
        var isReady: Bool
        var revision: Int?
        /// Its own switches change what it is in the room's day.
        var bedtimes: UsageBedtimes?
    }

    private func factsKey(_ scene: RoomScene) -> FactsKey {
        FactsKey(scene: scene, hidden: standard.choices(in: room.id).hiddenScenes, triggers: store.triggerIDs, isReady: store.access == .ready, revision: usage?.revision,
                 bedtimes: usage?.knownBedtimes)
    }

    private func facts(of scene: RoomScene) -> ScenePageFacts? { facts?.sceneID == scene.id ? facts : nil }

    private func readFacts(_ scene: RoomScene) async {
        guard store.access == .ready, let home = store.homeAutomations() else { return facts = nil }
        // One that's read only for its locks lists no scenes (F3.32, W3).
        let day = standard.read(store, bedtimes: usage?.knownBedtimes, place: StandardRoom.place(store), in: context)?.full
        let vocabulary = AutomationVocabulary(room: room, existing: RoomLightsEditing.find(room.id, in: RoomLightsEditing.all(in: context)))
        var read = ScenePageFacts.of(scene, in: room, home: home, day: day, vocabulary: vocabulary)
        read.usual = standard.handRuns[room.id]?[scene.id]?.usual
        facts = read
        // From a room's card the runs may not be read yet: the room's own list is what keeps them.
        guard let hand = read.hand, standard.handRuns[room.id]?[scene.id] == nil, let usage else { return }
        let usual = await usage.handRuns(of: [hand], now: .now)[scene.id]?.usual
        guard !Task.isCancelled, facts?.sceneID == scene.id else { return }
        facts?.usual = usual
    }

    /// Run at a Set Time… for a scene that's run by hand, in the room's list of automations.
    private func setTime(_ scene: RoomScene) -> (() -> Void)? {
        guard AppRole.current == .setup, let facts = facts(of: scene), facts.hand != nil || facts.isMorning,
              let requestAutomation, requestAutomation.isEnabled, standard.writing[room.id] == nil else { return nil }
        return {
            close()
            requestAutomation.perform(facts.isMorning ? .morningTime(sceneID: scene.id) : .setTime(sceneID: scene.id, usual: facts.usual))
        }
    }

    /// Hide, or Unhide for one that is hidden.
    private func hide(_ scene: RoomScene) -> (() -> Void)? {
        let isHidden = standard.choices(in: room.id).hiddenScenes.contains(scene.id)
        guard AppRole.current == .setup, isHidden || facts(of: scene)?.hand != nil else { return nil }
        return {
            // Its row may be what this is anchored to.
            close()
            withAnimation(.snappy) { standard.setSceneHidden(!isHidden, scene.id, in: room.id) }
        }
    }

    private var bedtimeScene: RoomScene? { usage.flatMap { room.bedtimeScene($0.bedtimes) } }

    /// In a room without a bedtime scene, the one that looks like it (F23a, B5). It opens that
    /// scene's page and tags nothing.
    private var offered: RoomScene? {
        guard AppRole.current == .setup, usage != nil, bedtimeScene == nil else { return nil }
        // Not a whole-house one in a shared room (F3g, N1).
        return store.homeAutomations().map { $0.offeredBedtime(in: room, morningKey: nil) } ?? UsageBedtimes.offered(room.scenes)
    }

    /// Once the room has a bedtime scene, and so a day, the scene that only its name makes its Good
    /// Morning one (F3c, N1). It opens that scene's page and chooses nothing.
    private var offeredMorning: RoomScene? {
        guard AppRole.current == .setup, let usage, bedtimeScene != nil, room.morningScene(usage.bedtimes) == nil else { return nil }
        return UsageBedtimes.offeredMorning(room.scenes, bedtime: usage.bedtimes.scene(in: UsageID.room(room.name)))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !room.scenes.isEmpty {
                section("Scenes", SceneSelection.rows(room.scenes), automation: false)
            }
            if !room.automationScenes.isEmpty {
                if !room.scenes.isEmpty { Divider().padding(.vertical, 6) }
                section("From Automations", SceneSelection.rows(room.automationScenes), automation: true)
            }
            if let offered {
                Divider().padding(.vertical, 6)
                PopoverSettingRow(title: "Bedtime Scene", systemImage: "bed.double.fill", value: typeSize.isAccessibilitySize ? nil : String(localized: "\(offered.name)?")) {
                    page = .scene(offered.id)
                }
            }
            if let offeredMorning {
                Divider().padding(.vertical, 6)
                PopoverSettingRow(title: "Good Morning Scene", systemImage: "sun.max.fill", value: typeSize.isAccessibilitySize ? nil : String(localized: "\(offeredMorning.name)?")) {
                    page = .scene(offeredMorning.id)
                }
            }
            if AppRole.current == .setup {
                Divider().padding(.vertical, 6)
                PopoverSettingRow(title: "New Scene", systemImage: "plus") { try? edit(.new) }
                    #if DEBUG
                    .task { await SampleSceneEditor.pickNew { try? edit($0) } }
                    #endif
            }
        }
    }

    private func section(_ title: LocalizedStringKey, _ scenes: [RoomScene], automation: Bool) -> some View {
        let parts = parts
        return VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            ForEach(scenes) { scene in
                row(scene, name: automation ? SceneSelection.automationLabel(scene.name) : AccentNames.shown(scene.name), part: parts.part(of: scene))
            }
        }
    }

    private func row(_ scene: RoomScene, name: String, part: RoomPart?) -> some View {
        let color = icons.color(for: scene, part: part), isBedtime = scene.id == bedtimeScene?.id, isMorning = scene.id == usage.flatMap { room.morningScene($0.bedtimes) }?.id
        return Button { run(scene) } label: {
            HStack(spacing: 12) {
                IconSquare(systemImage: icons.symbol(for: scene, isVacuum: isVacuum(scene.id), part: part), color: color.color,
                           tint: color.tint, active: true, size: 36, fromAutomation: scene.source != nil)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(name)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(scene.source == nil ? Text(name) : Text("\(name), from an automation"))
                        if isBedtime || isMorning {
                            Image(systemName: isBedtime ? "bed.double.fill" : "sun.max.fill")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(isBedtime ? "Bedtime Scene" : "Good Morning Scene")
                        }
                    }
                    status(scene)
                }
                Spacer(minLength: 8)
                if running == scene.id {
                    ProgressView()
                } else if scene.id == shownID {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.accent)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(RoomShortcutStyle { page = .scene(scene.id) })
        .onSecondaryClick { page = .scene(scene.id) }
        .disabled(running != nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(scene.id == shownID ? .isSelected : [])
        .accessibilityHint("Runs the scene")
        .accessibilityAction(named: Text("Scene Details")) { page = .scene(scene.id) }
    }

    @ViewBuilder private func status(_ scene: RoomScene) -> some View {
        if failed == scene.id {
            Text("Didn't run").font(.footnote.weight(.semibold)).foregroundStyle(Theme.over)
        } else if scene.isActive {
            Text("Active").font(.footnote.weight(.semibold)).foregroundStyle(Theme.good)
        } else if let ran = SceneSelection.ranText(scene.lastRun) {
            Text(ran).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func run(_ scene: RoomScene) {
        guard running == nil else { return }
        running = scene.id
        failed = nil
        Task {
            let ok = await store.run(scene)
            running = nil
            if ok { close() } else { failed = scene.id }
        }
    }
}

/// What a scene's page says and offers beyond the scene itself (F3.34).
struct ScenePageFacts: Equatable {
    var sceneID: String
    /// Everything it sets, in words.
    var sets: [String] = []
    /// While it's one of the room's scenes that are run by hand (F3.17), and so has a row in its list.
    var hand: HandScene?
    /// The bedroom's Good Morning scene, while nothing runs it (F3b, R1).
    var isMorning = false
    var usual: TimeOfDay?

    /// `day`: the room as its rows see it; nil where it has none.
    static func of(_ scene: RoomScene, in room: RoomSnapshot, home: HomeAutomations, day: StandardRoom?, vocabulary: AutomationVocabulary) -> ScenePageFacts {
        ScenePageFacts(sceneID: scene.id, sets: home.scenes.first { $0.id == scene.id }?.says(vocabulary, here: home.services(in: room)) ?? [],
                       hand: day?.handScenes.first { $0.id == scene.id },
                       isMorning: day.map { $0.isBedroom && $0.hasDay && $0.handScene($0.items)?.id == scene.id } ?? false)
    }
}

/// Change Icon for a scene (16): the light's page with the scene symbols and a row of colors.
struct SceneIconPicker: View {
    let scene: RoomScene
    let isVacuum: Bool
    /// What it's for in its room, whose icon and color are its default (F3g, S11).
    let part: RoomPart?
    let done: () -> Void

    private let icons = SceneIcons.shared

    var body: some View {
        let selected = icons.color(for: scene, part: part), standard = part?.color ?? .standard
        IconPickerPage(defaultSymbol: icons.defaultSymbol(for: scene, isVacuum: isVacuum, part: part), color: selected.color, tint: selected.tint,
                       options: SceneIcons.options, label: SceneIcons.label, chosen: icons.chosenSymbol(for: scene.id),
                       pick: { icons.setSymbol($0, for: scene.id); done() }, done: done,
                       defaultLook: (standard.color, standard.tint)) {
            SceneColorGrid(selected: selected) { icons.setColor($0, for: scene.id, part: part) }
        }
    }
}

/// Change Icon's row of colors for a scene.
struct SceneColorGrid: View {
    let selected: SceneColor
    let pick: (SceneColor) -> Void

    /// A color dot grows with Dynamic Type; its tap target stays at least 44pt, and the dots wrap
    /// to a second line when they no longer fit.
    @ScaledMetric(relativeTo: .body) private var dot = 28.0
    private var target: CGFloat { max(44, dot + 10) }
    private var columns: [GridItem] { [GridItem(.adaptive(minimum: target), spacing: 4)] }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(SceneColor.choices, id: \.self) { color in
                Button { pick(color) } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: dot, height: dot)
                        .padding(3)
                        .overlay {
                            if color == selected { Circle().strokeBorder(Theme.accent, lineWidth: 2) }
                        }
                        .frame(maxWidth: .infinity, minHeight: target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.label)
                .accessibilityAddTraits(color == selected ? .isSelected : [])
            }
        }
    }
}

extension SceneColor {
    var color: Color {
        switch self {
        case .blue: Theme.accent
        case .amber: Theme.light
        case .teal: Theme.air
        case .violet: Theme.media
        case .orange: Theme.orange
        case .pink: Theme.pink
        case .indigo: Theme.indigo
        case .brown: Theme.lockInk
        }
    }

    var tint: Color {
        switch self {
        case .blue: Theme.selection
        case .amber: Theme.lightTint
        case .teal: Theme.airTint
        case .violet: Theme.mediaTint
        case .orange: Theme.orangeTint
        case .pink: Theme.pinkTint
        case .indigo: Theme.indigoTint
        case .brown: Theme.lockFill
        }
    }
}
