#if targetEnvironment(macCatalyst)
import SwiftUI

/// Setup only, Mac only (P3): the recording switch, and a line that shows it's working.
struct UsageRecordingSettings: View {
    let recorder: UsageRecorder

    @Environment(UsageLibrary.self) private var library: UsageLibrary?

    var body: some View {
        Section {
            Toggle("Record Usage on This Mac", isOn: Binding(get: { recorder.enabled }, set: recorder.setEnabled))
            if recorder.enabled {
                if recorder.writeFailed {
                    Text("Couldn’t write the usage log").foregroundStyle(Theme.warning)
                } else if recorder.otherCopy {
                    Text("Another copy of Home App is recording").foregroundStyle(Theme.warning)
                } else if !recorder.isRecording {
                    Text("Waiting for Home").foregroundStyle(.secondary)
                } else if let last = recorder.lastEvent {
                    Text("Last event \(last.formatted(date: .omitted, time: .shortened)) · \(recorder.eventsToday) today")
                        .foregroundStyle(.secondary)
                } else {
                    Text("No events yet").foregroundStyle(.secondary)
                }
                if let library { usage(library) }
            }
        } footer: {
            Text("Keeps a log of when lights, doors, sensors and other devices change, on this Mac. A compact copy without names goes to your private iCloud, for the Usage pages on your iPad and iPhone.")
        }
    }

    /// Counts and times only: whether the log is read in, how many devices can't be told apart,
    /// and whether iCloud has it.
    @ViewBuilder private func usage(_ library: UsageLibrary) -> some View {
        if library.importFailed {
            Text("Couldn’t read the usage log").foregroundStyle(Theme.warning)
        } else if let imported = library.imported, let through = imported.through {
            Text("Read to \(through.formatted(date: .omitted, time: .shortened)) · \(imported.lines) lines, \(imported.unreadable) unreadable")
                .foregroundStyle(.secondary)
            // Shown at 0 too: it's how to know that every device can be matched.
            Text("\(imported.duplicates) devices left out because they share a room and name")
                .foregroundStyle(imported.duplicates > 0 ? Theme.warning : Color.secondary)
        }
        switch library.status {
        case .notSetUp: Text("iCloud isn’t set up in this build").foregroundStyle(.secondary)
        case .noAccount: Text("Sign in to iCloud to send usage").foregroundStyle(Theme.warning)
        case .waiting: Text("Waiting for iCloud").foregroundStyle(.secondary)
        case .upToDate(let date): Text("Sent to iCloud \(date.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
        case .storageFull: Text("iCloud storage is full").foregroundStyle(Theme.warning)
        case .failed: Text("Couldn’t send usage to iCloud").foregroundStyle(Theme.warning)
        case .deletedByUser:
            Text("Usage was deleted from iCloud, so sending is paused").foregroundStyle(Theme.warning)
            Button("Sync Again") { library.syncAgain() }
        }
    }
}
#endif
