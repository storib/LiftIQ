import Foundation

/// The workout-complete screen's look ahead: what today's sets mean for each
/// lift next time, and a preview of the next plan day. Pure, and built from
/// the same inputs Today uses (`DashboardViewModel.currentSuggestions` over
/// completed sessions with this one included, `DashboardViewModel.nextWorkout`
/// for the day), so every number here is the number Today and the workout
/// screen will show. Nothing is invented: the reasons come from
/// `ProgressionService`, and there are no trend claims (one session is far
/// too noisy for those; see `StrengthTrend`).
struct PostWorkoutCoaching: Equatable {

    /// What sits at the right of a row.
    enum Target: Equatable {
        /// kg. `isUp` draws it in accent with an up arrow.
        case weight(kg: Double, isUp: Bool)
        case reps(Int)
        case seconds(Int)
    }

    /// One lift from today, and what it does next time.
    struct NextTimeLift: Equatable, Identifiable {
        /// The plan slot (`PlannedExercise.id`).
        let slotId: String
        let exerciseName: String
        let suggestion: ProgressionSuggestion
        /// A one-step increase (not the recent-best floor returning a light
        /// week to the usual weight), so "it goes up" is literally true.
        let isOneStepIncrease: Bool
        /// The next session falls in the plan's deload week: no increase is
        /// announced or arrowed, exactly as on Today.
        let isDeload: Bool

        var id: String { slotId }

        var isIncrease: Bool {
            guard !isDeload, isOneStepIncrease, case .increase = suggestion.reason else { return false }
            return true
        }
    }

    /// One planned exercise on the next day.
    struct PreviewLift: Equatable, Identifiable {
        let slotId: String
        let exerciseName: String
        let planned: PlannedExercise
        let tracksTime: Bool
        /// Nil when the slot has no history yet (Today shows no number either).
        let suggestion: ProgressionSuggestion?
        /// A one-step increase; a return to the recent-best floor after a
        /// light week is a plain number, as on Today's list.
        let isOneStepIncrease: Bool
        let isDeload: Bool

        var id: String { slotId }

        var isIncrease: Bool {
            guard !isDeload, isOneStepIncrease, let suggestion, case .increase = suggestion.reason else { return false }
            return true
        }
    }

    struct NextSession: Equatable {
        let dayId: String
        let name: String
        /// "52 min · 6 exercises · 18 working sets", as on Today's hero.
        let summaryLine: String
        let lifts: [PreviewLift]

        var increaseCount: Int { lifts.filter(\.isIncrease).count }
    }

    let nextTime: [NextTimeLift]
    /// A readiness easy day with work logged: progression history skips it,
    /// so `nextTime` is empty rather than grading the session before today,
    /// and the screen says so instead.
    let todayNotCounted: Bool
    /// Nil without a plan, or with a one-day plan (the next session is
    /// today's day again, which `nextTime` already covers).
    let nextSession: NextSession?

    var isEmpty: Bool { nextTime.isEmpty && !todayNotCounted && nextSession == nil }

    /// The one line shown in place of Next time when `todayNotCounted`.
    static let notCountedLine = "Easy days are part of it. This one doesn't count against you, and next time runs as planned."

    // MARK: - Building

    /// - Parameters:
    ///   - session: the just-finished session, as saved.
    ///   - suggestions: `DashboardViewModel.currentSuggestions` computed over
    ///     completed sessions that include `session`.
    ///   - nextDay: `DashboardViewModel.nextWorkout` over the same sessions.
    ///   - isDeload: the block's current week (after this session) is the
    ///     plan's deload week.
    ///   - names: exercise names by id, for the preview.
    static func make(
        session: WorkoutSession,
        plan: WorkoutPlan?,
        suggestions: [PlanSlotSuggestion],
        nextDay: WorkoutTemplate?,
        isDeload: Bool,
        exercises: [String: Exercise],
        names: [String: String] = [:],
        incrementKg: (String) -> Double = { _ in Constants.barbellIncrement }
    ) -> PostWorkoutCoaching? {
        guard let plan, session.planId == plan.id else { return nil }
        let lifts = nextTime(
            session: session, plan: plan, suggestions: suggestions, isDeload: isDeload, incrementKg: incrementKg
        )
        let coaching = PostWorkoutCoaching(
            nextTime: lifts,
            todayNotCounted: session.isReadinessAdjusted && !workedLogs(session).isEmpty,
            nextSession: nextSession(
                after: session, plan: plan, day: nextDay, suggestions: suggestions,
                isDeload: isDeload, exercises: exercises, names: names, incrementKg: incrementKg
            )
        )
        return coaching.isEmpty ? nil : coaching
    }

