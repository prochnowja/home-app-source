import SwiftUI
import Testing
@testable import HomeApp

/// P3d - Home Usage as a screen of its own: what makes it draw again, and what it keeps.
@MainActor
struct HomeUsageScreenTests {
    private func answer(_ library: UsageLibrary, _ devices: [HomeUsageDevice], _ range: HomeUsageRange = .week, now: Date = .now) async throws -> HomeUsageReport {
        guard case .report(let report) = await library.homeUsage(devices, range: range, now: now) else {
            throw CocoaError(.coderValueNotFound)
        }
        return report
    }

    @Test func theSameNumbersReadAgainAreTheSameReport() async throws {
        let library = SampleUsage.library(), devices = HomeUsageTests.sampleDevices(), now = Date.now
        let first = try await answer(library, devices, now: now)
        // iCloud was asked, and nothing was new.
        library.sampleChecked(hasNewData: false)
        #expect(try await answer(library, devices, now: now).id == first.id)
        // Something came in, about today: the full days say the same.
        library.sampleChecked(hasNewData: true)
        let again = try await answer(library, devices, now: now.addingTimeInterval(60))
        #expect(again.id == first.id && again.heartbeat != first.heartbeat)
        // Other devices are other numbers.
        #expect(try await answer(library, Array(devices.dropFirst()), now: now).id != first.id)
    }

    @Test func onlyWhatICloudBringsAsksForAnotherReport() async throws {
        let library = SampleUsage.library(), model = HomeUsageModel()
        model.found(HomeUsageTests.sampleDevices())
        await model.load(library)
        let before = model.request(library)
        library.sampleChecked(hasNewData: false)
        #expect(model.request(library) == before)
        library.sampleChecked(hasNewData: true)
        #expect(model.request(library) != before)
    }

    /// The last numbers stay up, marked as behind, until the next are ready.
    @Test func theLastReportStaysUntilTheNextIsReady() async throws {
        let library = SampleUsage.library(), model = HomeUsageModel()
        model.found(HomeUsageTests.sampleDevices())
        #expect(model.answer == nil && !model.isBehind)
        await model.load(library)
        #expect(!model.isBehind)
        model.range = .week
        #expect(model.isBehind)
        guard case .report(let shown) = model.answer else { Issue.record("no report"); return }
        // It opens on 30 Days.
        #expect(shown.usage.range == .month)
        await model.load(library)
        guard case .report(let next) = model.answer else { Issue.record("no report"); return }
        #expect(!model.isBehind && next.usage.range == .week)
    }

    /// A page for a kind the picked room doesn't have closes; one it has stays open (H13).
    @Test func pickingARoomClosesAKindItDoesNotHave() throws {
        let model = HomeUsageModel(), devices = HomeUsageTests.sampleDevices()
        model.found(devices)
        let withDoors = Set(devices.filter { $0.kind == .doors }.map(\.roomID))
        let without = try #require(devices.first { !withDoors.contains($0.roomID) }), with = try #require(devices.first { $0.kind == .doors })
        model.openKind = .doors
        model.pick(HomeUsageRoom(id: with.roomID, name: with.room))
        #expect(model.openKind == .doors)
        model.pick(HomeUsageRoom(id: without.roomID, name: without.room))
        #expect(model.openKind == nil && model.selection.room?.id == without.roomID)
    }

    // MARK: All Together's hidden types (T2)

    @Test func hiddenTypesAreKeptForEachRoom() throws {
        let name = "HomeUsageScreenTests.hidden", defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        var hidden = HomeUsageHidden(defaults)
        #expect(hidden[nil].isEmpty && hidden["den"].isEmpty)
        hidden.toggle(.doors, in: "den")
        hidden.toggle(.air, in: nil)
        // Touch and hold: only that one, of what the room has.
        hidden.showOnly(.lights, of: [.inUse, .lights, .media], in: "attic")
        // As the next launch reads them.
        var again = HomeUsageHidden(defaults)
        #expect(again["den"] == [.doors] && again[nil] == [.air] && again["attic"] == [.inUse, .media])
        #expect(HomeUsageHidden(defaults, isSample: true)["den"].isEmpty)
        again.toggle(.doors, in: "den")
        #expect(HomeUsageHidden(defaults)["den"].isEmpty)
    }

