import HomeKit
import SwiftUI

/// The camera on/off shortcut, a squircle like the room's other shortcuts. On room cards it sits
/// at the card's bottom right.
struct RoomCameraShortcut: View {
    let roomID: String
    let roomName: String
    let expanded: Bool
    var settings: [AccessoryRemoval] = []
    let action: () -> Void

    @State private var selectedAccessory: AccessoryRemoval?
    @ScaledMetric(relativeTo: .body) private var diameter = 58.0

    var body: some View {
        Button(action: action) {
            let size = min(diameter, 74)
            Image(systemName: expanded ? "video.fill" : "video")
                .font(.system(size: size * 0.39, weight: .semibold))
                .foregroundStyle(expanded ? Theme.accent : Color.secondary)
                .frame(width: size, height: size)
                .background(expanded ? Theme.accent.opacity(0.14) : Theme.off, in: RoomShortcutShape())
                .contentShape(RoomShortcutShape())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? Text("Hide Cameras in \(roomName)") : Text("Show Cameras in \(roomName)"))
        .accessibilityIdentifier("room-cameras-\(roomID)")
        .contextMenu {
            ForEach(settings) { accessory in
                Button("Settings for \(accessory.name)", systemImage: "gearshape") {
                    selectedAccessory = accessory
                }
            }
        }
        .sheet(item: $selectedAccessory) { accessory in
            AccessorySettingsSheet(accessory: accessory)
        }
    }
}

/// A room's camera area: the camera's latest still while closed (7d), or a feed-sized placeholder
/// until there is one, the camera chooser for a room
/// with several cameras, or the picture with its status. Closed and open take the same space,
/// so opening a camera never moves the cards around it.
struct RoomCameraPanel: View {
    let card: RoomCameraViewer.Card
    let session: RoomCameraViewer.Session?
    let cameras: [RoomCamera]
    let roomName: String
    let viewer: RoomCameraViewer
    let makeStill: (RoomCamera) -> (any RoomCameraRequest)?
    let open: (RoomCamera) -> Void

    /// Whether any of the picture shows; its still isn't refreshed while it doesn't.
    @State private var onScreen = true
    @Environment(\.scenePhase) private var scenePhase

    /// The camera whose still to keep current: the closed card's, or an open snapshot-only one
    /// once its first picture is in. Live video needs none.
    private var refreshed: RoomCamera? {
        guard scenePhase == .active, onScreen else { return nil }
        guard let session else { return RoomCameraViewer.stillCamera(in: cameras) }
        guard let camera = session.camera, camera.mode == .snapshot, case .picture = session.phase else { return nil }
        return camera
    }

