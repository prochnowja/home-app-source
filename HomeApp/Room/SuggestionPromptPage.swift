import SwiftUI
import UIKit

/// P4 (R16), Setup only: what Suggest Changes tells the model, to edit and try on the next run.
struct SuggestionPromptPage: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = SuggestionPromptSettings.current().text
    @State private var saved = SuggestionPromptSettings.current()
    @State private var originalHasChanged = SuggestionPromptSettings.originalHasChanged()
    @State private var isResetting = false

    private var hasUnsavedChanges: Bool { text != saved.text }

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.callout)
                    .frame(minHeight: 320)
                    .accessibilityLabel("Suggestion Prompt")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if originalHasChanged {
                        Label("The original has changed since you edited this.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                    }
                    Text("What Suggest Changes tells Apple Intelligence, from the next run on. The facts and the checks stay the same whatever it says. Kept on this device only.")
                }
            }
            Section {
                Button("Copy") { UIPasteboard.general.string = text }
                Button("Reset to Original", role: .destructive) { isResetting = true }
                    .disabled(!saved.isEdited)
                    .confirmationDialog("Reset to Original?", isPresented: $isResetting, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) {
                            SuggestionPromptSettings.reset()
                            reload()
                        }
                    } message: {
                        Text("Your edited prompt is deleted.")
                    }
            }
        }
        .navigationTitle("Suggestion Prompt")
        .navigationBarTitleDisplayMode(.inline)
        // Unsaved words aren't lost to a swipe: Cancel is what drops them.
        .navigationBarBackButtonHidden(hasUnsavedChanges)
        .interactiveDismissDisabled(hasUnsavedChanges)
        .toolbar {
            if hasUnsavedChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if SuggestionPromptSettings.save(text) { reload() }
                }
                .disabled(!hasUnsavedChanges || SuggestionPromptSettings.isBlank(text))
            }
        }
    }

    private func reload() {
        saved = SuggestionPromptSettings.current()
        text = saved.text
        originalHasChanged = SuggestionPromptSettings.originalHasChanged()
    }
}
