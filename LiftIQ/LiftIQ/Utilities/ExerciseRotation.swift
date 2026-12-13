import Foundation

/// Block-boundary exercise rotation: when a training block ends and the
/// lifter keeps the program, offer to swap a few accessories for fresh
/// variations so the program doesn't run the same movements forever.
///
/// Pure and deterministic, like `WorkoutAdapter`: the same plan, catalog and
/// history always propose the same swaps, and every swap carries the facts
/// that chose it. Nothing here writes anything; the Dashboard saves the plan
/// only after the lifter accepts the preview.
///
/// What it protects:
/// - **Main lifts never rotate.** Each day's first compound, and any compound
///   prescribed at ≤ `heavyRepCeiling` reps, keeps its slot, weights and history.
/// - **A swap never inherits another lift's numbers.** The slot keeps its id
///   and prescription (sets, reps, rest), only `exerciseId` changes, and
///   `SlotHistory` matches history by exercise *and* slot — so the new lift
///   starts fresh, and rotating back to a lift this slot ran before picks up
///   that lift's own history at the same prescription (an increase earned
///   6+ weeks ago comes back as `returning`: re-establish, then add).
/// - **A set is measured the same way after the swap.** Candidates must share
///   the tracking mode, because a hold's `repsMin`/`repsMax` are seconds.
enum ExerciseRotation {

    /// Compounds prescribed at or under this many reps are strength work, kept
    /// like the day's first lift.
    static let heavyRepCeiling = 6
    /// A slot needs this many sessions with its current lift before it's
    /// rotated — a lift swapped in mid-block hasn't had its turn yet.
    static let minSessionsBeforeRotating = 3

    struct Swap: Identifiable, Hashable {
        let dayId: String
        let dayName: String
        let slotId: String
        let fromExerciseId: String
        let fromName: String
        let toExerciseId: String
        let toName: String
        /// Why this slot, then why this lift. Facts only.
        let reason: String

        var id: String { slotId }
    }

    /// A slot that may rotate, with what ranks it.
    private struct Eligible {
        let planned: PlannedExercise
        let position: Int
        let tenure: Int
        let stalled: Bool
        let avoided: Bool
    }

    struct Proposal: Identifiable, Equatable {
        let plan: WorkoutPlan
        let variety: TrainingVariety
        let swaps: [Swap]

        var id: String { plan.id }

        /// The plan with the chosen swaps applied (all of them by default).
        func rotatedPlan(including slotIds: Set<String>? = nil) -> WorkoutPlan {
            let chosen = swaps.filter { slotIds?.contains($0.slotId) ?? true }
            return ExerciseRotation.apply(chosen, to: plan)
        }
    }

    /// How many accessories each day rotates for a variety preference.
    static func swapsPerDay(_ variety: TrainingVariety, eligible: Int) -> Int {
        guard eligible > 0 else { return 0 }
        switch variety {
        case .consistent: return 0
        case .balanced: return 1
        case .highVariety: return max(1, Int((Double(eligible) * 2 / 3).rounded(.up)))
        }
    }

    /// The slots of a day that never rotate: the first compound, plus any
    /// compound prescribed as heavy strength work.
    static func anchorSlotIds(in day: WorkoutTemplate, exercises: [String: Exercise]) -> Set<String> {
        let slots = day.exerciseGroups.flatMap(\.exercises)
        var anchors = Set<String>()
        if let first = slots.first(where: { isCompound($0, exercises) }) { anchors.insert(first.id) }
        for slot in slots where isCompound(slot, exercises) && slot.repsMax <= heavyRepCeiling {
            anchors.insert(slot.id)
        }
        return anchors
    }

