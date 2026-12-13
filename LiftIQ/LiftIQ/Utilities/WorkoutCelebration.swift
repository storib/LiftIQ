import Foundation

/// What the workout-complete screen says about a finished session (Hexbar
/// spec, "Workout complete"). Pure: built from the saved session, today's
/// progression suggestions and the plan, so it is testable without a view.
///
/// Full finish = the working sets were done, allowing one skipped set in
/// ten (a lifter who drops the last set of a 20-set day still finished).
/// Anything less (Finish tapped early) gets the calmer version: WORKOUT
/// LOGGED, "Called it early.", no Earned today section.
struct WorkoutCelebration: Equatable {

    /// A lift that went up today: the plan suggested an increase and the
    /// lifter actually completed a working set at (or above) that weight.
    struct EarnedIncrease: Equatable, Identifiable {
        let exerciseId: String
        let exerciseName: String
        /// Heaviest completed working set, kg.
        let weightKg: Double

        var id: String { exerciseId }
    }

    let isFullFinish: Bool
    let workingSetsDone: Int
    let workingSetsPlanned: Int
    let earned: [EarnedIncrease]
    /// The plan day that follows this one in the rotation; nil without a plan
    /// or with a one-day plan.
    let nextWorkoutName: String?

    // MARK: - Building

    /// `suggestions` is keyed per plan slot (`slotKey(for:)`, the execution
    /// VM's `historyKey`). `incrementKg` is the lifter's step for a log's
    /// equipment: only a one-step increase is "earned".
    static func make(
        session: WorkoutSession,
        suggestions: [String: ProgressionSuggestion],
        plan: WorkoutPlan?,
        incrementKg: (ExerciseLog) -> Double = { _ in Constants.barbellIncrement }
    ) -> WorkoutCelebration {
        let working = session.exerciseLogs.flatMap { $0.sets.filter(isWorkingSet) }
        let done = working.filter(isCompleted).count
        return WorkoutCelebration(
            isFullFinish: isFullFinish(done: done, planned: working.count),
            workingSetsDone: done,
            workingSetsPlanned: working.count,
            earned: earnedIncreases(session: session, suggestions: suggestions, incrementKg: incrementKg),
            nextWorkoutName: nextWorkoutName(after: session, in: plan)
        )
    }

    /// Done, give or take one skipped working set in ten.
    static func isFullFinish(done: Int, planned: Int) -> Bool {
        guard planned > 0, done > 0 else { return false }
        return planned - done <= planned / 10
    }

    /// What suggestions are keyed by: the log's plan slot, else its exercise
    /// (`SlotHistory.Slot.key`).
    static func slotKey(for log: ExerciseLog) -> String {
        log.plannedExerciseId ?? log.exerciseId
    }

    /// Warm-ups never count; drop and failure sets are working work.
    static func isWorkingSet(_ set: SetLog) -> Bool {
        set.setType != .warmUp
    }

    /// `completedAt` marks completion (bodyweight sets finish at weight 0);
    /// the weight/reps fallback covers sets saved before it was stamped.
    static func isCompleted(_ set: SetLog) -> Bool {
        set.completedAt != nil || (set.weightKg > 0 && set.reps > 0)
    }

    /// Lifts whose suggestion today was a one-step increase and whose
    /// heaviest completed working set reached it. A suggestion the lifter
    /// didn't take is not claimed, and neither is a bigger jump: that is the
    /// recent-best floor returning a light week to the usual weight. One
    /// entry per exercise, in session order.
    static func earnedIncreases(
        session: WorkoutSession,
        suggestions: [String: ProgressionSuggestion],
        incrementKg: (ExerciseLog) -> Double = { _ in Constants.barbellIncrement }
    ) -> [EarnedIncrease] {
        var seen = Set<String>()
        var result: [EarnedIncrease] = []
        for log in session.exerciseLogs where !seen.contains(log.exerciseId) {
            guard let suggestion = suggestions[slotKey(for: log)],
                  case .increase(let previousTopKg) = suggestion.reason,
                  suggestion.suggestedWeight > 0,
                  suggestion.suggestedWeight - previousTopKg <= incrementKg(log) + 0.001 else { continue }
            let top = log.sets
                .filter { isWorkingSet($0) && isCompleted($0) && $0.reps > 0 }
                .map(\.weightKg)
                .max() ?? 0
            // Small tolerance: lb entries round-trip through kg.
            guard top > 0, top >= suggestion.suggestedWeight - 0.05 else { continue }
            seen.insert(log.exerciseId)
            result.append(EarnedIncrease(exerciseId: log.exerciseId, exerciseName: log.exerciseName, weightKg: top))
        }
        return result
    }

    /// The plan day after this session's day, cycling at the end of the
    /// rotation (the same rule as `DashboardViewModel.nextWorkout`).
    static func nextWorkoutName(after session: WorkoutSession, in plan: WorkoutPlan?) -> String? {
        guard let plan, plan.workouts.count > 1,
              let templateId = session.workoutTemplateId,
              let index = plan.workouts.firstIndex(where: { $0.id == templateId }) else { return nil }
        return plan.workouts[(index + 1) % plan.workouts.count].name
    }

    // MARK: - Copy

    /// WORKOUT COMPLETE or WORKOUT LOGGED.
    var label: String { isFullFinish ? "Workout complete" : "Workout logged" }

    /// The headline; the view sets it uppercase in Display XL.
    func headline(workoutName: String, seed: String) -> String {
        isFullFinish
            ? CoachVoice.completeHeadline(workoutName: workoutName, seed: seed)
            : CoachVoice.earlyFinishHeadline()
    }

    /// The coach's sign-off. Facts only: an increase the lifter took, else
    /// the records set today, else nothing but the close. `nextUpIncreases`
    /// is how many lifts go up on the next day (`PostWorkoutCoaching`), once
    /// it has loaded.
    func coachLine(prs: [PersonalRecord], unit: UnitSystem, seed: String, nextUpIncreases: Int = 0) -> String {
        guard isFullFinish else {
            guard workingSetsDone > 0 else { return "Logged. Rest up, the next one's still on." }
            return CoachVoice.finishedEarly(setsDone: workingSetsDone, seed: seed)
        }
        return CoachVoice.workoutComplete(
            highlight: highlight(prs: prs, unit: unit),
            nextSession: nextWorkoutName.map { CoachVoice.nextUp(day: $0, increases: nextUpIncreases, seed: seed) },
            seed: seed
        )
    }

    func highlight(prs: [PersonalRecord], unit: UnitSystem) -> String? {
        if let first = earned.first {
            let line = "\(first.exerciseName) went up to **\(first.weightKg.asWeight(unit: unit))**."
            switch earned.count {
            case 1: return line
            case 2: return line + " One more lift moved up too."
            default: return line + " \(earned.count - 1) more lifts moved up too."
            }
        }
        let names = Set(prs.map(\.exerciseName))
        if names.count == 1, let name = names.first {
            return "New personal best on \(name)."
        }
        if names.count > 1 {
            return "New personal bests on **\(names.count)** lifts."
        }
        return nil
    }
}
