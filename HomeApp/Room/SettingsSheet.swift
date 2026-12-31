import SwiftUI

/// App-wide settings, opened from the ••• menu.
struct SettingsSheet: View {
    let store: any HomeStore
    var home: HomeKitStore?

    #if DEBUG
    @Environment(MediaBridgeClient.self) private var mediaBridge: MediaBridgeClient?
    #endif

    @Environment(\.dismiss) private var dismiss
    @AppStorage(Log.enabledKey) private var debugLogging = false
    @AppStorage(AutomationSettings.privateCloudKey) private var privateCloud = true
    @State private var exportResult: String?

    var body: some View {
        NavigationStack {
            Form {
                // Setup only (A9): Private Cloud by default; off runs the builder on device, to compare.
                if AppRole.current == .setup {
                    Section("Automation Builder") {
                        Toggle("Private Cloud", isOn: $privateCloud)
                    }
                    // Setup only (P4, R16): what Suggest Changes tells the model.
                    Section("Suggest Changes") {
                        NavigationLink("Suggestion Prompt") { SuggestionPromptPage() }
                    }
                }
                Section {
                    Toggle("Debug Logging", isOn: $debugLogging)
                    // Setup only (17c): what HomeKit holds for each automation that sets a purifier.
                    if AppRole.current == .setup, let home {
                        NavigationLink("Purifier Actions") { PurifierActionsView(home: home) }
                    }
                } footer: {
                    Text("Writes what the app does with your accessories to the device's log, for troubleshooting. Nothing leaves the device.")
                }
                #if targetEnvironment(macCatalyst)
                if AppRole.current == .setup, let home {
                    UsageRecordingSettings(recorder: home.usageRecorder)
                }
                #endif
                #if DEBUG
                // Setup only (13): the Mac mini media bridge, off by default.
                if let mediaBridge, let home, MediaBridgeAccess.showsSwitch() {
                    MediaBridgeSettings(bridge: mediaBridge, rooms: home.rooms)
                }
                Section {
                    Button("Export Accessory List") {
                        do {
                            let url = try store.exportAccessoryList()
                            exportResult = String(localized: "Saved to \(url.lastPathComponent) in the app's Documents.")
                        } catch {
                            exportResult = String(localized: "Couldn't export: \(error.localizedDescription)")
                        }
                    }
                } footer: {
                    if let exportResult { Text(exportResult) }
                }
                #endif
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// 17c, Setup only: the purifier actions HomeKit holds, as text to screenshot, and Undo for the
/// launch cleanup.
private struct PurifierActionsView: View {
    let home: HomeKitStore
    @State private var text = ""
    @State private var hasLog = false
    @State private var undoing = false
    @State private var undoResult: String?

    var body: some View {
        Form {
            Section {
                Text(text)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Run Cleanup Again") {
                    undoing = true
                    Task {
                        await home.runPurifierCleanup()
                        undoResult = nil
                        undoing = false
                        refresh()
                    }
                }
                .disabled(undoing)
            } footer: {
                Text("Takes out a purifier's Active and Manual where the same scene sets its speed.")
            }
            if hasLog {
                Section {
                    Button("Undo Purifier Cleanup") {
                        undoing = true
                        Task {
                            let ok = await home.undoPurifierCleanup()
                            undoResult = ok ? String(localized: "Put back.") : String(localized: "HomeKit didn't put back all of them.")
                            undoing = false
                            refresh()
                        }
                    }
                    .disabled(undoing)
                } footer: {
                    if let undoResult { Text(undoResult) }
                }
            }
        }
        .navigationTitle("Purifier Actions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        text = home.purifierActionsReadout()
        hasLog = !PurifierActionCleanup.loadLog().isEmpty
    }
}
