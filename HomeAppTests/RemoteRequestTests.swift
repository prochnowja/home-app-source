import SwiftData
import SwiftUI
import Testing
import UIKit
@testable import HomeApp

/// 27, A8: what a remote's ••• asks for opens in the room's Automations list, and saves nothing.
@MainActor
@Suite(.serialized)
struct RemoteRequestTests {
    /// The real list, with the builder and what it was asked to open in the test's hands.
    private func host(_ builder: AutomationBuilder, store: SampleHomeStore, opened: @escaping (RoomAutomation) -> Void) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let room = try #require(store.room)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ScrollView {
            RoomAutomationsSection(room: room, store: store, existing: nil, summaries: [], vocabulary: AutomationVocabulary(room: room),
                                   builder: builder, choice: .onDevice, open: opened)
        }
        .modelContainer(HomeData.container(inMemory: true)))
        window.makeKeyAndVisible()
        return window
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<60 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func aRequestMadeBeforeTheRoomOpenedIsTaken() async throws {
        let store = SampleHomeStore(), builder = AutomationBuilder(writer: FoundationModelsWriter())
        let before = store.room?.automations
        let button = try #require(store.room?.buttons.first { $0.labelIndex == 4 })
        // As from Rooms: the room opens with it.
        builder.request = .add(buttonID: button.id, press: .long)
        let window = try host(builder, store: store) { _ in }
        defer { window.isHidden = true }
        try await wait { builder.draft != nil }
        #expect(builder.draft?.start == .button(buttonID: button.id, press: .long))
        #expect(builder.draft?.triggerID == nil && builder.draft?.steps.isEmpty == true)
        #expect(builder.request == nil)
        #expect(store.room?.automations == before)
    }

    @Test func aNameOpensItsAutomation() async throws {
        let store = SampleHomeStore(), builder = AutomationBuilder(writer: FoundationModelsWriter())
        let id = try #require(store.room?.automations.first { $0.name == "Reading Time" }).id
        var opened: [String] = []
        let window = try host(builder, store: store) { opened.append($0.id) }
        defer { window.isHidden = true }
        builder.request = .open(id)
        try await wait { !opened.isEmpty }
        #expect(opened == [id])
        #expect(builder.request == nil)
    }

    @Test func unsavedWorkIsAskedAboutFirst() async throws {
        let store = SampleHomeStore(), builder = AutomationBuilder(writer: FoundationModelsWriter())
        let button = try #require(store.room?.buttons.first { $0.labelIndex == 4 })
        var mine = AutomationDraft.starting(buttonID: button.id, press: .single)
        mine.name = "Mine"
        mine.steps = [.init(channelID: SampleHomeStore.leftLampID, on: true)]
        builder.show(mine, prompt: "", modelLine: nil)
        try #require(builder.hasUnsavedWork)
        let window = try host(builder, store: store) { _ in }
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
        }
        builder.request = .add(buttonID: button.id, press: .long)
        try await wait { builder.request == nil }
        #expect(builder.request == nil)
        #expect(builder.draft?.name == "Mine")
        #expect(builder.draft?.start == .button(buttonID: button.id, press: .single))
    }
}
