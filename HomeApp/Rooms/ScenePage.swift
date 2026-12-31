import SwiftUI

/// A scene's own page in the selector's popover (F23a): when it last ran, whether it's the room's
/// bedtime scene (Setup only), Change Icon, what it sets, and its runs in the last 7 days. The same page
/// from the scene selector and from the scene's row in the room's list (F3.34).
struct ScenePage: View {
    let scene: RoomScene
    let name: String
    let room: RoomSnapshot
    let isVacuum: Bool
    let changeIcon: () -> Void
    let back: () -> Void
    /// Whether the home's automations have loaded, and what they are now, for the bedtime scene's
    /// time (W3, K18).
    var isHomeLoaded = false
    var home: () -> HomeAutomations? = { nil }
    /// Gives it another name (F3c, N3); says why it couldn't.
    var rename: ((String) async -> String?)?
    /// Opens the Scene Editor (29); nil for an automation's own scene, which is changed there.
    var edit: (() -> Void)?
    /// Why the editor didn't open, said under Edit Scene.
    var notEditable: String?
    /// Everything it sets, in words.
    var sets: [String] = []
    /// Run at a Set Time…, for one that's run by hand (F3.17, H4).
    var setTime: (() -> Void)?
    /// Off the room's Available Scenes, or back there while `isHidden`; nil for one that isn't listed.
    var hide: (() -> Void)?
    var isHidden = false

    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// What the Mac recorded; nil until it's read, or with nothing recorded at all.
    @State private var recorded: [UsageSceneRun]?
    @State private var isLoaded = false

    private let icons = SceneIcons.shared
    /// What's recorded is for Setup, as each device's Usage is.
    private var showsRuns: Bool { usage != nil && HomeUsageAccess.isShown() }

    var body: some View {
        let part = RoomParts.now(room, usage).part(of: scene)
        let list = SceneRunList(sharesName ? [] : recorded ?? [], lastRun: scene.lastRun), color = icons.color(for: scene, part: part)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button("Back", systemImage: "chevron.backward", action: back)
                    .labelStyle(.iconOnly)
                    .fontWeight(.semibold)
                AccessoryPopoverHeader(name: name, systemImage: icons.symbol(for: scene, isVacuum: isVacuum, part: part), color: color.color,
                                       tint: color.tint, active: true, status: list.lastText ?? String(localized: "No recent runs"),
                                       fromAutomation: scene.source != nil)
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                if AppRole.current == .setup, let usage {
                    SceneRoleSwitch(role: .bedtime, scene: scene, room: room, usage: usage)
                    if usage.bedtimes.scene(in: UsageID.room(room.name)) == UsageID.scene(scene.name) {
                        BedtimeRow(scene: scene, room: room, usage: usage, isHomeLoaded: isHomeLoaded, home: home)
                    }
                    if room.offersMorning(scene, usage.bedtimes) { SceneRoleSwitch(role: .morning, scene: scene, room: room, usage: usage) }
                }
                if AppRole.current == .setup, let edit {
                    PopoverSettingRow(title: "Edit Scene", systemImage: "slider.horizontal.3", action: edit)
                    if let notEditable {
                        Text(notEditable)
                            .font(.footnote)
                            .foregroundStyle(Theme.over)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 36)
                            .padding(.bottom, 8)
                    }
                }
                if AppRole.current == .setup, let rename {
                    RenameSceneRow(scene: scene) { name in
                        usage?.willRename(scene)
                        return await rename(name)
                    }
                }
                PopoverSettingRow(title: "Change Icon", systemImage: "square.grid.3x3", action: changeIcon)
                if let setTime {
                    PopoverSettingRow(title: "Run at a Set Time…", systemImage: "clock", action: setTime)
                        .accessibilityHint("Shows what would change")
                }
                if let hide {
                    PopoverSettingRow(title: isHidden ? "Unhide" : "Hide", systemImage: isHidden ? "eye" : "eye.slash", action: hide)
                        .accessibilityHint(Text(isHidden ? "Shows it in the room’s list again" : "The room’s menu shows it again"))
                }
            }
            if !sets.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sets")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Text(sets.joined(separator: ", "))
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if showsRuns {
                Divider()
                runs(list)
            }
        }
        .task(id: RunsKey(revision: usage?.revision, names: usage?.namesRevision, name: scene.name)) {
            guard showsRuns, let usage else { return }
            recorded = await usage.runs(of: scene)
            isLoaded = true
        }
        .task {
            guard showsRuns else { return }
            await usage?.refresh()
        }
    }

    private struct RunsKey: Equatable {
        var revision: Int?
        var names: Int?
        var name: String
    }

    private func runs(_ list: SceneRunList) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Last 7 Days")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            if sharesName {
                note("Another scene has this name, so their runs can't be told apart.")
            } else if !list.rows.isEmpty {
                ForEach(list.rows) { day in
                    // Side by side while it fits; large text puts the times under the day.
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text(day.name)
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                        Text(day.times).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                if list.hasLikely { note("Likely: the room changed to match, but Apple Home gave no time.").padding(.top, 6) }
            } else if isLoaded {
                note(recorded == nil ? "Nothing recorded yet." : "No runs recorded.")
            }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Runs are saved by a scene's name, without its ID.
    private var sharesName: Bool {
        let key = UsageServiceIdentity.normalized(scene.name)
        return (room.homeScenes + room.scenes + room.automationScenes).contains { $0.id != scene.id && UsageServiceIdentity.normalized($0.name) == key }
    }
}

