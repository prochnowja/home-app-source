import SwiftUI

/// A scene that nothing runs by itself, on the room's day (F3b, R1; F3.17): a tap on Run runs it as the
/// room's scene list does, and says when it didn't. A right-click or a long press on the rest of the row
/// opens the scene's page, as in the scene selector (F3.34).
struct SceneRunRow: View {
    let scene: RoomScene
    let isVacuum: Bool
    var part: RoomPart?
    /// Under its name.
    let caption: String?
    /// It sets other rooms too, said as an automation's row says it.
    var alsoElsewhere = false
    let run: () async -> Bool
    let showDetails: () -> Void

    @State private var isRunning = false
    @State private var failed = false
    private let icons = SceneIcons.shared

    var body: some View {
        HStack(spacing: 10) {
            label
                .contentShape(.rect)
                .gesture(HoldGesture { _ in showDetails() })
                .onSecondaryClick(perform: showDetails)
                .accessibilityAction(named: Text("Scene Details"), showDetails)
            if isRunning {
                ProgressView().frame(minWidth: 44, minHeight: 44).accessibilityLabel(Text("Running"))
            } else {
                SquircleButton(label: "Run", systemImage: "play.fill") { start() }
                    .accessibilityLabel(Text("Run \(AccentNames.shown(scene.name))"))
                    .accessibilityHint("Runs the scene")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var label: some View {
        let color = icons.color(for: scene, part: part)
        return HStack(spacing: 10) {
            IconSquare(systemImage: icons.symbol(for: scene, isVacuum: isVacuum, part: part), color: color.color, tint: color.tint, active: true, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(AccentNames.shown(scene.name)).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                if failed {
                    Text("Didn’t run").font(.footnote.weight(.semibold)).foregroundStyle(Theme.over)
                } else if let under { under.font(.footnote).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// Its caption, with a house and "Other Rooms" where it sets those too.
    private var under: Text? {
        guard alsoElsewhere else { return caption.map { Text($0) } }
        let house = Image(systemName: "house")
        return (caption.map { Text("\($0) \(house) Other Rooms") } ?? Text("\(house) Other Rooms"))
            .accessibilityLabel(caption.map { Text("\($0), also sets other rooms") } ?? Text("Also sets other rooms"))
    }

    private func start() {
        (isRunning, failed) = (true, false)
        Task {
            failed = await !run()
            isRunning = false
        }
    }
}

/// The Good Morning scene, where nothing runs it by itself (F3b, R1).
struct MorningSceneRow: View {
    let scene: RoomScene
    let isVacuum: Bool
    /// Once there are enough days to say.
    let usual: BedroomMorning?
    let run: () async -> Bool
    let showDetails: () -> Void

    var body: some View {
        SceneRunRow(scene: scene, isVacuum: isVacuum, part: .goodMorning, caption: usual.map { String(localized: "Usually around \(SuggestionText.time($0.time))") },
                    run: run, showDetails: showDetails)
    }
}

/// Any other scene of the room that's run by hand (F3.17): at its usual time on the line, or under
/// Available Scenes.
struct HandSceneRow: View {
    let scene: RoomScene
    let hand: HandScene
    let runs: HandSceneRuns
    let isVacuum: Bool
    var part: RoomPart?
    /// What was recorded is for Setup, as on the scene's page.
    let showsRecord: Bool
    let run: () async -> Bool
    let showDetails: () -> Void

    var body: some View {
        SceneRunRow(scene: scene, isVacuum: isVacuum, part: part, caption: runs.text(showsRecord: showsRecord), alsoElsewhere: hand.alsoElsewhere,
                    run: run, showDetails: showDetails)
    }
}
