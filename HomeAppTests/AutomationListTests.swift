import Foundation
import Testing
@testable import HomeApp

/// 30 - Automations in the Right Column (A5, A11): the blank draft can't be saved until it has a
/// When and a Do, and the list opens one row at a time, folds the rest, and opens a new draft at
/// its end. Everything uses the made-up sample home.
@MainActor
struct AutomationListTests {
    private let room = SampleHomeStore.bedroom()
    private var vocabulary: AutomationVocabulary { AutomationVocabulary(room: room) }

    private typealias S = SampleHomeStore

    private func canSave(_ draft: AutomationDraft) -> Bool {
        AutomationChecks.canSave(AutomationChecks.lines(for: draft, in: vocabulary, others: room.automations))
    }

    // MARK: Blank draft (A5)

    @Test func theSparkleWithAnEmptyFieldOpensABlankDraft() throws {
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        #expect(builder.canStartBlank)
        #expect(!builder.canBuild)
        builder.startBlank()
        let draft = try #require(builder.draft)
        #expect(draft.triggerID == nil)
        #expect(draft.name == "New Automation")
        #expect(draft.hasNoStart)
        #expect(draft.conditions.isEmpty)
        #expect(draft.steps.isEmpty)
        #expect(builder.phase == .draft)
        #expect(builder.modelLine == nil)
        // Locked like Build while it's open: Discard or save it first.
        #expect(!builder.canStartBlank)
        #expect(!builder.canBuild)
        builder.discard()
        #expect(builder.draft == nil)
        #expect(builder.canStartBlank)
    }

    @Test func aRequestInTheFieldBuildsRatherThanOpeningABlankDraft() {
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        builder.prompt = "When someone comes in after dark, turn on the lamps"
        #expect(builder.canBuild)
        #expect(!builder.canStartBlank)
        builder.startBlank()
        #expect(builder.draft == nil)
    }

    @Test func aBlankDraftCantBeSavedUntilItHasAWhenAndADo() throws {
        var draft = AutomationDraft.blank()
        #expect(!canSave(draft))
        let problems = AutomationChecks.problems(draft, vocabulary)
        #expect(problems.contains("Pick what starts it."))
        #expect(problems.contains("Add something for it to do."))

        // A When only: still nothing to do.
        draft.start = WhenOptions.start(for: .time, from: draft.start, vocabulary: vocabulary)
        #expect(!draft.hasNoStart)
        #expect(!canSave(draft))
        #expect(AutomationChecks.problems(draft, vocabulary) == ["Add something for it to do."])

        // A Do only: still nothing starts it.
        var doOnly = AutomationDraft.blank()
        doOnly.steps = [.init(channelID: S.leftLampID, on: true)]
        #expect(!canSave(doOnly))
        #expect(AutomationChecks.problems(doOnly, vocabulary) == ["Pick what starts it."])

        // Both: it can be saved.
        draft.steps = [.init(channelID: S.leftLampID, on: true)]
        #expect(AutomationChecks.problems(draft, vocabulary).isEmpty)
        #expect(canSave(draft))
    }