/// Bedtime Scene (B4) or Good Morning Scene (F3c, N1): one for each room, kept in this app and the
/// person's own iCloud. Nothing changes in Apple Home. A scene can't be both, so turning one on turns
/// the other off.
private struct SceneRoleSwitch: View {
    let role: UsageBedtimes.Role
    let scene: RoomScene
    let room: RoomSnapshot
    let usage: UsageLibrary

    var body: some View {
        let roomKey = UsageID.room(room.name), key = UsageID.scene(scene.name)
        let chosen = role == .bedtime ? usage.bedtimes.scene(in: roomKey) : usage.bedtimes.morning(in: roomKey)
        Toggle(isOn: Binding(get: { chosen == key }, set: { isOn in
            switch role {
            case .bedtime: usage.setBedtime(isOn ? key : nil, in: roomKey, id: scene.id)
            case .morning: usage.setMorning(isOn ? key : nil, in: roomKey, id: scene.id)
            }
        })) {
            HStack(spacing: 12) {
                Image(systemName: role.symbol)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(role.title)
                    // Turning it on here moves it.
                    if chosen != key, let now {
                        Text(now).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: 44)
    }

    /// Which one it is now; a Good Morning scene that only its name makes one says so.
    private var now: String? {
        switch role {
        case .bedtime: return room.bedtimeScene(usage.bedtimes).map { String(localized: "Now: \($0.name)") }
        case .morning:
            if let other = room.morningScene(usage.bedtimes) { return String(localized: "Now: \(other.name)") }
            guard let named = UsageBedtimes.offeredMorning(room.scenes, bedtime: usage.bedtimes.scene(in: UsageID.room(room.name))) else { return nil }
            return named.id == scene.id ? String(localized: "Now: this one, by its name") : String(localized: "Now: \(named.name), by its name")
        }
    }
}

extension UsageBedtimes.Role {
    var title: LocalizedStringKey { self == .bedtime ? "Bedtime Scene" : "Good Morning Scene" }
    var symbol: String { self == .bedtime ? "bed.double.fill" : "sun.max.fill" }
}

/// Rename (F3c, N3), for Setup: the field opens in place, and a name that isn't taken says why.
private struct RenameSceneRow: View {
    let scene: RoomScene
    let rename: (String) async -> String?

    @State private var typed: String?
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        if let why = scene.whyNamed {
            Label {
                Text(why).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "pencil").font(.body.weight(.medium)).foregroundStyle(.secondary).frame(width: 24)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else if let typed {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Image(systemName: "pencil")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    TextField("Scene Name", text: Binding(get: { typed }, set: { (self.typed, failure) = ($0, nil) }))
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .focused($isFocused)
                        .onSubmit(save)
                        .disabled(isSaving)
                    if isSaving { ProgressView() } else { Button("Save", action: save).fontWeight(.semibold).frame(minHeight: 44) }
                }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(Theme.over).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .onAppear { isFocused = true }
        } else {
            PopoverSettingRow(title: "Rename", systemImage: "pencil") { typed = scene.name }
        }
    }

    private func save() {
        guard let typed, !isSaving else { return }
        isSaving = true
        Task {
            failure = await rename(typed)
            isSaving = false
            if failure == nil { self.typed = nil }
        }
    }
}

/// The bedtime, under Bedtime Scene (W3, K19): read from the automation that runs the scene at a set
/// time, or else set here. A room's fans aren't suggested to turn off after it.
private struct BedtimeRow: View {
    let scene: RoomScene
    let room: RoomSnapshot
    let usage: UsageLibrary
    let isHomeLoaded: Bool
    let home: () -> HomeAutomations?