    /// Proposes swaps for every day of `plan`.
    ///
    /// - Parameters:
    ///   - equipment: the default gym's equipment (what generation uses too).
    ///   - sessions: completed sessions, any plan; used for how long each slot
    ///     has run its lift and when each candidate was last done.
    ///   - stalledSlotIds: slots whose progression suggestion is currently a
    ///     stall; they rotate first.
    ///   - freshSince: lifts done since this date (the block just finished)
    ///     aren't offered — they aren't fresh.
    static func propose(
        plan: WorkoutPlan,
        variety: TrainingVariety,
        equipment: Set<Equipment>,
        exercises: [String: Exercise],
        preferences: [String: ExercisePreference] = [:],
        sessions: [WorkoutSession],
        stalledSlotIds: Set<String> = [],
        freshSince: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Proposal {
        guard variety != .consistent else { return Proposal(plan: plan, variety: variety, swaps: []) }

        let shape = SlotHistory.PlanShape(plan: plan)
        let completed = sessions.filter { $0.status == .completed }
        let lastDone = lastDoneDates(completed)
        let avoided = Set(preferences.filter { $0.value.isAvoided }.map(\.key))
        // Every lift in the plan, kept current as swaps are picked, so a new
        // variation never duplicates one already running on another day.
        var inPlan = Set(plan.workouts.flatMap { $0.exerciseGroups.flatMap(\.exercises).map(\.exerciseId) })
        var swaps: [Swap] = []

        for day in plan.workouts.sorted(by: { $0.dayNumber < $1.dayNumber }) {
            let anchors = anchorSlotIds(in: day, exercises: exercises)
            let slots = day.exerciseGroups.flatMap(\.exercises)

            let eligible: [Eligible] = slots.enumerated().compactMap { position, planned in
                guard !anchors.contains(planned.id), exercises[planned.exerciseId] != nil else { return nil }
                let slot = SlotHistory.Slot(exerciseId: planned.exerciseId, slotId: planned.id, dayId: day.id)
                let tenure = completed.filter { session in
                    session.exerciseLogs.contains {
                        SlotHistory.relation(of: $0, in: session, to: slot, plan: shape) == .sameSlot
                            && $0.sets.contains(where: \.hasLoggedWork)
                    }
                }.count
                let stalled = stalledSlotIds.contains(planned.id)
                let isAvoided = avoided.contains(planned.exerciseId)
                guard tenure >= minSessionsBeforeRotating || stalled || isAvoided else { return nil }
                return Eligible(planned: planned, position: position, tenure: tenure, stalled: stalled, avoided: isAvoided)
            }
            // Stalled and avoided first, then the longest-running, then later
            // in the day (accessories near the end matter least to the day).
            let ordered = eligible.sorted {
                if $0.stalled != $1.stalled { return $0.stalled }
                if $0.avoided != $1.avoided { return $0.avoided }
                if $0.tenure != $1.tenure { return $0.tenure > $1.tenure }
                return $0.position > $1.position
            }

            var remaining = swapsPerDay(variety, eligible: ordered.count)
            for slot in ordered where remaining > 0 {
                guard let current = exercises[slot.planned.exerciseId],
                      let pick = bestCandidate(
                        for: current, preferences: preferences, exercises: exercises, equipment: equipment,
                        excluding: inPlan.union(avoided), lastDone: lastDone, freshSince: freshSince
                      ) else { continue }
                inPlan.insert(pick.exercise.id)
                remaining -= 1
                swaps.append(Swap(
                    dayId: day.id, dayName: day.name, slotId: slot.planned.id,
                    fromExerciseId: current.id, fromName: current.name,
                    toExerciseId: pick.exercise.id, toName: pick.exercise.name,
                    reason: reason(slot: slot.tenure, stalled: slot.stalled, avoided: slot.avoided,
                                   pick: pick, lastDone: lastDone[pick.exercise.id], now: now, calendar: calendar)
                ))
            }
        }
        return Proposal(plan: plan, variety: variety, swaps: swaps)
    }

    /// Applies swaps in place: same slot id, sets, reps and rest; the old
    /// lift's notes go with it (they were cues for that movement).
    static func apply(_ swaps: [Swap], to plan: WorkoutPlan) -> WorkoutPlan {
        var result = plan
        for swap in swaps {
            for d in result.workouts.indices where result.workouts[d].id == swap.dayId {
                result.workouts[d] = WorkoutAdapter.updating(swap.slotId, in: result.workouts[d]) {
                    guard $0.exerciseId == swap.fromExerciseId else { return }
                    $0.exerciseId = swap.toExerciseId
                    $0.notes = nil
                }
            }
        }
        return result
    }

    // MARK: - Candidates

    struct Candidate {
        let exercise: Exercise
        let score: Int
        let because: String
    }

    /// The best fresh variation for `current`: same primary muscle and
    /// tracking mode and compound-ness, within the gym, not avoided or already
    /// in the plan, not done this block, and recognisably the same job (the
    /// lifter's usual swap, a listed alternative, or the same movement
    /// pattern).
    static func bestCandidate(
        for current: Exercise,
        preferences: [String: ExercisePreference],
        exercises: [String: Exercise],
        equipment: Set<Equipment>,
        excluding: Set<String>,
        lastDone: [String: Date],
        freshSince: Date
    ) -> Candidate? {
        let usual = preferences[current.id]?.usualAlternativeId
        var best: Candidate?
        for exercise in exercises.values {
            guard exercise.id != current.id,
                  !excluding.contains(exercise.id),
                  exercise.primaryMuscleGroup == current.primaryMuscleGroup,
                  exercise.effectiveTrackingMode == current.effectiveTrackingMode,
                  // The slot keeps its sets, reps and rest, which were
                  // prescribed for this kind of lift: never a compound into
                  // an isolation slot or the reverse, whatever the route.
                  exercise.isCompound == current.isCompound,
                  exercise.equipment.allSatisfy({ equipment.contains($0) }) else { continue }
            if let done = lastDone[exercise.id], done >= freshSince { continue }

            let isUsual = exercise.id == usual
            let isListed = current.alternatives.contains(exercise.id)
            let samePattern = exercise.movementPattern == current.movementPattern
            guard isUsual || isListed || samePattern else { continue }

            var score = 0
            if isUsual { score += 100 }
            if samePattern { score += 30 }
            if isListed { score += 25 }
            // Done before (outside this block): a known movement, and this
            // slot may still hold its history from the last time.
            if lastDone[exercise.id] != nil { score += 15 }

            let because = isUsual ? "your usual swap" : (samePattern ? "same movement" : "a close alternative")
            let candidate = Candidate(exercise: exercise, score: score, because: because)
            if let leader = best {
                if score > leader.score || (score == leader.score && exercise.name < leader.exercise.name) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    // MARK: - Helpers

    private static func isCompound(_ planned: PlannedExercise, _ exercises: [String: Exercise]) -> Bool {
        guard let exercise = exercises[planned.exerciseId] else { return false }
        return exercise.isCompound && exercise.movementPattern != .isolation
    }

    /// Most recent session date per exercise with real work logged.
    static func lastDoneDates(_ sessions: [WorkoutSession]) -> [String: Date] {
        var dates: [String: Date] = [:]
        for session in sessions {
            for log in session.exerciseLogs where log.sets.contains(where: \.hasLoggedWork) {
                dates[log.exerciseId] = max(dates[log.exerciseId] ?? .distantPast, session.startedAt)
            }
        }
        return dates
    }

    static func reason(
        slot tenure: Int, stalled: Bool, avoided: Bool, pick: Candidate,
        lastDone: Date?, now: Date, calendar: Calendar
    ) -> String {
        let why: String
        if stalled { why = "Holding at the same weight" }
        else if avoided { why = "On your avoid list" }
        else { why = "\(tenure) sessions in this spot" }

        // Only a date we can see is quoted; history is a bounded window, so
        // "never done" can't be claimed.
        var what = pick.because
        if let lastDone {
            let weeks = calendar.dateComponents([.weekOfYear], from: lastDone, to: now).weekOfYear ?? 0
            if weeks >= 2 { what += ", last done \(weeks) weeks ago" }
        }
        return "\(why) · \(what)"
    }
}