    @Test func aBlankDraftAsksForNoSummaryUntilItHasAWhen() throws {
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        builder.startBlank()
        builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, waits: false)
        #expect(!builder.summarizing)
        let draft = try #require(builder.draft)
        builder.draft?.start = WhenOptions.start(for: .time, from: draft.start, vocabulary: vocabulary)
        builder.refreshSummary(vocabulary: vocabulary, choice: .onDevice, waits: false)
        #expect(builder.summarizing)
        builder.discard()
    }

    // MARK: Open and folded rows (A6, A7, A8)

    @Test func nothingOpenShowsEveryRowWithItsSummary() throws {
        let automations = S.sampleAutomations()
        let rows = AutomationList.rows(automations, draft: nil)
        #expect(rows.count == automations.count)
        #expect(!rows.contains(.draft))
        #expect(AutomationList.openRow(nil) == nil)
        for row in rows {
            #expect(AutomationList.look(of: row, draft: nil) == .summary)
        }
    }

    @Test func openingARowFoldsTheOthersAndOnlyOneIsOpenAtATime() throws {
        let automations = S.sampleAutomations().filter { $0.draft != nil }
        let first = try #require(automations.first)
        let second = try #require(automations.dropFirst().first)
        let builder = AutomationBuilder(writer: SampleAutomationWriter())

        builder.open(first, stored: nil, vocabulary: vocabulary, choice: .onDevice)
        var rows = AutomationList.rows(automations, draft: builder.draft)
        #expect(rows.filter { AutomationList.look(of: $0, draft: builder.draft) == .open } == [.automation(first.id)])
        #expect(rows.filter { AutomationList.look(of: $0, draft: builder.draft) == .folded }.count == automations.count - 1)

        // Opening another closes the first: the builder holds one draft.
        builder.open(second, stored: nil, vocabulary: vocabulary, choice: .onDevice)
        rows = AutomationList.rows(automations, draft: builder.draft)
        #expect(rows.filter { AutomationList.look(of: $0, draft: builder.draft) == .open } == [.automation(second.id)])
        #expect(AutomationList.look(of: .automation(first.id), draft: builder.draft) == .folded)

        // Collapsing (Cancel Changes) leaves nothing open and every summary back.
        builder.discard()
        #expect(AutomationList.rows(automations, draft: builder.draft).allSatisfy {
            AutomationList.look(of: $0, draft: builder.draft) == .summary
        })
    }

    @Test func aNewDraftOpensAtTheEndAfterTheGroups() throws {
        let automations = S.sampleAutomations()
        for draft in [AutomationDraft.blank(), try #require(S.sampleDraft(.overlaps))] {
            let rows = AutomationList.rows(automations, draft: draft)
            #expect(rows.last == .draft)
            #expect(rows.count == automations.count + 1)
            #expect(AutomationList.openRow(draft) == .draft)
            #expect(AutomationList.look(of: .draft, draft: draft) == .open)
            #expect(rows.dropLast().allSatisfy { AutomationList.look(of: $0, draft: draft) == .folded })
        }
    }

    @Test func rowsFollowTheGroupsInOrder() {
        let automations = S.sampleAutomations()
        let sections = AutomationLogic.sections(automations)
        let expected = sections.flatMap(\.automations).map { AutomationList.RowID.automation($0.id) }
        #expect(AutomationList.rows(automations, draft: nil) == expected)
    }

    // MARK: Unsaved work and a removed automation (review findings)

    @Test func closingAsksOnlyWhenSomethingWouldBeLost() throws {
        let builder = AutomationBuilder(writer: SampleAutomationWriter())
        #expect(!builder.hasUnsavedWork)
        builder.startBlank()
        // A new draft always has something to lose.
        #expect(builder.hasUnsavedWork)
        builder.discard()

        let automation = try #require(S.sampleAutomations().first { $0.draft != nil })
        builder.open(automation, stored: nil, vocabulary: vocabulary, choice: .onDevice)
        #expect(!builder.hasUnsavedWork)
        builder.draft?.name += " Changed"
        #expect(builder.hasUnsavedWork)
        builder.discard()
        #expect(!builder.hasUnsavedWork)
    }

    @Test func anOpenedAutomationRemovedFromTheListShowsAtTheEnd() throws {
        let automations = S.sampleAutomations().filter { $0.draft != nil }
        let removed = try #require(automations.first)
        let remaining = Array(automations.dropFirst())
        let draft = removed.draft
        #expect(AutomationList.endRow(automations, draft: draft) == nil)
        #expect(AutomationList.endRow(remaining, draft: draft) == .automation(removed.id))
        let rows = AutomationList.rows(remaining, draft: draft)
        #expect(rows.last == .automation(removed.id))
        #expect(rows.count == remaining.count + 1)
    }
}