    var body: some View {
        Group {
            if let session, let camera = session.camera {
                picture(for: camera, phase: session.phase)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(alignment: .topLeading) {
                        statusChip(camera, phase: session.phase).padding(8)
                    }
            } else if session != nil {
                chooser
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(minHeight: 120, alignment: .topLeading)
                    .background(Theme.off)
            } else if let camera = RoomCameraViewer.stillCamera(in: cameras),
                      let frame = viewer.stills.still(for: camera.id).frame {
                picture(frame)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay(alignment: .topLeading) { stillChip(camera).padding(8) }
            } else {
                Theme.off.aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay { pausedGlyph }
            }
        }
        .clipShape(.rect(cornerRadius: 9))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: cameras) { _, new in viewer.update(in: card, cameras: new) }
        .task(id: refreshed) {
            if let refreshed { await viewer.stills.follow(refreshed, makeRequest: makeStill) }
        }
        .onScrollVisibilityChange(threshold: 0.01) { onScreen = $0 }
        .onAppear { viewer.resume(card) }
        .onDisappear { viewer.leave(card) }
    }

    /// A camera with a pause badge: no still yet, and no live video until its shortcut is tapped.
    private var pausedGlyph: some View {
        Image(systemName: "video")
            .font(.title.weight(.semibold))
            .foregroundStyle(.tertiary)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "pause.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .background(Theme.off, in: Circle())
                    .offset(x: 8, y: 6)
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Camera off"))
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(cameras) { camera in
                Button {
                    open(camera)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "video").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(camera.name).fixedSize(horizontal: false, vertical: true)
                            if !camera.reachable {
                                Text("No Response").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.forward").font(.caption2).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func picture(for camera: RoomCamera, phase: RoomCameraViewer.Phase) -> some View {
        switch phase {
        case .picture(let frame):
            // An open snapshot-only camera keeps refreshing too.
            picture(camera.mode == .snapshot ? viewer.stills.still(for: camera.id).frame ?? frame : frame)
        case .connecting, .choose:
            // The still stays up until live video replaces it.
            if let still = viewer.stills.still(for: camera.id).frame {
                picture(still).overlay { ProgressView().tint(.white).accessibilityHidden(true) }
            } else {
                Theme.off.overlay { ProgressView().accessibilityHidden(true) }
            }
        case .unreachable, .failed:
            Theme.off.overlay {
                Button("Retry", systemImage: "arrow.clockwise") { open(camera) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func picture(_ frame: RoomCameraFrame) -> some View {
        Color.black
            .overlay {
                switch frame {
                case .live(let stream): CameraView(source: stream).accessibilityHidden(true)
                case .snapshot(let snapshot): CameraView(source: snapshot).accessibilityHidden(true)
                case .sample: Image(.sampleCamera).resizable().scaledToFill().accessibilityHidden(true)
                }
            }
            .accessibilityHidden(true)
    }

    /// Says a closed camera's picture is a still, and its age once it stops refreshing.
    private func stillChip(_ camera: RoomCamera) -> some View {
        let text = snapshotText(viewer.stills.still(for: camera.id))
        return HStack(spacing: 5) {
            Text(text)
            if cameras.count > 1 { Text("· \(camera.name)").lineLimit(1) }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(camera.name))
        .accessibilityValue(Text(text))
        .accessibilityIdentifier("room-camera-still-\(card.roomID)")
    }

    private func snapshotText(_ still: RoomCameraStills.Still) -> LocalizedStringKey {
        if let old = still.oldSince {
            return "Snapshot · \(old.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))"
        }
        if case .sample = still.frame { return "Sample Snapshot" }
        return "Snapshot"
    }

    @ViewBuilder private func statusChip(_ camera: RoomCamera, phase: RoomCameraViewer.Phase) -> some View {
        let chip = HStack(spacing: 5) {
            if isLive(phase) {
                Circle().fill(Theme.good).frame(width: 7, height: 7).accessibilityHidden(true)
            }
            status(phase)
            if cameras.count > 1 {
                Text("· \(camera.name)").lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).accessibilityHidden(true)
            }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(minHeight: cameras.count > 1 ? 44 : 28)
        .glassEffect(.regular, in: .capsule)

        if cameras.count > 1 {
            Menu {
                ForEach(cameras) { option in
                    Button {
                        if option.id != camera.id { open(option) }
                    } label: {
                        if option.id == camera.id {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            } label: { chip }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(camera.name))
            .accessibilityHint("Choose another camera")
        } else {
            chip.accessibilityElement(children: .combine)
                .accessibilityLabel(Text(camera.name))
                .accessibilityValue(Text(statusText(phase)))
        }
    }

    private func statusText(_ phase: RoomCameraViewer.Phase) -> LocalizedStringKey {
        switch phase {
        case .choose: "Choose a Camera"
        case .connecting: "Connecting…"
        case .picture(.live): "Live"
        case .picture(.snapshot): session?.camera.map { snapshotText(viewer.stills.still(for: $0.id)) } ?? "Snapshot"
        case .picture(.sample): session?.camera?.mode == .snapshot ? "Sample Snapshot" : "Sample Feed"
        case .unreachable: "No Response"
        case .failed: "Camera Unavailable"
        }
    }

    private func status(_ phase: RoomCameraViewer.Phase) -> some View {
        Text(statusText(phase))
            .foregroundStyle(isLive(phase) ? Theme.good : Color.primary)
            .accessibilityIdentifier("room-camera-status-\(card.roomID)")
    }

    private func isLive(_ phase: RoomCameraViewer.Phase) -> Bool {
        if case .picture(.live) = phase { return true }
        return false
    }
}