    private struct Key: Equatable {
        var automations: [RoomAutomation]
        var isHomeLoaded: Bool
    }

    /// From the home, once that can be read; again when it loads and when the room's automations change.
    @State private var night: RoomNight?
    /// What the picker shows, until it's saved.
    @State private var picked: TimeOfDay?
    /// When it's usually run, offered while there's no time (F3c, N6).
    @State private var usual: BedroomNight?

    private var roomKey: String { UsageID.room(room.name) }
    private var saved: TimeOfDay? { usage.bedtimes.time(in: roomKey) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.fill")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
                .accessibilityHidden(true)
            if let automatic = night?.automatic {
                Text(automatic.text).fixedSize(horizontal: false, vertical: true)
            } else if night != nil {
                byHand
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .onChange(of: Key(automations: room.automations, isHomeLoaded: isHomeLoaded), initial: true) {
            // Any of the room's scenes with this name, as its fans go by.
            night = home().map { RoomNight.of(room, in: $0, usage.bedtimes) }
        }
        // Once the wheel has rested, so each step of it isn't sent to iCloud.
        .task(id: picked) {
            guard picked != nil else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            save()
        }
        .task(id: UsualKey(isUnset: isUnset, revision: usage.revision, names: usage.namesRevision)) {
            guard isUnset else { return usual = nil }
            let found = await usage.usualBedtime(scene, isAlone: home()?.isAlone(scene) == true, now: .now)
            guard !Task.isCancelled else { return }
            usual = found
        }
        .onDisappear(perform: save)
    }

    private struct UsualKey: Equatable {
        var isUnset: Bool
        var revision: Int
        var names: Int
    }

    private var isUnset: Bool { night != nil && night?.automatic == nil && saved == nil && picked == nil }

    @ViewBuilder private var byHand: some View {
        if let shown = picked ?? saved {
            VStack(alignment: .leading, spacing: 1) {
                DatePicker("Bedtime", selection: Binding(get: { shown.date }, set: { picked = TimeOfDay(date: $0) }), displayedComponents: .hourAndMinute)
                Text(RoomBedtime.isPossible(shown.minutes) ? "Set by hand" : "Pick a time from 5 PM to 5:59 AM. This one isn’t saved.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Remove Bedtime", systemImage: "xmark.circle.fill") {
                picked = nil
                usage.setBedtimeTime(nil, in: roomKey)
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button { usage.setBedtimeTime(TimeOfDay(hour: 21, minute: 0), in: roomKey) } label: {
                    Text("Set Bedtime").foregroundStyle(Theme.accent).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if let usual { UsualBedtimeRow(usual: usual) { usage.setBedtimeTime(usual.time, in: roomKey) } }
            }
        }
    }

    private func save() {
        guard let time = picked, RoomBedtime.isPossible(time.minutes) else { return }
        picked = nil
        // Moved to another scene meanwhile, or the same as it was.
        if time != saved, usage.bedtimes.scene(in: roomKey) != nil { usage.setBedtimeTime(time, in: roomKey) }
    }
}
