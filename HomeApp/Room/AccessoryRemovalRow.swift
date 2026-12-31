import SwiftUI

struct AccessoryRemovalRow: View {
    let accessory: AccessoryRemoval
    var onRemoved: () -> Void = {}

    @State private var pendingRemoval: AccessoryRemoval?
    @State private var removing = false
    @State private var failure: String?

    var body: some View {
        switch accessory.option {
        case .remove:
            VStack(alignment: .leading, spacing: 4) {
                Button(role: .destructive) {
                    pendingRemoval = accessory
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .font(.body.weight(.medium))
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(removing ? "Removing…" : "Remove from Apple Home")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.red)
                .disabled(removing)
                if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(Theme.over)
                }
            }
            .alert("Remove Accessory?", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
            ), presenting: pendingRemoval) { target in
                Button("Remove from Apple Home", role: .destructive) {
                    if case .remove(let action) = target.option { run(action) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text("Remove \(target.name) from Apple Home for everyone who shares this home?")
            }
        case .bridged:
            Text("Use the bridge’s app to remove this accessory from the bridge.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .bridge:
            Text("Manage this bridge in Apple Home. Removing it also removes the accessories connected through it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func run(_ remove: @MainActor @escaping () async throws -> Void) {
        guard !removing else { return }
        removing = true
        failure = nil
        Task {
            defer { removing = false }
            do {
                try await remove()
                onRemoved()
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// An individual accessory's settings when it has no dedicated controls or appears in a group.
struct AccessorySettingsView: View {
    let accessory: AccessoryRemoval
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if let model = accessory.model, !model.isEmpty {
                LabeledContent("Model", value: model)
            }
            if !accessory.reachable {
                Label("No Response", systemImage: "exclamationmark.circle")
            }
            AccessoryRemovalRow(accessory: accessory) { dismiss() }
        }
        .navigationTitle(accessory.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RoomAccessoryList: View {
    let store: any HomeStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(store.accessorySettings) { accessory in
                NavigationLink {
                    AccessorySettingsView(accessory: accessory)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(accessory.name)
                        if let model = accessory.model, !model.isEmpty {
                            Text(model).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Accessories")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct AccessorySettingsSheet: View {
    let accessory: AccessoryRemoval
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AccessorySettingsView(accessory: accessory)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

struct AccessorySettingsButton: View {
    let accessory: AccessoryRemoval
    @State private var showing = false

    var body: some View {
        Button("Accessory Settings", systemImage: "gearshape") { showing = true }
            .accessibilityLabel("Settings for \(accessory.name)")
            .sheet(isPresented: $showing) {
                AccessorySettingsSheet(accessory: accessory)
            }
    }
}

extension HomeStore {
    func cameraAccessorySettings(_ cameras: [RoomCamera]) -> [AccessoryRemoval] {
        var seen: Set<UUID> = []
        return cameras.compactMap { accessoryRemoval(for: .cameraProfile($0.id)) }
            .filter { seen.insert($0.id).inserted }
    }
}

extension SensorReading {
    func accessorySettings(in readings: [SensorReading], store: (any HomeStore)?) -> AccessoryRemoval? {
        guard let accessoryID, readings.first(where: { $0.accessoryID == accessoryID })?.id == id else { return nil }
        return store?.accessoryRemoval(for: .accessory(accessoryID))
    }
}
