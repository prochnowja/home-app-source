import SwiftUI

/// F3.29 - Timeline Tweaks, T9: what a press and hold on the timeline opens, with the time that was held. In a
/// bedroom it's for a break too, which is today's Add Break. Nothing here writes to the home: Start Blank
/// and Build open a draft on the line.
struct NewAutomationPopover<Break: View>: View {
    /// What starts it: the time, sunrise or sunset.
    let start: String
    /// There's something an automation can set, and nothing else is being built.
    let isEnabled: Bool
    let startBlank: () -> Void
    let build: (String) -> Void
    /// Add Break, where the room has breaks.
    let breakEditor: Break?

    private enum Kind { case automation, pause }
    @State private var kind: Kind
    @State private var words = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    init(start: String, isEnabled: Bool, startsOnBreak: Bool = false, startBlank: @escaping () -> Void, build: @escaping (String) -> Void, breakEditor: Break?) {
        (self.start, self.isEnabled, self.startBlank, self.build, self.breakEditor) = (start, isEnabled, startBlank, build, breakEditor)
        _kind = State(initialValue: startsOnBreak && breakEditor != nil ? .pause : .automation)
    }

    private var request: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if breakEditor != nil {
                Picker("New", selection: $kind) {
                    Text("Automation").tag(Kind.automation)
                    Text("Break").tag(Kind.pause)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if kind == .pause, let breakEditor { breakEditor } else { automation }
        }
    }

    private var automation: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("New Automation").font(.headline).accessibilityAddTraits(.isHeader)
                LabeledContent("When") { Text(start).foregroundStyle(.primary) }
                    .frame(minHeight: 32)
                TextField("What should happen?", text: $words, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    SquircleButton(label: "Start Blank", systemImage: "square.and.pencil", showsTitle: true, action: startBlank)
                        .disabled(!isEnabled)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    SquircleButton(label: "Build", systemImage: "sparkles", look: .filled, showsTitle: true) { build(request) }
                        .disabled(!isEnabled || request.isEmpty)
                }
            }
            .font(.subheadline)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
