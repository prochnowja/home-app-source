#if DEBUG
import SwiftUI

struct MediaBridgeSettings: View {
    let bridge: MediaBridgeClient
    let rooms: [RoomSnapshot]

    @State private var changingCode = false
    @State private var code = ""
    @State private var setupError: LocalizedStringKey?

    var body: some View {
        Section("Media from Mac") {
            Toggle("Media from Mac", isOn: Binding(get: { bridge.enabled }, set: bridge.setEnabled))
                .alert("Media Bridge Setup Code", isPresented: $changingCode) {
                    SecureField("Setup Code", text: $code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Cancel", role: .cancel) { code = "" }
                    Button("Save", action: saveCode)
                } message: {
                    Text("Paste the setup code from your Mac.")
                }
            if bridge.enabled {
                Button(bridge.needsCode ? "Enter Setup Code…" : "Change Setup Code…") {
                    code = ""
                    changingCode = true
                }
                if let setupError {
                    Text(setupError).foregroundStyle(Theme.warning)
                }
                if bridge.connected {
                    Text("Connected to the Mac").foregroundStyle(.secondary)
                } else if !bridge.needsCode {
                    Text("Mac mini not reachable").foregroundStyle(.secondary)
                }
                if let lastHeard = bridge.lastHeard {
                    Text("Last heard from the Mac at \(lastHeard.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(bridge.devices) { device in
                    placement(device)
                }
                if bridge.placementFailed {
                    Text("The Mac didn’t confirm the room change. Try again when connected.")
                        .foregroundStyle(Theme.warning)
                }
            }
        }
    }

    private func placement(_ device: MediaBridgeDevice) -> some View {
        let names = MediaBridgeRooms.placeableRoomNames(in: rooms)
        return Picker(selection: Binding(
            get: { device.roomName },
            set: { bridge.place(device.id, in: $0) }
        )) {
            Text("No Room").tag(nil as String?)
            if let roomName = device.roomName, !names.contains(roomName) {
                Text("\(roomName) (Unavailable)").tag(Optional(roomName))
            }
            ForEach(names, id: \.self) { name in
                Text(name).tag(Optional(name))
            }
        } label: {
            Label(device.name, systemImage: device.hardware.symbol)
        }
        .disabled(!bridge.connected || bridge.pendingPlacements[device.id] != nil)
    }

    private func saveCode() {
        defer { code = "" }
        do {
            try bridge.saveSetupCode(code)
            setupError = nil
        } catch MediaBridgeClient.SetupError.invalidCode {
            setupError = "That setup code is incomplete. Copy the whole code from your Mac."
        } catch {
            setupError = "Couldn’t save the setup code. Unlock this device and try again."
        }
    }
}
#endif
