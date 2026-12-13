import SwiftUI

/// Shown once the active plan's block is complete. Celebrates the block and
/// offers three ways forward; it never changes the plan on its own — a
/// program that is working should be kept, and that's the lifter's call.
struct BlockReviewCard: View {
    let review: BlockReview
    let plan: WorkoutPlan
    let onKeepGoing: () -> Void
    let onPlanModified: (WorkoutPlan) -> Void
    /// Beta signal for the two non-committing taps ("tweak" opens, "new" navigates).
    var onAction: ((String) -> Void)? = nil

    @State private var showingModify = false

    private var suggestedInstruction: String {
        "Progress this plan into a new \(plan.weekCount)-week block: keep the exercises that are working, "
            + "add a little volume or one new variation per day, and keep the same number of days per week."
    }

    var body: some View {
        CoachBlock(
            headline: "Block \(review.blockNumber): done.",
            message: "**\(summaryLine)**. If it's working, keep it. Or tweak it, or start something new. Your call."
        ) {
            QuietActionRow {
                Button("Keep going", action: onKeepGoing)
                    .buttonStyle(QuietActionButtonStyle(color: .liftAccent))
                Button("Tweak it") {
                    onAction?("tweak-open")
                    showingModify = true
                }
                NavigationLink("New program") {
                    TemplateBrowserView()
                        .onAppear { onAction?("new") }
                }
            }
        }
        .sheet(isPresented: $showingModify) {
            AIModifySheet(
                plan: plan,
                workout: nil,
                source: .blockReview,
                onApplyPlan: onPlanModified,
                initialInstruction: suggestedInstruction
            )
        }
    }

    private var summaryLine: String {
        var parts = ["\(review.weeks) weeks", "\(review.sessions) sessions"]
        if let strength = review.strengthChangePercent {
            let sign = strength >= 0 ? "+" : ""
            parts.append("strength \(sign)\(strength.formatted(decimals: 0))%")
        }
        if review.prCount > 0 {
            parts.append(review.prCount == 1 ? "1 PR" : "\(review.prCount) PRs")
        }
        return parts.joined(separator: " · ")
    }
}