    /// iPad has the card until a kind is picked; the numbers' room stays theirs until the next are ready.
    @Test func theCardIsForTheRoomTheNumbersAreFor() async throws {
        let library = SampleUsage.library(), model = HomeUsageModel(), devices = HomeUsageTests.sampleDevices()
        model.found(devices)
        await model.load(library)
        guard case .report(let report) = model.answer else { Issue.record("no report"); return }
        #expect(model.selection.shownKind(report) == nil && model.shownRoom == nil)
        let device = try #require(devices.first)
        model.pick(HomeUsageRoom(id: device.roomID, name: device.room))
        #expect(model.shownRoom == nil && model.isBehind)
        await model.load(library)
        #expect(model.shownRoom == device.roomID)
        model.selection.kind = .lights
        #expect(model.selection.shownKind(report) == .lights)
    }

    @Test func columns() {
        #expect(HomeUsageLayout(width: 1210).isWide && HomeUsageLayout(width: 1210).overview == 360)
        #expect(HomeUsageLayout(width: 1210).squareHeight > HomeUsageLayout(width: 402).squareHeight)
        #expect(!HomeUsageLayout(width: 402).isWide && !HomeUsageLayout(width: 1210, isLargeText: true).isWide)
        // The kind has the most room in the narrowest window with two columns.
        #expect(HomeUsageLayout(width: 680).overview < (680 - 32) / 2)
    }

    /// Every room lists every scene in the home; each is one entry, and a value changing isn't news.
    @Test func eachSceneIsReadOnce() {
        let scenes = SampleLargeHome.scenes(now: .now)
        let rooms = SampleLargeHome.grow([])
        #expect(UsageSceneNames.Scenes(rooms) == UsageSceneNames.Scenes(Array(rooms.prefix(1))))
        var changed = rooms
        changed[0].homeScenes[0].isActive = true
        changed[0].homeScenes[0].lastRun = .now
        changed[0].lights[0].channels[0].isOn.toggle()
        #expect(UsageSceneNames.Scenes(changed) == UsageSceneNames.Scenes(rooms))
        #expect(UsageSceneNames(rooms: rooms)[UsageID.scene(scenes[3].name)] == scenes[3].name)
        changed[0].homeScenes[0].name = "Another Name"
        #expect(UsageSceneNames.Scenes(changed) != UsageSceneNames.Scenes(rooms))
    }

    // MARK: Cameras behind it

    private final class Request: RoomCameraRequest {
        var receive: ((RoomCameraEvent) -> Void)?
        private(set) var isFinished = false
        func start() { receive?(.picture(.sample)) }
        func stop() { isFinished = true }
    }

    private static let camera = RoomCamera(id: "camera", name: "Camera", controls: .live, reachable: true)

    @Test func openCamerasStopBehindItAndRunAgainAfter() throws {
        let viewer = RoomCameraViewer(), screen = UUID()
        let card = RoomCameraViewer.Card(screenID: screen, roomID: "room", areaID: nil)
        var made: [Request] = []
        viewer.open(Self.camera, in: card) { _ in made.append(Request()); return made.last }
        viewer.cover(screen)
        #expect(made.count == 1 && made[0].isFinished)
        // Going behind another screen also reads as scrolling away, which would close it.
        viewer.leave(card)
        #expect(viewer.session(for: card)?.isSuspended == true)
        // Covered again as it disappears, or shown to the card by a turn: still stopped, still kept.
        viewer.cover(screen)
        viewer.resume(card)
        #expect(made.count == 1)
        viewer.uncover(screen)
        #expect(made.count == 2 && !made[1].isFinished && viewer.session(for: card)?.isSuspended == false)
        // Scrolling away closes it again, as before.
        viewer.leave(card)
        #expect(viewer.session(for: card) == nil)
    }

    @Test func aScreenLeftWhileCoveredClosesItsCameras() {
        let viewer = RoomCameraViewer(), room = UUID(), rooms = UUID()
        let card = RoomCameraViewer.Card(screenID: room, roomID: "room", areaID: nil)
        viewer.open(Self.camera, in: card) { _ in Request() }
        viewer.cover(room)
        viewer.uncover(rooms)
        #expect(viewer.sessions.isEmpty)
    }
}
