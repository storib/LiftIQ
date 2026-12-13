import SwiftUI

/// Dashboard card offering an AI change for stalled lifts. The primary
/// button opens `AIModifySheet` with the request pre-filled and already
/// sent, so the lifter lands on a proposal to review — nothing changes until
/// they tap Save Plan there. See `CoachSuggestion` for the trigger.
struct CoachSuggestionCard: View {
    let suggestion: CoachSuggestion
    let plan: WorkoutPlan
    let onPlanModified: (WorkoutPlan) -> Void
    let onDismiss: () -> Void
    /// Beta signal: "shown", "open".
    var onAction: ((String) -> Void)? = nil

    @State private var showingModify = false

    var body: some View {
        CoachBlock(
            headline: suggestion.title + ".",
            message: suggestion.detail + " Backing off is one way through. A different exercise or rep range is another. Nothing changes until you save it."
        ) {
            QuietActionRow {
                Button(suggestion.lifts.count == 1 ? "Suggest a change" : "Suggest changes") {
                    onAction?("open")
                    showingModify = true
                }
                .buttonStyle(QuietActionButtonStyle(color: .liftAccent))
                Button("Not now", action: onDismiss)
            }
        }
        .onAppear { onAction?("shown") }
        .sheet(isPresented: $showingModify) {
            AIModifySheet(
                plan: plan,
                workout: nil,
                source: .coachSuggestion,
                onApplyPlan: onPlanModified,
                initialInstruction: suggestion.instruction,
                autoSubmit: true
            )
        }
    }
}
