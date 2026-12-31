import SwiftUI
import UIKit

/// Budget's look (its `Theme.swift`, option A "blue, crisp"), copied in with only what this app
/// uses, plus the room's own colors: amber for lights that are on, teal for air, violet for
/// speakers and TVs (from the Bedroom mockup, 2026-12-06).
enum Theme {
    static let accent = Color(light: 0x2563EB, dark: 0x6EA0FF)
    static let ground = Color(light: 0xF3F4F2, dark: 0x111315)
    static let surface = Color(light: 0xFFFFFF, dark: 0x1B1E21)
    /// A card's edge, 0.5pt: black 7% / white 7%.
    static let cardEdge = Color(uiColor: UIColor { @Sendable traits in
        (traits.userInterfaceStyle == .dark ? UIColor.white : .black).withAlphaComponent(0.07)
    })
    /// Between a card's rows, 0.5pt: black 8% / white 8%.
    static let rowDivider = Color(uiColor: UIColor { @Sendable traits in
        (traits.userInterfaceStyle == .dark ? UIColor.white : .black).withAlphaComponent(0.08)
    })

    /// Lights that are on: amber, with its tint behind an icon or the Lights tile.
    static let light = Color(light: 0xF5B400, dark: 0xF5C33B)
    static let lightTint = Color(light: 0xFFF4D1, dark: 0x3A3112)
    /// A lit bulb drawn on its own (the Lights tile): amber in light mode, the softer gold in dark.
    static let bulb = Color(light: 0xF5B400, dark: 0xF2C66D)
    /// A group's bracket in the Lights sheet (12d).
    static let lamp = Color(light: 0xF5C842, dark: 0xE9B93A)
    /// A light's power squircle while it's on, and its glyph (12d): the room card's light gold
    /// fill and one amber glyph in light mode; solid gold with a dark glyph in dark mode.
    static let lampSquircle = Color(light: 0xFFF4D1, dark: 0xE9B93A)
    static let lampGlyph = Color(light: 0xF5B400, dark: 0x2A1E00)
    /// A light row's fill up to its level, and an open group's expand squircle.
    static let levelFill = Color(light: 0xFFF0C6, dark: 0x473916)
    static let levelInk = Color(light: 0x805900, dark: 0xFFDC87)
    /// Purifiers and fans.
    static let air = Color(light: 0x0EA5C6, dark: 0x38C6E3)
    static let airTint = Color(light: 0xDDF3F8, dark: 0x11343C)
    /// A purifier row's fill up to its speed (17), the teal twin of `levelFill` / `levelInk`.
    static let airFill = Color(light: 0xD2EEF5, dark: 0x134049)
    static let airInk = Color(light: 0x0B6479, dark: 0x9BE6F4)
    /// A purifier's power squircle while it's on, and its glyph (17), like the light's: pale teal
    /// with a teal glyph in light mode; solid teal with a dark glyph in dark mode.
    static let airSquircle = Color(light: 0xDDF3F8, dark: 0x38C6E3)
    static let airGlyph = Color(light: 0x0EA5C6, dark: 0x04262E)
    /// Humidifiers (22b: "more of a blue"): the air set's twin in a water blue, bluer than
    /// the purifier's teal and still apart from the app's accent.
    static let water = Color(light: 0x1F86E0, dark: 0x5FB0FF)
    static let waterTint = Color(light: 0xDDEDFC, dark: 0x112C47)
    static let waterFill = Color(light: 0xD3E7FB, dark: 0x14334F)
    static let waterInk = Color(light: 0x0B5296, dark: 0xA8D4FF)
    static let waterSquircle = Color(light: 0xDDEDFC, dark: 0x5FB0FF)
    static let waterGlyph = Color(light: 0x1F86E0, dark: 0x062039)
    /// A channel shown as a switch (31, from its mockup): the accent on a pale blue, set apart
    /// from the lights' gold and the air's teal.
    static let switchInk = Color(light: 0x2563EB, dark: 0x9DBDFF)
    static let switchFill = Color(light: 0xE3ECFD, dark: 0x22345A)
    /// A freezer's contact sensor while it's closed (35, from its mockup): pale ice blue, apart
    /// from the accent and the status colors.
    static let ice = Color(light: 0xE3EEF9, dark: 0x1C2C3D)
    static let iceInk = Color(light: 0x2F6FA8, dark: 0x9CC8F0)
    /// A shade's window (25, from its mockup): the frame, the cloth and its hem. The glass is
    /// `switchFill`.
    static let windowFrame = Color(light: 0xE7EAE6, dark: 0x30353A)
    static let shadeCloth = Color(light: 0xD5D9DF, dark: 0x474D56)
    static let shadeHem = Color(light: 0xC3C8D0, dark: 0x59606A)
    /// Speakers and TVs.
    static let media = Color(light: 0x7C3AED, dark: 0xA78BFA)
    static let mediaTint = Color(light: 0xEEE8FA, dark: 0x2E2647)
    /// The media popover's squircle while the TV is on or a speaker plays, and its glyph (21), like
    /// the purifier's: pale violet with a violet glyph in light mode; solid violet with a dark
    /// glyph in dark mode.
    static let mediaSquircle = Color(light: 0xEEE8FA, dark: 0xA78BFA)
    static let mediaGlyph = Color(light: 0x7C3AED, dark: 0x1E1238)
    /// Anything that's off: a tile, an icon's square.
    static let off = Color(light: 0xEDEEF0, dark: 0x2A2E33)
    /// A plain chip (a sensor's reading).
    static let chip = Color(light: 0xEEF0F4, dark: 0x2C2F36)
    static let chipText = Color(light: 0x4A4F5C, dark: 0xC8CCD6)
    /// Occupied, in Budget's funded green.
    static let good = Color(light: 0x12783F, dark: 0x6EE7A1)
    static let goodBackground = Color(light: 0xDCF5E6, dark: 0x123A26)
    /// Not responding / didn't respond, in Budget's needs-money amber.
    static let warning = Color(light: 0x6E4500, dark: 0xF2C66D)
    static let warningBackground = Color(light: 0xFBEBC8, dark: 0x3E3016)
    /// No Response, in Budget's over color (from the room view mockup, 2026-12-06).
    static let over = Color(light: 0x9A2C12, dark: 0xFF9C80)
    static let overBackground = Color(light: 0xFADDD5, dark: 0x45231A)
    /// A bar's fill in the warning and over colors (35, the mockup's `--amb-bar`, `--red-bar`).
    static let warningBar = Color(light: 0xC98A0B, dark: 0xE0A93A)
    /// A count on a warning (P3g): brighter than the icon it sits on, with a dark ink.
    static let warningBadge = Color(light: 0xF2C14E, dark: 0xF6D58A)
    static let warningBadgeInk = Color(light: 0x3A2600, dark: 0x3A2600)
    static let overBar = Color(light: 0xC2410C, dark: 0xF07A4F)
    /// The lines beside a room's scenes and what other devices start (F3.29, T17).
    static let scenesLine = Color(light: 0xC3C7CD, dark: 0x9AA0A9)
    static let devicesLine = Color(light: 0xBE9E7C, dark: 0xB0937A)
    /// Room Brightness (Room Patterns): a bright day's pale blue, with an ink for its icon.
    static let daylight = Color(light: 0xBFE3FC, dark: 0xD6EEFE)
    static let daylightInk = Color(light: 0x0B6AA8, dark: 0xCDEBFF)
    static let daylightTint = Color(light: 0xE3F3FE, dark: 0x173447)
    /// Daylight and lights that can't be told apart.
    static let mixedLight = Color(light: 0xB9BEC6, dark: 0x7C838D)
    static let sunLine = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0xC5 / 255, green: 0xCC / 255, blue: 0xD6 / 255, alpha: 0.5)
            : UIColor(red: 0x8A / 255, green: 0x93 / 255, blue: 0xA0 / 255, alpha: 0.6)
    })
    /// A quiet choice's icon, such as Home Usage's days and Vacant.
    static let slate = Color(light: 0x64748B, dark: 0x94A3B8)
    static let slateTint = Color(light: 0xE6EAF0, dark: 0x2A323C)
    /// Doors open, everywhere on Home Usage (F54, R10), with an ink for their icon on `slateTint`.
    static let door = Color(light: 0x7C8CA3, dark: 0x8797AD)
    static let doorInk = Color(light: 0x475569, dark: 0xC3CEDD)
    /// Locks unlocked: dark brown, and cream in dark, so it stands out in front of the doors.
    static let unlocked = Color(light: 0x6B4423, dark: 0xE3C7A6)
    static let unlockedTint = Color(light: 0xF1E4D6, dark: 0x3A2C1F)
    /// A lock or garage door in an automation, and the automations that lock up (F3.32, W5): the same brown.
    static let lockInk = unlocked
    static let lockFill = unlockedTint
    /// The lines over time that wasn't recorded (P3, the mockup's `--hatch`).
    static let hatch = Color(light: 0xB9BEC6, dark: 0x565C65)

    /// Air quality's zones, Excellent to Poor (F36, the mockup's `--z0` to `--z4`): status colors, apart
    /// from the accent and the rows' own, and lighter towards the middle so they differ without color.
    static let zones = [Color(light: 0x0B6B45, dark: 0x1A8F5D), Color(light: 0x6CC79A, dark: 0x74D3A3), Color(light: 0xEDC23A, dark: 0xF2D060),
                        Color(light: 0xE0641C, dark: 0xE8702A), Color(light: 0x98142A, dark: 0xBC2C46)]

    // The automation builder (12, from its mockup).
    /// A selected row, a tinted button.
    static let selection = Color(light: 0xE4ECFD, dark: 0x1D2C4C)
    /// A text field or a chip inside a card.
    static let field = Color(light: 0xF1F3F1, dark: 0x262A2E)
    /// Apple Intelligence: the sparkle, the model's badge.
    static let ai = Color(light: 0x6A45C4, dark: 0xC4B2F7)
    static let aiTint = Color(light: 0xEEE8FA, dark: 0x2E2647)
    /// A button in a purple row, with white text (W2a, H6).
    static let aiFill = Color(light: 0x6A45C4, dark: 0x7A57D6)

    // Scene colors beyond the room's own (16).
    static let orange = Color(light: 0xEA580C, dark: 0xFB923C)
    static let orangeTint = Color(light: 0xFFEDD5, dark: 0x43230F)
    static let pink = Color(light: 0xDB2777, dark: 0xF472B6)
    static let pinkTint = Color(light: 0xFCE7F3, dark: 0x45192F)
    static let indigo = Color(light: 0x4F46E5, dark: 0x818CF8)
    static let indigoTint = Color(light: 0xE0E7FF, dark: 0x232553)
}

extension View {
    /// A card: white on the page's gray, with a 0.5pt edge and a soft two-layer shadow (Budget's
    /// `groupCard()`).
    func groupCard() -> some View {
        modifier(GroupCard())
    }
}

extension Color {
    /// `nonisolated` matters: UIKit resolves dynamic colors on whatever thread is rendering, and a
    /// main-actor provider crashes there under Swift 6's runtime isolation checks.
    nonisolated init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { @Sendable traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

private extension UIColor {
    nonisolated convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

private struct GroupCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        content
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardEdge, lineWidth: 0.5) }
            // Near and far: y1 blur 2, y8 blur 20 (24 in dark). A SwiftUI radius is about half a blur.
            .shadow(color: .black.opacity(dark ? 0.4 : 0.05), radius: 1, y: 1)
            .shadow(color: .black.opacity(dark ? 0.35 : 0.06), radius: dark ? 12 : 10, y: 8)
    }
}
