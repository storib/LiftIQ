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

        /// What a lookup is keyed by: the plan slot when there is one, else
        /// the exercise. Two slots of one exercise in a session (a top set
        /// and a back-off, or the lift twice in a day) get separate entries.
        /// Matches `WorkoutExecutionViewModel.historyKey(for:)`.
        var key: String { slotId ?? exerciseId }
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
        /// workout, an earlier program). Shown as a reference only.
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
        // No plan (an ad hoc workout, or a plan that couldn't be loaded):
        // there are no slots to tell apart, so every log of the exercise is
        // history, as before slot matching existed.
        if plan == .none { return .sameSlot }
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
    /// and without the in-flight session. Only this slot's own logs count:
    /// this is progression input, and a sibling slot or an earlier
    /// program's logs carry someone else's prescription.
    static func recentLogs(
        for slot: Slot,
        in sessions: [WorkoutSession],
        plan: PlanShape,
        limit: Int = 5
    ) -> [ExerciseLog] {
        var own: [ExerciseLog] = []
        // A readiness-adjusted session (a rough day: fewer sets, no
        // increase, maybe 10% lighter) is never progression input. It would
        // read as a miss or a light week and pull the next suggestion down.
        for session in sessions.sorted(by: { $0.startedAt > $1.startedAt })
        where own.count < limit && !session.isReadinessAdjusted {
            if let log = session.exerciseLogs.first(where: {
                relation(of: $0, in: session, to: slot, plan: plan) == .sameSlot
            }) {
                own.append(log)
            }
        }
        return own
    }

    /// The most recent log of the exercise from outside the plan (an earlier
    /// program, an ad hoc workout), for a "last time" reference when the slot
    /// has no history of its own. Display only: never progression input or a
    /// pre-filled weight, because the old program may have run this lift at
    /// a different rep range (a heavy 5-rep day graded against a new 8-12
    /// slot would hold a 5RM for 8 reps).
    static func referenceLog(
        for slot: Slot,
        in sessions: [WorkoutSession],
        plan: PlanShape
    ) -> ExerciseLog? {
        for session in sessions.sorted(by: { $0.startedAt > $1.startedAt }) {
            if let log = session.exerciseLogs.first(where: {
                relation(of: $0, in: session, to: slot, plan: plan) == .unrelated
            }) {
                return log
            }
        }
        return nil
    }

    /// What one slot's lookup returns.
    struct Lookup: Equatable {
        /// This slot's own logs, newest first: progression input.
        var logs: [ExerciseLog] = []
        /// With no own logs, the latest outside-plan log, for display only.
        var reference: ExerciseLog?
    }

    static func lookup(for slot: Slot, in sessions: [WorkoutSession], plan: PlanShape, limit: Int = 5) -> Lookup {
        let logs = recentLogs(for: slot, in: sessions, plan: plan, limit: limit)
        guard logs.isEmpty else { return Lookup(logs: logs) }
        // Only easy days in this slot so far: show the latest as "last
        // time" rather than calling the lift new, but never progress from it.
        let easyDay = sessions.sorted(by: { $0.startedAt > $1.startedAt })
            .filter(\.isReadinessAdjusted)
            .lazy
            .compactMap { session in
                session.exerciseLogs.first { relation(of: $0, in: session, to: slot, plan: plan) == .sameSlot }
            }
            .first
        return Lookup(logs: [], reference: easyDay ?? referenceLog(for: slot, in: sessions, plan: plan))
    }

    private static func sameDay(_ session: WorkoutSession, _ slot: Slot) -> Bool {
        guard let day = slot.dayId else { return false }
        return session.workoutTemplateId == day
    }
}
