import SwiftUI

// F47 - marking a change: the Changes row in a humidifier's
// and a purifier's popover, the list it opens, and Add Change. What it did to the air is on the Air page.

/// A humidifier or purifier of the home, by this device's own IDs.
struct MarkableDevice: Identifiable, Equatable {
    var id: String
    var name: String
    var room: String
    var kind: UsageSubject.Kind
    var services: [String]

    /// Nil for anything else.
    init?(_ device: Device, in room: RoomSnapshot, choices: RoomChoices) {
        guard let subject = UsageSubject.make(device, in: room, choices: choices), !MarkedChangeKind.choices(for: subject.kind).isEmpty else { return nil }
        (id, name, self.room, kind, services) = (device.id, device.name, room.name, subject.kind, subject.services)
    }

    /// Its ID among those the recording Mac knows.
    func known(_ ids: [String: String]) -> String? { services.lazy.compactMap { ids[$0] }.first }
}

extension DeviceRoomContext {
    /// Setup only (M1).
    func markable(_ device: Device, role: AppRole = .current) -> MarkableDevice? {
        role == .setup ? MarkableDevice(device, in: room, choices: choices) : nil
    }
}

/// Changes, with the latest one's name on the right (M1).
struct MarkedChangesRow: View {
    let device: MarkableDevice
    let open: () -> Void

    @Environment(UsageLibrary.self) private var usage: UsageLibrary?
    @State private var ids: [String: String]?

    var body: some View {
        PopoverSettingRow(title: "Changes", systemImage: "arrow.right.to.line", value: value, action: open)
            .task(id: usage?.revision) { ids = await usage?.markedDevices(device.services, device.kind) }
    }

    /// Nothing until it's known which device it is.
    private var value: String? {
        guard let usage, let ids else { return nil }
        return device.known(ids).flatMap { usage.marked.of($0).first?.title } ?? String(localized: "None")
    }
}

/// The device's changes, newest first, and Add (M2). A tap on one changes it.
struct MarkedChangesPage: View {
    let device: MarkableDevice
    /// The home's other devices of its kind.
    let alike: @MainActor (MarkableDevice) -> [MarkableDevice]
    let back: () -> Void

    private enum Form: Hashable { case add, edit(MarkedChange) }

    @State private var form: Form?
    @State private var ids: [String: String]?
    /// Every room is arranged for them, so only once, as the page opens.
    @State private var others: [MarkableDevice]?
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?

    init(device: MarkableDevice, alike: @escaping @MainActor (MarkableDevice) -> [MarkableDevice], isAdding: Bool, back: @escaping () -> Void) {
        (self.device, self.alike, self.back) = (device, alike, back)
        _form = State(initialValue: isAdding ? .add : nil)
    }

    private var id: String? { ids.flatMap(device.known) }

    /// With the year for another one.
    private static func date(_ change: MarkedChange) -> String? {
        MarkedChange.date(change.day, .current).map {
            Calendar.current.isDate($0, equalTo: .now, toGranularity: .year) ? HomeUsageText.date($0, .current) : $0.formatted(.dateTime.year().month(.abbreviated).day())
        }
    }

