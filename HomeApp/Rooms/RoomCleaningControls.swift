import SwiftData
import SwiftUI

struct RoomVacuumSource: Identifiable {
    let fixture: RoomFixture
    let roomName: String
    let store: any HomeStore

    var id: String { fixture.id }

    static func inRooms(_ rooms: [RoomSnapshot], storeFor: (String) -> (any HomeStore)?) -> [Self] {
        rooms.flatMap { room -> [Self] in
            let vacuums = room.fixtures.filter { $0.kind == .vacuum }
            guard !vacuums.isEmpty, let store = storeFor(room.id) else { return [] }
            return vacuums.map { Self(fixture: $0, roomName: room.name, store: store) }
        }
    }
}

struct RoomCleaningSetup: View {
    let room: RoomSnapshot
    let mapping: RoomCleaningMapping?
    let sources: [RoomVacuumSource]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var vacuumID: String?
    @State private var picked: Set<UInt32>
    @State private var status: RoomFixture.Vacuum?
    @State private var loadedVacuumID: String?
    @State private var loading = false
    @State private var failed = false
    @State private var areasChanged = false

    init(room: RoomSnapshot, mapping: RoomCleaningMapping?, sources: [RoomVacuumSource]) {
        self.room = room
        self.mapping = mapping
        self.sources = sources
        _vacuumID = State(initialValue: mapping?.vacuumID ?? (sources.count == 1 ? sources.first?.id : nil))
        _picked = State(initialValue: Set(mapping?.areaIDs ?? []))
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Vacuum", selection: $vacuumID) {
                    Text("Choose a Vacuum").tag(Optional<String>.none)
                    if let mapping, !sources.contains(where: { $0.id == mapping.vacuumID }) {
                        Text("Unavailable Vacuum").tag(Optional(mapping.vacuumID))
                    }
                    ForEach(sources) { source in
                        Text("\(source.fixture.name) · \(source.roomName)").tag(Optional(source.id))
                    }
                }
                .onChange(of: vacuumID) { _, _ in picked = [] }

                if vacuumID != nil {
                    Section("Cleaning Areas") {
                        if loading {
                            ProgressView("Checking Vacuum")
                        } else if let status, status.canSelectAreas, !status.areas.isEmpty {
                            VacuumAreaRows(areas: status.areas, picked: $picked)
                            if areasChanged {
                                Text("Select the areas again. The saved areas have changed.")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(status == nil ? "Vacuum Unavailable" : "No Selectable Areas")
                                .foregroundStyle(.secondary)
                            Button("Check Vacuum Again") { Task { await refresh() } }
                        }
                    }
                }

                if mapping != nil {
                    Button("Remove Cleaning Setup", role: .destructive) { save(removing: true) }
                }
                if failed { Text("Couldn’t Save Cleaning Setup").foregroundStyle(Theme.warning) }
            }
            .navigationTitle("Clean \(room.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(removing: false) }
                        .disabled(loading || loadedVacuumID != vacuumID || status?.canSelectAreas != true
                                  || status?.containsAreas(Array(picked)) != true)
                }
            }
            .task(id: vacuumID) { await refresh() }
        }
    }

    private func refresh() async {
        status = nil
        loadedVacuumID = nil
        loading = false
        areasChanged = false
        guard let source = sources.first(where: { $0.id == vacuumID }) else { return }
        loading = true
        let result = await source.store.vacuumStatus(source.id)
        guard !Task.isCancelled, vacuumID == source.id else { return }
        status = result
        loadedVacuumID = source.id
        if let result, result.canSelectAreas, !picked.isEmpty, !result.containsAreas(Array(picked)) {
            picked = []
            areasChanged = true
        }
        loading = false
    }

    private func save(removing: Bool) {
        do {
            try context.transaction {
                if removing, let mapping {
                    context.delete(mapping)
                } else if let vacuumID, loadedVacuumID == vacuumID, let status,
                          status.canSelectAreas, status.containsAreas(Array(picked)) {
                    let areaIDs = status.areas.map(\.id).filter(picked.contains)
                    if let mapping {
                        mapping.vacuumID = vacuumID
                        mapping.areaIDs = areaIDs
                    } else {
                        context.insert(RoomCleaningMapping(roomID: room.id, vacuumID: vacuumID, areaIDs: areaIDs))
                    }
                }
            }
            dismiss()
        } catch {
            failed = true
        }
    }
}

struct RoomCleaningShortcut: View {
    let roomName: String
    let mapping: RoomCleaningMapping
    let source: RoomVacuumSource?
    var round = false

