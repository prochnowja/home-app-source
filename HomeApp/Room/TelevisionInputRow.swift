import SwiftUI

/// The television's input (21e, T6): a menu of its inputs with the current one checked and, where no name says
/// so, which one is the Apple TV (T5).
struct TelevisionInputRow: View {
    let inputs: MediaPopoverState.Inputs
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "tv")
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.media)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text("Input").accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker("Input", selection: Binding(get: { inputs.current }, set: { if let new = $0, new != inputs.current { pick(new) } })) {
                    ForEach(inputs.choices) { Text($0.title).tag(Optional($0.id)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(!inputs.canPick)
                if inputs.asksForAppleTV {
                    Menu("Apple TV Is On…") {
                        Picker("Apple TV Is On…", selection: Binding(get: { inputs.appleTV }, set: { new in
                            if let new { TelevisionInputChoices.shared.set(new, for: inputs.televisionID) }
                        })) {
                            ForEach(inputs.choices) { Text($0.title).tag(Optional($0.id)) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(inputs.title ?? String(localized: "Choose"))
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
                }
                .foregroundStyle(Theme.media)
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(Theme.mediaTint, in: .rect(cornerRadius: 10, style: .continuous))
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Input")
            .accessibilityValue(inputs.title ?? String(localized: "Unknown"))
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}