    var body: some View {
        Group {
            if let form, let ids, let id {
                switch form {
                case .add: MarkedChangeForm(kind: device.kind, device: id, others: (others ?? []).compactMap { other in other.known(ids).map { (other, $0) } }) { self.form = nil }
                case .edit(let change): MarkedChangeForm(kind: device.kind, device: id, change: change) { self.form = nil }
                }
            } else { list }
        }
        .task(id: usage?.revision) {
            let found = others ?? alike(device)
            others = found
            ids = await usage?.markedDevices(([device] + found).flatMap(\.services), device.kind) ?? [:]
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            DevicePageHeader(title: "Changes", back: back)
            if let id {
                let changes = usage?.marked.of(id) ?? []
                MarkedChangeScroll {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(changes) { change in
                            PopoverSettingRow(title: "\(change.title)", systemImage: change.symbol, value: Self.date(change)) { form = .edit(change) }
                        }
                        PopoverSettingRow(title: "Add Change…", systemImage: "plus.circle") { form = .add }
                    }
                }
            } else if ids == nil {
                // Room for them meanwhile, so the popover opens where they fit.
                Color.clear.frame(height: 220)
            } else {
                Text("It isn’t recorded yet, or another device has the same name and room.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// As tall as what's in it, and scrolls when the popover has less room, so the header stays in it.
private struct MarkedChangeScroll<Content: View>: View {
    @ViewBuilder let content: Content

    @State private var height: CGFloat?

    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: min(height ?? 460, 460))
    }
}

/// Add Change, or one that's there already.
private struct MarkedChangeForm: View {
    let kind: UsageSubject.Kind
    let device: String
    /// With the recording Mac's ID for each.
    let others: [(device: MarkableDevice, id: String)]
    let change: MarkedChange?
    let close: () -> Void

    @State private var picked: MarkedChangeKind?
    @State private var name: String
    @State private var date: Date
    @State private var also: Set<String> = []
    @FocusState private var isNaming: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var largeWidth: CGFloat = 24
    @Environment(UsageLibrary.self) private var usage: UsageLibrary?

    init(kind: UsageSubject.Kind, device: String, others: [(device: MarkableDevice, id: String)] = [], change: MarkedChange? = nil, close: @escaping () -> Void) {
        (self.kind, self.device, self.others, self.change, self.close) = (kind, device, others, change, close)
        _picked = State(initialValue: change?.known)
        _name = State(initialValue: change?.name ?? "")
        _date = State(initialValue: change.flatMap { MarkedChange.date($0.day, .current) } ?? Calendar.current.startOfDay(for: .now))
    }

    /// As far back as readings are kept (M3), and as far as it was before.
    private var days: ClosedRange<Date> {
        let days = MarkedChange.days(now: .now, calendar: .current)
        return min(days.lowerBound, change.flatMap { MarkedChange.date($0.day, .current) } ?? .now)...days.upperBound
    }

    private var isReady: Bool { picked == .other ? !MarkedChange.trimmed(name).isEmpty : picked != nil || change != nil }

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        return VStack(alignment: .leading, spacing: 12) {
            // Under the title at the largest sizes.
            (isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())) {
                DevicePageHeader(title: change == nil ? "Add Change" : "Change", back: close)
                if !isLarge { Spacer(minLength: 8) }
                Button(change == nil ? "Add" : "Save", action: save).fontWeight(.semibold).disabled(!isReady)
            }
            MarkedChangeScroll {
                VStack(alignment: .leading, spacing: 12) {
                    RoomFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(MarkedChangeKind.choices(for: kind)) { choice in
                            Button(choice.name) { pick(choice) }
                                .buttonStyle(MarkedChangeChip(isPicked: picked == choice))
                                .accessibilityAddTraits(picked == choice ? .isSelected : [])
                        }
                    }
                    if picked == .other {
                        TextField("Name", text: $name)
                            .focused($isNaming)
                            .submitLabel(.done)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(Theme.field, in: .rect(cornerRadius: 10))
                            .onChange(of: name) { if name.count > MarkedChange.longestName { name = String(name.prefix(MarkedChange.longestName)) } }
                    }
                    if isLarge {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Date").accessibilityHidden(true)
                            // The widest it can be here.
                            DatePicker("Date", selection: $date, in: days, displayedComponents: .date).labelsHidden().dynamicTypeSize(.accessibility1)
                        }
                    } else {
                        DatePicker("Date", selection: $date, in: days, displayedComponents: .date).frame(minHeight: 44)
                    }
                    if !others.isEmpty { alsoOn }
                    if let change {
                        Divider()
                        delete(change)
                    }
                }
                // The picked chip's border is drawn half outside it.
                .padding(1)
            }
        }
    }

    private var alsoOn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Also On")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(others, id: \.id) { other in
                let isOn = also.contains(other.id)
                Button { if isOn { also.remove(other.id) } else { also.insert(other.id) } } label: {
                    HStack(spacing: 12) {
                        // The room in gray beside it, or under it where there's no space.
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) { names(other.device) }
                            VStack(alignment: .leading, spacing: 0) { names(other.device) }
                        }
                        Spacer(minLength: 8)
                        if isOn {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    @ViewBuilder private func names(_ device: MarkableDevice) -> some View {
        Text(device.name).foregroundStyle(.primary)
        Text(device.room).font(.footnote).foregroundStyle(.secondary)
    }

    private func delete(_ change: MarkedChange) -> some View {
        Button(role: .destructive) {
            usage?.deleteMarked(change.id)
            close()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                    .font(.body.weight(.medium))
                    .frame(width: typeSize.isAccessibilitySize ? largeWidth : 24)
                    .accessibilityHidden(true)
                Text("Delete Change")
                Spacer(minLength: 8)
            }
            .foregroundStyle(Theme.over)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func pick(_ choice: MarkedChangeKind) {
        picked = choice
        isNaming = choice == .other
    }

    /// Each device has its own, so changing one later leaves the others (M3).
    private func save() {
        let day = MarkedChange.day(date, .current), kind = picked?.rawValue ?? change?.kind ?? MarkedChangeKind.other.rawValue
        let named = picked == .other ? MarkedChange.trimmed(name) : picked == nil ? change?.name : nil
        if let change {
            usage?.mark([MarkedChange(id: change.id, device: change.device, day: day, kind: kind, name: named, at: change.at)])
        } else {
            usage?.mark(([device] + others.map(\.id).filter(also.contains)).map { MarkedChange(id: UUID().uuidString, device: $0, day: day, kind: kind, name: named, at: 0) })
        }
        close()
    }
}

private struct MarkedChangeChip: ButtonStyle {
    let isPicked: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(isPicked ? .semibold : .regular))
            .foregroundStyle(isPicked ? Theme.accent : Color.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(isPicked ? Theme.selection : Theme.field, in: .capsule)
            .overlay { if isPicked { Capsule().stroke(Theme.accent, lineWidth: 1.5) } }
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
