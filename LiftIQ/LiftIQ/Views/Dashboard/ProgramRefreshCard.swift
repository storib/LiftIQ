import SwiftUI

/// The opt-in "switch it up" checkpoint, shown once a lifter's chosen number
/// of weeks on one program has passed. Same three ways forward as the block
/// review, and the same principle: it never changes the plan by itself, and
/// it never claims the program stopped working — it says how long it has been
/// running and what the logs show.
struct ProgramRefreshCard: View {
    let refresh: ProgramRefresh
    let plan: WorkoutPlan
    let onKeepGoing: () -> Void
    let onPlanModified: (WorkoutPlan) -> Void
    /// Beta signal for the two non-committing taps ("tweak" opens, "new" navigates).
    var onAction: ((String) -> Void)? = nil

    @State private var showingModify = false

    private var suggestedInstruction: String {
        "I've been running this program for \(refresh.weeksOnProgram) weeks and want a change. "
            + "Keep the structure, the days per week and the main lifts that are still progressing, "
            + "and rotate in some new accessory exercises so it feels fresh."
    }

    var body: some View {
        CoachBlock(
            headline: "\(refresh.weeksOnProgram) weeks on this program.",
            message: "**\(summaryLine)**. " + bodyCopy
        ) {
            QuietActionRow {
                Button("Keep going", action: onKeepGoing)
                    .buttonStyle(QuietActionButtonStyle(color: .liftAccent))
                Button("Switch it up") {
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
                source: .programRefresh,
                onApplyPlan: onPlanModified,
                initialInstruction: suggestedInstruction
            )
        }
    }

    private var summaryLine: String {
        var parts = ["\(refresh.sessionsOnProgram) sessions"]
        if refresh.holdingLifts > 0 {
            // A description of the logs, not a verdict: these lifts have been
            // held at the same top weight, which is worth a look.
            parts.append(refresh.holdingLifts == 1
                         ? "1 lift holding steady"
                         : "\(refresh.holdingLifts) lifts holding steady")
        }
        return parts.joined(separator: " · ")
    }

    private var bodyCopy: String {
        if refresh.holdingLifts > 0 {
            return "A few lifts have sat at the same weight. New accessories can shake that loose, but if it still feels right, keep going."
        }
        return "You asked for a nudge every \(refresh.cadenceWeeks) weeks. A program that's still working is worth keeping. Your call."
    }
}
