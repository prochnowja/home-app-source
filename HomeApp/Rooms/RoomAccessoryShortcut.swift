import SwiftUI

struct RoomAccessoryShortcut: View {
    let device: Device
    let roomName: String
    let writing: Bool
    /// A fan's light on the same accessory (18, 18b): its Light toggle in the fan's popover, and
    /// gold on the fan's icon while it's on. It has no squircle of its own.
    var fanLight: Device?
    /// The room's air quality on a purifier's squircle when it's Fair or worse (19).
    var airBadge: RoomReadings.Badge?
    /// The room's readings, for a humidifier's own temperature and humidity chips (22).
    var readings: [SensorReading] = []
    let write: ([ChannelWrite]) async -> Void

    @Environment(\.lightAccessoryStore) private var accessoryStore
    @ScaledMetric(relativeTo: .body) private var diameter = 58.0
    @State private var showingDetails: Bool
    @State private var showingMatch = false

    // The media and switch popovers' place on iPhone (21d, 24).
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.verticalSizeClass) private var heightClass
    /// The player's height with its arrow and margins, everything showing; more only makes the
    /// popover cover a little more of the icon.
    @ScaledMetric(relativeTo: .body) private var playerHeight = 660.0
    @State private var popoverAnchor: CGRect?
    /// Finding the icon's place, only as its popover opens, so scrolling measures nothing.
    @State private var locating: Bool

    init(device: Device, roomName: String, writing: Bool, initiallyShowingDetails: Bool = false,
         fanLight: Device? = nil, airBadge: RoomReadings.Badge? = nil,
         readings: [SensorReading] = [], write: @escaping ([ChannelWrite]) async -> Void) {
        self.device = device
        self.roomName = roomName
        self.writing = writing
        self.fanLight = fanLight
        self.airBadge = airBadge
        self.readings = readings
        self.write = write
        let media = device.kind == .television || device.kind == .speaker
        // `-sampleSlide switch` (debug): the switch's popover opens (24).
        let sample = device.kind == .powerSwitch && SampleHomeStore.SlideSample.opens(device.channels.first?.id ?? "")
        _showingDetails = State(initialValue: initiallyShowingDetails && !media)
        _locating = State(initialValue: initiallyShowingDetails && media || sample)
    }

    /// The squircle's icon: a fan with a light and no chosen icon shows the light-and-fan symbol (18b).
    private var icon: String {
        guard device.kind == .fan else { return device.icon }
        return FanLight.icon(chosen: LightIcons.shared.chosen(for: device), kindDefault: device.systemImage,
                             hasLight: fanLight != nil)
    }

    /// A fan's light (18b) or a humidifier's night light (22) shows on its glyph.
    private var hasOwnLight: Bool { device.kind == .fan || device.kind == .humidifier }

    /// Remove from Apple Home (item 4). Looked up only while the popover shows, so the Rooms
    /// screen's renders don't touch HomeKit for it (32).
    private var removal: AccessoryRemoval? { accessoryStore?.accessoryRemoval(for: device) }

    private var isMedia: Bool { device.kind == .television || device.kind == .speaker }

    /// "fan" or "switch" for an on/off channel shown as one (31), so VoiceOver says what it is.
    private var shownAsWord: String? {
        guard RoomArrangement.offersShowAs(device) else { return nil }
        switch device.kind {
        case .fan: return String(localized: "fan")
        case .powerSwitch: return String(localized: "switch")
        default: return nil
        }
    }
    private var playing: Bool { device.reachable && device.mediaPlaying == true }

    /// The TV with its television in Apple Home (21e), worked out as its popover does; nil for the rest.
    private var television: MediaPopoverState? {
        device.television == nil ? nil : MediaPopoverState(device, power: device.bridgePower.map { .init($0) })
    }

    private var hasDetails: Bool {
        isMedia || !device.reachable || !device.channels.isEmpty
    }

    private var status: String {
        if isMedia { return television?.status ?? device.mediaStatus }
        if !device.reachable { return String(localized: "No Response") }
        return device.valueText
    }

    var body: some View {
        Button(action: activate) {
            let size = min(diameter, 74)
            let television = television
            let active = television?.lit ?? (device.reachable && (device.isOn || playing))
            Group {
                if let television, let screen = television.screen {
                    TelevisionGlyph(screen: screen, speakers: device.tvSpeakerSymbols, playing: television.playing, size: size,
                                    backing: active ? device.tint : Theme.off, waves: device.color)
                } else if isMedia {
                    RoomMediaGlyph(device: device, playing: playing, size: size)
                } else {
                    // A fan that's on spins its blades at its speed (18, A6, 18c); its light is
                    // gold while it's on (18b), whether the fan is on or off. A humidifier that's on
                    // sends mist up from its glyph (22b); its night light has no mark or squircle here.
                    DeviceSymbol(name: icon, active: active, animates: true,
                                 spin: device.kind == .fan ? FanSpeed.spinSpeed(device.isAuto ? nil : device.speedLevel) : nil,
                                 lightOn: device.kind == .fan ? fanLight.map { $0.reachable && $0.isOn } : nil,
                                 mist: device.kind == .humidifier)
                        .font(.system(size: size * 0.39, weight: .semibold))
                }
            }
                .foregroundStyle(active ? device.color : Color.secondary)
                .frame(width: size, height: size)
                .background(active ? device.tint : Theme.off, in: RoomShortcutShape())
                .contentShape(RoomShortcutShape())
                .opacity(writing ? 0.55 : 1)
                // The room's air quality when it's Fair or worse (19, A4), on the squircle's corner.
                .overlay(alignment: .topTrailing) {
                    if let airBadge {
                        RoomAirBadge(badge: airBadge)
                            .offset(x: 8, y: -7)
                    }
                }
        }
        .buttonStyle(RoomShortcutStyle(showDetails: showDetails))
        .accessibilityRepresentation {
            Button(action: activate) {
                // What an on/off channel shows as, after its name ("Ceiling Fan, fan", 31).
                let name = [device.name, device.subtitle, shownAsWord].compactMap { $0 }.joined(separator: ", ")
                if let airBadge {
                    Text("\(roomName) \(name), Air quality \(airBadge.word)")
                } else {
                    Text("\(roomName) \(name)")
                }
            }
            .accessibilityValue(Text(hasOwnLight ? FanLight.accessibilityValue(status: status, light: fanLight) : status))
            .accessibilityActions {
                if hasDetails {
                    Button(device.bridgePlayback == nil ? "Show accessory controls" : "Show now playing",
                           action: showDetails)
                }
            }
        }
        .lightMatchCover(device: device.kind == .light ? device : nil, isPresented: $showingMatch)
        .overlay {
            if locating {
                GeometryReader { proxy in
                    Color.clear.onAppear { showFitted(from: proxy.frame(in: .global)) }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .popover(isPresented: $showingDetails, attachmentAnchor: .rect(popoverAnchor.map { .rect($0) } ?? .bounds)) {
            if isMedia {
                // Option B (21): the room card's icon as the header's, and an Apple TV's power.
                MediaPopover(device: device, removal: removal)
                    .popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else if device.kind == .powerSwitch {
                // The outlet's slide (24).
                SwitchPopover(device: device, removal: removal)
            } else if device.kind == .light || device.kind == .outlet {
                // A light's settings, as from its icon in the Lights sheet (12d).
                LightSettingsPopover(device: device) {
                    showingDetails = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        showingMatch = true
                    }
                }
                .popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else if device.kind == .purifier {
                // The light row in teal (17), from holding its squircle like a light.
                PurifierPopover(device: device, writing: writing, removal: removal, write: write)
                    .popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else if device.kind == .fan {
                // Option B (18): the light row in teal, the toggles, and its light's row.
                FanPopover(device: device, light: fanLight, writing: writing, write: write, removal: removal)
                    .popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else if device.kind == .humidifier {
                // Option A (22): the target bar in teal, Mist, the toggles, and the night light.
                HumidifierPopover(device: device, light: fanLight, readings: readings, writing: writing, write: write,
                                 removal: removal)
                    .popoverContent(width: 380, padding: 24, fitsHeight: false)
            } else {
                DevicePopoverPages(source: .device(device), removal: removal) {
                    LiveAccessoryPopover(device: device, writing: writing, write: write)
                }
                .popoverContent()
            }
        }
    }

    private func activate() {
        // The TV's power is in its popover (21e).
        if !device.reachable || device.channels.isEmpty || device.tapOpensTelevision {
            showDetails()
        } else if !writing {
            let requests = device.channels.map { ChannelWrite(channelID: $0.id, on: !device.isOn, level: nil) }
            Task { await write(requests) }
        }
    }

    private func showDetails() {
        guard hasDetails else { return }
        if isMedia || device.kind == .powerSwitch { locating = true } else { showingDetails = true }
    }

    /// Opens the player, or a switch's slide (24), from the icon, or on iPhone from where it fits
    /// whole (21d). iPad has room.
    private func showFitted(from icon: CGRect) {
        locating = false
        popoverAnchor = nil
        if widthClass == .compact || heightClass == .compact {
            if device.kind == .powerSwitch {
                popoverAnchor = MediaPopoverAnchor.offset(from: icon, height: playerHeight)
            } else if device.bridgePlayback != nil || device.television != nil {
                popoverAnchor = MediaPopoverAnchor.offset(from: icon, height: (television ?? MediaPopoverState(device)).nowPlaying == nil
                                                              ? playerHeight / 2 : playerHeight)
            }
        }
        // The popover reads its anchor as it opens, so the new one has to be in place first.
        Task { showingDetails = true }
    }
}
