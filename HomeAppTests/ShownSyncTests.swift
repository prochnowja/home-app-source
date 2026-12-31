import CloudKit
import Foundation
import SwiftData
import Testing
@testable import HomeApp

/// Show As and Add Relay on a person's other devices (F50, E9). Two devices with their own IDs for the same
/// made-up home, and the Mac's directory between them.
@MainActor
struct ShownSyncTests {
    nonisolated private static let names = ["Wall Switch", "Plug", "Second Switch", "Lamp"]

    /// One device: its own IDs, what its rooms store, and what it last passed on.
    nonisolated private struct Side {
        let prefix: String
        var rooms: [String: String]
        var kinds: [String: ShownAs] = [:]
        var relays: [String: String] = [:]
        var keeper = ShownKeeper()
        var names = ShownSyncTests.names

        init(_ prefix: String) {
            self.prefix = prefix
            rooms = Dictionary(uniqueKeysWithValues: ShownSyncTests.names.indices.map { ("\(prefix)\($0)", "\(prefix)-den") })
        }

        var identities: [UsageServiceIdentity] { ShownSyncTests.identities(prefix, names) }

        mutating func settle(_ shown: inout UsageShown, _ directory: UsageDirectory = ShownSyncTests.directory(), at now: Double) {
            for _ in 0..<2 {
                let services = rooms.map { ShownKeeper.Service(service: $0, room: $1, kind: kinds[$0] ?? .light, relay: relays[$0]) }
                for change in keeper.settle(services, keys: UsageKeys(identities), directory: directory, shown: &shown, now: ShownSyncTests.at(now)) {
                    switch change.part {
                    case .kind(_, let to): kinds[change.service] = to == .light ? nil : to
                    case .relay(_, let to):
                        relays = relays.filter { $0.key != change.service && $0.value != to && $0.key != to && $0.value != change.service }
                        relays[change.service] = to
                    }
                }
            }
        }
    }

    nonisolated private static func at(_ second: Double) -> Date { Date(timeIntervalSince1970: 1_770_000_000 + second) }

    nonisolated private static func identities(_ prefix: String, _ names: [String]) -> [UsageServiceIdentity] {
        names.enumerated().map { UsageServiceIdentity(service: "\(prefix)\($0)", accessory: "\(prefix)-a\($0)", roomName: "Den", accessoryName: $1, serviceName: $1, type: "switch", kind: "switch") }
    }

    nonisolated private static func directory(_ names: [String] = names) -> UsageDirectory {
        var directory = UsageDirectory()
        directory.update(with: identities("mac", names))
        return directory
    }

    // MARK: Between devices

