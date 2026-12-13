import Foundation

/// The one place that decides which past exercise logs count as history for
/// a plan slot. Both Today (`DashboardViewModel.currentSuggestions`) and the
/// workout screen (`WorkoutExecutionViewModel`) read progression input
/// through here, so the suggestion a lifter sees before starting is the one
/// they get mid-workout.
///
/// A lift can sit in two slots of one plan (heavy bench 3-5 on Monday,
/// volume bench 10-12 on Thursday). Each slot has its own prescription, so
/// each needs its own history: grading Thursday's sets against Monday's
/// 185 lb would suggest the wrong weight. A log belongs to a slot by
/// `plannedExerciseId` when it names one of the plan's slots, else (older
/// sessions, or a one-session edit that re-pointed the logs) by the session's
/// day plus the exercise.
enum SlotHistory {

    /// The slot being looked up: an exercise, the plan slot it fills and
    /// the plan day it sits on. `slotId` and `dayId` are nil for an ad hoc
    /// workout or a session written before slot ids existed.
    struct Slot: Hashable {
        var exerciseId: String
        var slotId: String?
        var dayId: String?
    }

    /// The slot and day ids of the plan the lookup is for. Empty when the
    /// session has no plan, or its plan can't be loaded.
    struct PlanShape: Equatable {
        var slotIds: Set<String>
        var dayIds: Set<String>

        static let none = PlanShape(slotIds: [], dayIds: [])

        init(slotIds: Set<String>, dayIds: Set<String>) {
            self.slotIds = slotIds
            self.dayIds = dayIds
        }

        init(plan: WorkoutPlan?) {
            guard let plan else { self = .none; return }
            slotIds = Set(plan.workouts.flatMap { $0.exerciseGroups.flatMap(\.exercises).map(\.id) })
            dayIds = Set(plan.workouts.map(\.id))
        }
    }

    enum Relation: Equatable {
        /// Logged in this slot.
        case sameSlot
        /// Logged in a different slot of the same plan: a different
        /// prescription, never used as this slot's history.
        case otherSlot
        /// Same exercise, but no tie to any slot of this plan (an ad hoc
        /// workout, an earlier program). Used only when the slot has no
        /// history of its own.
        case unrelated
    }

    /// How a past log relates to `slot`. Nil when it is a different exercise.
    static func relation(
        of log: ExerciseLog,
        in session: WorkoutSession,
        to slot: Slot,
        plan: PlanShape
    ) -> Relation? {
        guard log.exerciseId == slot.exerciseId else { return nil }
        if let logged = log.plannedExerciseId, plan.slotIds.contains(logged) {
            if let slotId = slot.slotId { return logged == slotId ? .sameSlot : .otherSlot }
            // A slot-less lookup (an old resumed session) can still tell
            // days apart through the log's slot.
            return sameDay(session, slot) ? .sameSlot : .otherSlot
        }
        if let day = session.workoutTemplateId, plan.dayIds.contains(day) || day == slot.dayId {
            return day == slot.dayId ? .sameSlot : .otherSlot
        }
        return .unrelated
    }

    /// History for one slot, newest first, at most `limit` logs (one per
    /// session). `sessions` must already be the eligible history: completed
    /// and without the in-flight session.
    ///
    /// Logs from this slot win. With none, and `allowUnrelated`, logs of the
    /// same exercise from outside the plan stand in, so a lift carried over
    /// from an earlier program still gets a starting weight. Logs from a
    /// sibling slot are never used.
    static func recentLogs(
        for slot: Slot,
        in sessions: [WorkoutSession],
        plan: PlanShape,
        limit: Int = 5,
        allowUnrelated: Bool = true
    ) -> [ExerciseLog] {
        let ordered = sessions.sorted { $0.startedAt > $1.startedAt }
        var own: [ExerciseLog] = []
        var unrelated: [ExerciseLog] = []
        for session in ordered where own.count < limit {
            var sessionOwn: ExerciseLog?
            var sessionUnrelated: ExerciseLog?
            for log in session.exerciseLogs {
                switch relation(of: log, in: session, to: slot, plan: plan) {
                case .sameSlot: if sessionOwn == nil { sessionOwn = log }
                case .unrelated: if sessionUnrelated == nil { sessionUnrelated = log }
                case .otherSlot, nil: continue
                }
            }
            if let sessionOwn { own.append(sessionOwn) }
            if let sessionUnrelated, unrelated.count < limit { unrelated.append(sessionUnrelated) }
        }
        if !own.isEmpty || !allowUnrelated { return own }
        return unrelated
    }

    private static func sameDay(_ session: WorkoutSession, _ slot: Slot) -> Bool {
        guard let day = slot.dayId else { return false }
        return session.workoutTemplateId == day
    }
}