    /// Today's lifts with at least one completed working set, in session
    /// order, each with its slot's suggestion. A lift that was skipped has
    /// nothing to say about next time; a mid-workout swap isn't the slot's
    /// exercise, so it isn't the slot's history either (`SlotHistory`).
    static func nextTime(
        session: WorkoutSession,
        plan: WorkoutPlan,
        suggestions: [PlanSlotSuggestion],
        isDeload: Bool,
        incrementKg: (String) -> Double = { _ in Constants.barbellIncrement }
    ) -> [NextTimeLift] {
        guard let dayId = session.workoutTemplateId else { return [] }
        let today = suggestions.filter { $0.dayId == dayId }
        var used = Set<String>()
        var result: [NextTimeLift] = []
        for log in workedLogs(session) {
            // Only when today's log is what the slot's history now leads
            // with; otherwise (a readiness easy day, which SlotHistory
            // skips) the suggestion grades an earlier session's sets.
            guard countsAsHistory(log, of: session, plan: plan) else { continue }
            // The log's own slot when it names one of today's; otherwise
            // (older sessions, a one-session edit's re-pointed logs) the
            // first unused slot of this exercise on this day, the same
            // day + exercise fallback `SlotHistory` uses.
            let match = today.first { $0.planned.id == log.plannedExerciseId && $0.planned.exerciseId == log.exerciseId }
                ?? today.first { !used.contains($0.planned.id) && $0.planned.exerciseId == log.exerciseId }
            guard let match, !used.contains(match.planned.id) else { continue }
            used.insert(match.planned.id)
            result.append(NextTimeLift(
                slotId: match.planned.id,
                exerciseName: log.exerciseName,
                suggestion: match.suggestion,
                isOneStepIncrease: isOneStep(match.suggestion, incrementKg: incrementKg(log.exerciseId)),
                isDeload: isDeload
            ))
        }
        return result
    }

    /// Logs with at least one completed working set.
    static func workedLogs(_ session: WorkoutSession) -> [ExerciseLog] {
        session.exerciseLogs.filter { log in
            log.sets.contains { WorkoutCelebration.isWorkingSet($0) && $0.completedAt != nil && $0.hasLoggedWork }
        }
    }

    /// Whether `SlotHistory` takes this log as its slot's latest entry.
    static func countsAsHistory(_ log: ExerciseLog, of session: WorkoutSession, plan: WorkoutPlan) -> Bool {
        let slot = SlotHistory.Slot(exerciseId: log.exerciseId, slotId: log.plannedExerciseId, dayId: session.workoutTemplateId)
        return SlotHistory.recentLogs(for: slot, in: [session], plan: SlotHistory.PlanShape(plan: plan), limit: 1)
            .first?.id == log.id
    }

    static func nextSession(
        after session: WorkoutSession,
        plan: WorkoutPlan,
        day: WorkoutTemplate?,
        suggestions: [PlanSlotSuggestion],
        isDeload: Bool,
        exercises: [String: Exercise],
        names: [String: String] = [:],
        incrementKg: (String) -> Double = { _ in Constants.barbellIncrement }
    ) -> NextSession? {
        guard plan.workouts.count > 1, let day, day.id != session.workoutTemplateId else { return nil }
        let planned = day.exerciseGroups.flatMap(\.exercises)
        guard !planned.isEmpty else { return nil }
        // A lift whose name can't be found is left out rather than shown
        // as a generic "Exercise".
        let lifts: [PreviewLift] = planned.compactMap { item in
            guard let name = exercises[item.exerciseId]?.name ?? names[item.exerciseId] else { return nil }
            let suggestion = suggestions.first { $0.dayId == day.id && $0.planned.id == item.id }?.suggestion
            return PreviewLift(
                slotId: item.id,
                exerciseName: name,
                planned: item,
                tracksTime: exercises[item.exerciseId]?.tracksTime ?? false,
                suggestion: suggestion,
                isOneStepIncrease: suggestion.map { isOneStep($0, incrementKg: incrementKg(item.exerciseId)) } ?? false,
                isDeload: isDeload
            )
        }
        guard !lifts.isEmpty else { return nil }
        return NextSession(
            dayId: day.id,
            name: day.name,
            summaryLine: TodayPlan.heroLine(day, minutes: day.estimatedDurationMinutes),
            lifts: lifts
        )
    }
}