    @Test func choicesFromBeforeReachTheOthersWithoutATap() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.kinds = ["pad0": .fan, "pad2": .powerSwitch]
        pad.relays = ["pad0": "pad1"]
        // The one without any goes first, and says nothing.
        phone.settle(&shown, at: 0)
        #expect(shown == UsageShown())
        pad.settle(&shown, at: 10)
        phone.settle(&shown, at: 20)
        #expect(phone.kinds == ["phone0": .fan, "phone2": .powerSwitch] && phone.relays == ["phone0": "phone1"])
        let settled = shown
        pad.settle(&shown, at: 30)
        phone.settle(&shown, at: 40)
        #expect(shown == settled)
        #expect(pad.kinds == ["pad0": .fan, "pad2": .powerSwitch] && pad.relays == ["pad0": "pad1"])
    }

    @Test func aLaterChangeStandsAndCanBeTakenBack() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.kinds["pad0"] = .fan
        pad.relays["pad0"] = "pad1"
        pad.settle(&shown, at: 0)
        phone.settle(&shown, at: 10)
        phone.kinds["phone0"] = nil
        phone.relays["phone0"] = nil
        phone.settle(&shown, at: 20)
        pad.settle(&shown, at: 30)
        #expect(pad.kinds.isEmpty && pad.relays.isEmpty)
        // A clock that's behind changes nothing about that.
        pad.kinds["pad0"] = .powerSwitch
        pad.settle(&shown, at: -500)
        phone.settle(&shown, at: 40)
        #expect(phone.kinds == ["phone0": .powerSwitch] && phone.relays.isEmpty)
    }

    /// Both chose something else before they were shared: they end up with the same, whichever it is.
    @Test func twoDevicesThatDifferedAgree() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.kinds["pad0"] = .fan
        phone.kinds["phone0"] = .powerSwitch
        phone.kinds["phone3"] = .fan
        pad.settle(&shown, at: 0)
        phone.settle(&shown, at: 1)
        pad.settle(&shown, at: 2)
        #expect(pad.kinds == ["pad0": .fan, "pad3": .fan] && phone.kinds == ["phone0": .fan, "phone3": .fan])
    }

    @Test func aRelayIsInOnePairOnly() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.settle(&shown, at: 0)
        phone.settle(&shown, at: 0)
        // Away from each other, each gives another switch the same relay.
        var fromPhone = shown
        pad.relays = ["pad0": "pad1"]
        pad.settle(&shown, at: 10)
        phone.relays = ["phone2": "phone1"]
        phone.settle(&fromPhone, at: 20)
        #expect(shown.merged(with: fromPhone) == fromPhone.merged(with: shown))
        shown = shown.merged(with: fromPhone)
        for time in [30.0, 40, 50] {
            pad.settle(&shown, at: time)
            phone.settle(&shown, at: time + 5)
        }
        #expect(pad.relays == ["pad2": "pad1"] && phone.relays == ["phone2": "phone1"])
        // Taken away, the first one doesn't come back.
        phone.relays = [:]
        phone.settle(&shown, at: 60)
        pad.settle(&shown, at: 70)
        #expect(pad.relays.isEmpty && phone.relays.isEmpty)
        // And it can be picked again.
        pad.relays = ["pad0": "pad1"]
        pad.settle(&shown, at: 80)
        phone.settle(&shown, at: 90)
        #expect(pad.relays == ["pad0": "pad1"] && phone.relays == ["phone0": "phone1"])
    }

    @Test func aChoiceStaysWithItsDevice() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.kinds["pad0"] = .fan
        pad.settle(&shown, at: 0)
        phone.settle(&shown, at: 0)
        let before = shown
        // Two swapped names, and the Mac hasn't heard of it yet.
        pad.names.swapAt(0, 3)
        pad.settle(&shown, at: 10)
        #expect(shown == before && pad.kinds == ["pad0": .fan])
        // In another room, whose choices are its own, it's a fan too.
        phone.rooms["phone0"] = "phone-loft"
        phone.kinds["phone0"] = nil
        phone.settle(&shown, at: 20)
        #expect(shown == before && phone.kinds == ["phone0": .fan])
        // While it isn't in the home, nothing is said about it.
        pad.rooms["pad0"] = nil
        pad.kinds = [:]
        pad.settle(&shown, at: 30)
        #expect(shown == before)
    }

    /// The Mac has another ID for a switch that was paired again, and it hears of it late.
    @Test func aSwitchPairedAgainKeepsItsRelay() {
        var pad = Side("pad"), phone = Side("phone"), shown = UsageShown()
        pad.settle(&shown, at: 0)
        pad.relays = ["pad0": "pad1"]
        pad.settle(&shown, at: 10)
        // Another service with the same name, and the relay picked for it again.
        pad.rooms["pad0"] = nil
        pad.rooms["padNew"] = "pad-den"
        pad.relays = ["padNew": "pad1"]
        func settle(_ directory: UsageDirectory, at now: Double) {
            var identities = pad.identities
            identities[0].service = "padNew"
            for _ in 0..<2 {
                let services = pad.rooms.map { ShownKeeper.Service(service: $0, room: $1, kind: .light, relay: pad.relays[$0]) }
                #expect(pad.keeper.settle(services, keys: UsageKeys(identities), directory: directory, shown: &shown, now: Self.at(now)).isEmpty)
            }
        }
        settle(Self.directory(), at: 20)
        var directory = Self.directory(), macs = Self.identities("mac", Self.names)
        macs[0].service = "macNew"
        directory.update(with: macs)
        settle(directory, at: 30)
        phone.settle(&shown, directory, at: 40)
        #expect(phone.relays == ["phone0": "phone1"])
    }

    /// Another device's later choice comes in between storing one and reading it back.
    @Test func whatWasStoredForAnotherDeviceIsntItsOwnChange() {
        var keeper = ShownKeeper(), shown = UsageShown(), kind = ShownAs.light
        func settle(at now: Double) -> [ShownKeeper.Change] {
            keeper.settle([.init(service: "pad0", room: "den", kind: kind, relay: nil)], keys: UsageKeys(Self.identities("pad", Self.names)), directory: Self.directory(), shown: &shown, now: Self.at(now))
        }
        #expect(settle(at: 0).isEmpty)
        shown.set(.fan, of: UsageID.home("mac0"), at: Self.at(10))
        #expect(settle(at: 20).map(\.part) == [.kind(from: .light, to: .fan)])
        kind = .fan
        shown.set(.powerSwitch, of: UsageID.home("mac0"), at: Self.at(30))
        #expect(settle(at: 40).map(\.part) == [.kind(from: .fan, to: .powerSwitch)])
    }

    @Test func oneThatCantBeToldApartIsLeftAlone() {
        var pad = Side("pad"), shown = UsageShown()
        pad.names[3] = pad.names[0]
        pad.kinds["pad0"] = .fan
        pad.settle(&shown, Self.directory(pad.names), at: 0)
        #expect(shown == UsageShown() && pad.kinds == ["pad0": .fan])
    }

    // MARK: The record

    private func makeStore() async -> UsageStore {
        let container = HomeData.container(inMemory: true)
        return await Task.detached { UsageStore(modelContainer: container) }.value
    }

    private func incoming(_ value: some Encodable, _ name: String) throws -> UsageStore.Incoming {
        .init(name: name, payload: try UsagePayload.encode(value), systemFields: Data([1]))
    }

    private func services(_ kind: ShownAs) -> [ShownKeeper.Service] { [.init(service: "pad0", room: "den", kind: kind, relay: nil)] }

    @Test func nothingIsSharedBeforeICloudAnswers() async throws {
        let store = await makeStore(), identities = Self.identities("pad", Self.names)
        #expect(try await store.settleShown(services(.fan), identities: identities) == nil)
        try await store.askedForShared()
        // Nor before it's known which device is which.
        #expect(try await store.settleShown(services(.fan), identities: identities) == nil)
        try await store.received([incoming(Self.directory(), UsageStore.directoryName)], deleted: [])
        #expect(try await store.settleShown(services(.fan), identities: identities) == [])
        #expect(await store.pending().saves == [UsageStore.shownName])
        // The Mac's ID for it, and no name.
        #expect(await Array(store.shown().devices.keys) == [UsageID.home("mac0")])
        let payload = try #require(await store.payload(UsageStore.shownName))
        let text = String(decoding: try (payload as NSData).decompressed(using: .lzma) as Data, as: UTF8.self)
        for word in ["wall", "den", "pad0", "mac0"] { #expect(!text.localizedCaseInsensitiveContains(word)) }
        // Taken back, and signed out before that was sent: it's asked again first.
        #expect(try await store.settleShown(services(.light), identities: identities) == [])
        try await store.clear()
        #expect(await !store.knowsShown)
        // Signed in again, what was never sent stands over what's older in iCloud.
        var older = UsageShown()
        older.set(.fan, of: UsageID.home("mac0"), at: Self.at(0))
        try await store.received([incoming(Self.directory(), UsageStore.directoryName), incoming(older, UsageStore.shownName)], deleted: [])
        #expect(try await store.settleShown(services(.light), identities: identities) == [])
        #expect(await store.shown().devices[UsageID.home("mac0")]?.kind?.value == "light")
    }

    @Test func aNewerVersionsRecordIsntWrittenOver() async throws {
        let store = await makeStore()
        try await store.askedForShared()
        let newer = try incoming(UsageShown(version: 2), UsageStore.shownName)
        try await store.received([incoming(Self.directory(), UsageStore.directoryName), newer], deleted: [])
        #expect(try await store.settleShown(services(.fan), identities: Self.identities("pad", Self.names)) == nil)
        #expect(await store.payload(UsageStore.shownName) == newer.payload)
    }

    @Test func twoDevicesCopiesArePutTogether() async throws {
        let store = await makeStore()
        try await store.askedForShared()
        try await store.received([incoming(Self.directory(), UsageStore.directoryName)], deleted: [])
        _ = try await store.settleShown(services(.fan), identities: Self.identities("pad", Self.names))
        var theirs = UsageShown()
        theirs.set(.powerSwitch, of: UsageID.home("mac3"), at: Self.at(0))
        let sync = UsageSync(store: store, role: .reader) { _, _ in }
        #expect(sync.isSent(UsageStore.shownName))
        #expect(try await !sync.refused([.init(name: UsageStore.shownName, code: .serverRecordChanged, systemFields: Data([1]), incoming: incoming(theirs, UsageStore.shownName))]))
        #expect(await store.shown().devices.count == 2)
        #expect(await store.pending().saves == [UsageStore.shownName])
    }

    // MARK: The rooms

    @Test func whatOthersChoseIsStoredInTheRoom() throws {
        let container = HomeData.container(inMemory: true), context = container.mainContext
        RoomLightsEditing.setShownAs("c", .fan, roomID: "den", existing: nil, in: context)
        RoomLightsEditing.save(context)
        let changes = [ShownKeeper.Change(service: "a", room: "den", part: .kind(from: .light, to: .fan)),
                       .init(service: "a", room: "den", part: .relay(from: nil, to: "b")),
                       // Changed here meanwhile.
                       .init(service: "c", room: "den", part: .kind(from: .light, to: .powerSwitch)),
                       .init(service: "d", room: "loft", part: .kind(from: .light, to: .powerSwitch))]
        #expect(RoomLightsEditing.apply(changes, in: context))
        let all = RoomLightsEditing.all(in: context), den = RoomLightsEditing.choices(of: RoomLightsEditing.find("den", in: all))
        #expect(den.fanChannelIDs == ["a", "c"] && den.relays == ["a": "b"] && den.switchChannelIDs.isEmpty)
        #expect(RoomLightsEditing.choices(of: RoomLightsEditing.find("loft", in: all)).switchChannelIDs == ["d"])
        #expect(RoomLightsEditing.shown(["a": "den"], in: context) == [.init(service: "a", room: "den", kind: .fan, relay: "b")])
        #expect(!RoomLightsEditing.apply(changes, in: context))
    }
}
