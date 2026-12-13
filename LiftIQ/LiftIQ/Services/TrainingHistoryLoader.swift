import Foundation

/// Fetches what `TrainingSummaryBuilder` needs and builds the summary sent
/// with program generation and plan-wide edits. Best-effort: a failed fetch
/// returns nil and the request goes out without history rather than failing.
/// Callers must already hold AI consent (v5 covers this summary).
@MainActor
enum TrainingHistoryLoader {
    static func load(
        workoutService: any WorkoutServicing,
        exerciseService: any ExerciseServicing,
        userId: String,
        profile: UserProfile,
        currentPlanId: String?,
        now: Date = Date()
    ) async -> TrainingSummary? {
        do {
            let sessions = try await workoutService.completedSessions(
                userId: userId,
                since: TrainingSummaryBuilder.windowStart(now: now)
            )
            let catalog = Dictionary(
                exerciseService.exercises.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return TrainingSummaryBuilder.build(
                sessions: sessions,
                plans: workoutService.plans,
                activePlan: workoutService.activePlan,
                currentPlanId: currentPlanId,
                exercises: catalog,
                unitSystem: profile.unitSystem,
                now: now
            )
        } catch {
            return nil
        }
    }
}