extension PostWorkoutCoaching {
    /// An increase of one equipment step; more is the recent-best floor
    /// returning a light week to the usual weight, never "goes up".
    static func isOneStep(_ s: ProgressionSuggestion, incrementKg: Double) -> Bool {
        guard case .increase(let previousTopKg) = s.reason else { return false }
        return s.suggestedWeight - previousTopKg <= incrementKg + 0.001
    }
}

// MARK: - Copy

extension PostWorkoutCoaching.NextTimeLift {

    /// The number at the right of the row.
    var target: PostWorkoutCoaching.Target {
        let s = suggestion
        switch s.reason {
        case .hold(_, let targetSeconds):
            return .seconds(targetSeconds)
        case .bodyweight(let bestReps):
            return .reps(bestReps >= s.suggestedRepsMax ? bestReps + 1 : s.suggestedRepsMax)
        default:
            return .weight(kg: s.suggestedWeight, isUp: isIncrease)
        }
    }

    /// One line under the lift: what today's sets did, and what moves it
    /// next time. The progression engine's verdict in words, nothing more.
    func detail(unit: UnitSystem) -> String {
        let s = suggestion
        func weight(_ kg: Double) -> String { kg.asWeight(unit: unit) }
        let backToBest: (Double) -> Bool = { previousTopKg in s.suggestedWeight > previousTopKg + 0.001 }

        switch s.reason {
        case .increase:
            if isDeload { return "You earned an increase. Deload week first, then it goes up." }
            return isOneStepIncrease
                ? "Top of the range, nice work. It goes up next time."
                : "Back up to your recent best next time. You've done it before."
        case .holdNearTarget(let previousTopKg, _, let repsToGo):
            if backToBest(previousTopKg) { return "Back up to your recent best next time. You've done it before." }
            if repsToGo <= 2 { return "Close. Same weight, and \(s.suggestedRepsMax) on your first set moves it up." }
            return "Same weight next time. \(s.suggestedRepsMax) on your first set moves it up."
        case .holdRebuilding(let previousTopKg, _, _):
            if backToBest(previousTopKg) { return "Back up to your recent best next time. You've done it before." }
            return "New weight, and you're settling in. \(s.suggestedRepsMax) on your first set moves it up."
        case .holdFloorMissed(let previousTopKg, _, let bestReps):
            if backToBest(previousTopKg) { return "Back up to your recent best next time. You've done it before." }
            if bestReps >= s.suggestedRepsMax {
                return "So close. Keep every set at \(s.suggestedRepsMin) or more and it goes up."
            }
            return "Same weight next time. \(s.suggestedRepsMax) on your first set, every set at \(s.suggestedRepsMin) or more."
        case .stall(let stuckKg, let sessions):
            return "\(sessions) tough sessions at \(weight(stuckKg)). A little lighter next time, then you build back up."
        case .bodyweight(let bestReps):
            return bestReps >= s.suggestedRepsMax
                ? "Top of the range at \(bestReps), well done. Add a rep next time."
                : "Best set was \(bestReps). Chase \(s.suggestedRepsMax) next time."
        case .hold(let bestSeconds, let targetSeconds):
            return "Held \(Formatters.holdString(from: bestSeconds)), solid. Go for \(Formatters.holdString(from: targetSeconds)) next time."
        case .easyDay:
            // Set on today's suggestions only, never by the service; here
            // for completeness.
            return "Easy day. Same plan next time."
        case .returning:
            // Only after a long gap; today's sets make the latest log, so
            // this is here for completeness.
            return "Same weight. Own it again, then it moves up."
        case .newRepRange(let previousTopKg, let previousReps):
            return "\(previousReps) reps at \(weight(previousTopKg)) is off the range, so the weight resets to fit."
        }
    }
}

extension PostWorkoutCoaching.PreviewLift {

    /// "3 × 8-12", or "3 × 30-60s" for a hold.
    var setsAndReps: String {
        if tracksTime {
            let hold = HoldPrescription.seconds(for: planned)
            let range = hold.min == hold.max ? "\(hold.max)s" : "\(hold.min)-\(hold.max)s"
            return "\(planned.sets) × \(range)"
        }
        let reps = planned.repsMin == planned.repsMax ? "\(planned.repsMax)" : "\(planned.repsMin)-\(planned.repsMax)"
        return "\(planned.sets) × \(reps)"
    }

    /// The starting weight, as Today's list shows it: only loaded lifts with
    /// history get a number.
    var weightKg: Double? {
        guard let suggestion, suggestion.suggestedWeight > 0 else { return nil }
        return suggestion.suggestedWeight
    }
}