    @ScaledMetric(relativeTo: .body) private var diameter = 58.0
    @State private var showing = false
    @State private var status: RoomFixture.Vacuum?
    @State private var loadedVacuumID: String?
    @State private var loading = true
    @State private var starting = false
    @State private var result: RoomFixture.Vacuum.AreaCleaningResult?

    var body: some View {
        if round {
            Button(action: show) {
                let size = min(diameter, 74)
                Image(systemName: "robotic.vacuum.fill")
                    .font(.system(size: size * 0.39, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: size, height: size)
                    .background(Theme.accent.opacity(0.14), in: RoomShortcutShape())
                    .contentShape(RoomShortcutShape())
            }
            .buttonStyle(RoomShortcutStyle(showDetails: show))
            .accessibilityRepresentation {
                Button("Clean This Room", action: show).accessibilityHint(roomName)
            }
            .popover(isPresented: $showing) { details }
        } else {
            Button("Clean This Room", systemImage: "robotic.vacuum.fill", action: show)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .popover(isPresented: $showing) { details }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Clean \(roomName)").font(.headline)
            if let source {
                Text(source.fixture.name).foregroundStyle(.secondary)
            }
            if loading || starting || loadedVacuumID != mapping.vacuumID {
                ProgressView(starting ? "Starting Vacuum" : "Checking Vacuum")
            } else if let result {
                Text(result.message).foregroundStyle(result == .started ? Theme.good : Theme.warning)
                if result != .started {
                    checkAgain
                }
            } else if let status, status.canSelectAreas, status.containsAreas(mapping.areaIDs) {
                let targets = status.areas.filter { mapping.areaIDs.contains($0.id) }
                Text(targets.map(status.areas.label).formatted(.list(type: .and)))
                if status.commands.contains(.start) {
                    Button("Start Cleaning", action: start)
                } else {
                    Text("Vacuum Isn’t Ready to Start").foregroundStyle(.secondary)
                    checkAgain
                }
            } else if status == nil {
                Text("Vacuum Unavailable").foregroundStyle(.secondary)
                if source != nil { checkAgain }
            } else {
                Text("Update the cleaning areas in the room’s menu.").foregroundStyle(.secondary)
            }
        }
        .popoverContent()
        .task(id: mapping.vacuumID) { await refresh() }
    }

    private var checkAgain: some View {
        Button("Check Vacuum Again") {
            loading = true
            Task { await refresh() }
        }
    }

    private func show() {
        result = nil
        loading = true
        showing = true
    }

    private func refresh() async {
        let vacuumID = mapping.vacuumID
        loading = true
        result = nil
        let read = await source?.store.vacuumStatus(vacuumID)
        guard !Task.isCancelled, mapping.vacuumID == vacuumID else { return }
        status = read
        loadedVacuumID = vacuumID
        loading = false
    }

    private func start() {
        guard let source, !loading, !starting, loadedVacuumID == mapping.vacuumID, source.id == mapping.vacuumID,
              status?.containsAreas(mapping.areaIDs) == true else { return }
        let ids = mapping.areaIDs
        starting = true
        Task {
            result = await source.store.cleanVacuumAreas(ids, with: source.id)
            starting = false
        }
    }
}

struct VacuumAreaRows: View {
    let areas: [RoomFixture.Vacuum.Area]
    @Binding var picked: Set<UInt32>

    var body: some View {
        ForEach(areas) { area in
            Toggle(areas.label(area), isOn: Binding(
                get: { picked.contains(area.id) },
                set: { selected in
                    if selected { picked.insert(area.id) } else { picked.remove(area.id) }
                }))
        }
    }
}

extension [RoomFixture.Vacuum.Area] {
    /// The area's own name; its map's too only where another of the vacuum's areas has the same one (26b).
    nonisolated func label(_ area: Element) -> String {
        guard let mapName = area.mapName, contains(where: { $0.id != area.id && $0.name == area.name }) else { return area.name }
        return String(localized: "\(area.name) · \(mapName)")
    }
}

extension RoomFixture.Vacuum.AreaCleaningResult {
    var message: String {
        switch self {
        case .started: String(localized: "Cleaning Started")
        case .unavailable: String(localized: "The vacuum or selected areas are unavailable.")
        case .selectionFailed: String(localized: "Couldn’t confirm the selected areas. Check the vacuum before retrying.")
        case .startFailed: String(localized: "The vacuum accepted the areas. Check whether it started before retrying.")
        }
    }
}
