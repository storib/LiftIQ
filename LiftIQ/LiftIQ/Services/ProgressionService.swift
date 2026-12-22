import Foundation

/// Why the suggestion is what it is. The card renders copy, tint, and icon
/// from this; the service never produces user-facing strings (they would
/// have to be unit-aware, and the View owns the unit system).
enum ProgressionReason: Equatable {
    /// The best top-weight set reached repsMax and no top-weight set fell
    /// below repsMin: move up.
    case increase(previousTopKg: Double)
    /// Every top-weight set met the floor but the best one is short of the
    /// ceiling: hold, `repsToGo` more reps on the best set moves up.
    /// `topReps` were done at `previousTopKg`, which can sit below the
    /// suggested weight after a light week (the recent-best floor).
    case holdNearTarget(previousTopKg: Double, topReps: [Int], repsToGo: Int)
    /// A top-weight set dipped under the floor while the best set met it.
    /// Ordinary fatigue drop-off across sets, not a stall.
    case holdFloorMissed(previousTopKg: Double, topReps: [Int], bestReps: Int)
    /// First session at a weight above the previous session's proven top:
    /// rebuilding reps after an increase is expected, not a miss.
    case holdRebuilding(previousTopKg: Double, topReps: [Int], repsToGo: Int)
    /// `sessions` consecutive sessions at `stuckKg` where even the best
    /// top-weight set missed the floor: back off ~10% as a probe.
    case stall(stuckKg: Double, sessions: Int)
    /// No external load logged: progress by reps; never increment or stall.
    case bodyweight(bestReps: Int)
    /// A timed hold (plank): progress by seconds. `bestSeconds` is the
    /// longest working hold last session; `targetSeconds` is what moves the
    /// lifter up (the prescription's ceiling, or 5s past it once reached).
    case hold(bestSeconds: Int, targetSeconds: Int)
    /// Last session's reps sit far outside today's prescription (the plan's
    /// rep range changed, e.g. 4-6 to 10-12): the old top weight says
    /// nothing about the new range, so the suggestion is re-derived from the
    /// estimated max. `previousReps` were done at `previousTopKg`.
    case newRepRange(previousTopKg: Double, previousReps: Int)
    /// Last session earned an increase, but it was `weeksAway` weeks ago
    /// (`Constants.returnGapDays` or more: a long break, or a lift rotated
    /// back into its slot after a block away). Re-establish the old top
    /// weight before adding to it.
    case returning(previousTopKg: Double, weeksAway: Int)
    /// The lifter reported a rough day (`Readiness.adjusted`): no weight
    /// goes up from `anchorKg`, and `lighter` means ~10% came off it.
    /// Never produced by the service itself.
    case easyDay(anchorKg: Double, lighter: Bool)
}

extension ProgressionReason {
    /// Stable label for beta events; never shown to the user.
    var analyticsName: String {
        switch self {
        case .increase: return "increase"
        case .holdNearTarget: return "holdNearTarget"
        case .holdFloorMissed: return "holdFloorMissed"
        case .holdRebuilding: return "holdRebuilding"
        case .stall: return "stall"
        case .bodyweight: return "bodyweight"
        case .hold: return "hold"
        case .newRepRange: return "newRepRange"
        case .returning: return "returning"
        case .easyDay: return "easyDay"
        }
    }
}

struct ProgressionSuggestion: Equatable {
    let exerciseId: String
    /// kg; 0 means no load (bodyweight).
    let suggestedWeight: Double
    let suggestedRepsMin: Int
    let suggestedRepsMax: Int
    let reason: ProgressionReason
    /// Seconds to aim for on a timed hold; nil for rep-counted exercises.
    /// Declared last with a default so existing call sites stay unchanged.
    var suggestedHoldSeconds: Int? = nil

    /// An acute load-management signal ("back off ~10% and rebuild"), not a
    /// long-term plateau claim — per-session data is far too noisy for that
    /// (see StrengthTrend for the honest long-window version).
    var isStalled: Bool {
        if case .stall = reason { return true }
        return false
    }
}

/// Double progression where the top set drives the decision. Plans routinely
/// prescribe wide ranges (8-15), and normal fatigue means only the first set
/// reaches the ceiling; requiring every set to hit it made progression
/// nearly unreachable and read ordinary drop-off as a stall.
final class ProgressionService {
    func suggest(
        for exercise: PlannedExercise,
        previousLogs: [ExerciseLog],
        exerciseInfo: Exercise?,
        increments: WeightIncrements = .standard,
        now: Date? = nil
    ) -> ProgressionSuggestion? {
        guard let lastLog = previousLogs.first else { return nil }
        let workingSets = lastLog.sets.filter { $0.setType == .working }
        guard !workingSets.isEmpty else { return nil }

        let repsMin = exercise.repsMin
        let repsMax = max(exercise.repsMin, exercise.repsMax)

        // Timed holds progress in seconds. The prescription carries the
        // target as repsMin/repsMax (the plan has no separate seconds
        // field), so repsMax is the ceiling to reach; once reached, add 5s.
        if exerciseInfo?.tracksTime == true {
            let bestSeconds = workingSets.map(\.heldSeconds).max() ?? 0
            guard bestSeconds > 0 else { return nil }
            let hold = HoldPrescription.seconds(for: exercise)
            let target = bestSeconds >= hold.max
                ? bestSeconds + Constants.holdProgressionStepSeconds
                : hold.max
            return ProgressionSuggestion(
                exerciseId: exercise.exerciseId,
                suggestedWeight: 0,
                suggestedRepsMin: hold.min,
                suggestedRepsMax: hold.max,
                reason: .hold(bestSeconds: bestSeconds, targetSeconds: target),
                suggestedHoldSeconds: target
            )
        }

        // Unloaded movements progress by reps only. Without this branch a
        // bodyweight lift at max reps would suggest 0 + increment kg.
        let weighted = workingSets.filter { $0.weightKg > 0 }
        guard !weighted.isEmpty else {
            return ProgressionSuggestion(
                exerciseId: exercise.exerciseId,
                suggestedWeight: 0,
                suggestedRepsMin: repsMin,
                suggestedRepsMax: repsMax,
                reason: .bodyweight(bestReps: workingSets.map(\.reps).max() ?? 0)
            )
        }

        // Anchor to the heaviest working set of the last session. Anchoring to
        // the first set undershoots badly for lifters who ramp across sets.
        let topWeight = weighted.map(\.weightKg).max() ?? 0
        let topSets = weighted.filter { $0.weightKg >= topWeight - 0.001 }
        let topReps = topSets.map(\.reps)
        let bestReps = topReps.max() ?? 0
        // Suggestions build on the loadable weight `topWeight` stands for;
        // matching sessions against each other stays on what was logged.
        let topLoadable = increments.baseline(topWeight, for: exerciseInfo)
        let allAboveFloor = topReps.allSatisfy { $0 >= repsMin }

        // A prescription change (4-6 becomes 10-12, or the reverse) leaves the
        // last top weight meaningless: holding a 5-rep weight for sets of 10
        // fails every set, and +1 increment on a 20-rep weight for sets of 5
        // is a warm-up. Re-derive the weight from the estimated max instead.
        // The gap has to be large — a lifter a rep or two outside the range
        // is ordinary progression (or a stall) and stays on the paths below.
        if let rederived = rederivedWeight(
            topWeight: topWeight, bestReps: bestReps,
            repsMin: repsMin, repsMax: repsMax,
            increments: increments, exercise: exerciseInfo
        ) {
            // Far below the floor for `stallThreshold` sessions running at the
            // same weight is a stall, whatever caused it: keep it a stall so
            // the coach can offer a change, but suggest the lighter of the
            // back-off and the re-derived weight. (The logs don't record the
            // prescription they were lifted under, so three heavy sessions
            // from before a range edit read the same way; applying a coach
            // suggestion snoozes the edited slot, which covers the common case.)
            if bestReps < repsMin {
                let misses = consecutiveFloorMisses(logs: previousLogs, repsMin: repsMin, atWeight: topWeight)
                let backoff = backoffWeight(from: topLoadable, increments: increments, exercise: exerciseInfo)
                if misses >= Constants.stallThreshold, backoff < topLoadable - 0.001 {
                    return ProgressionSuggestion(
                        exerciseId: exercise.exerciseId,
                        suggestedWeight: min(backoff, rederived),
                        suggestedRepsMin: repsMin,
                        suggestedRepsMax: repsMax,
                        reason: .stall(stuckKg: topLoadable, sessions: misses)
                    )
                }
            }
            return ProgressionSuggestion(
                exerciseId: exercise.exerciseId,
                suggestedWeight: rederived,
                suggestedRepsMin: repsMin,
                suggestedRepsMax: repsMax,
                reason: .newRepRange(previousTopKg: topLoadable, previousReps: bestReps)
            )
        }

        // A deload or an off week shouldn't drag the suggestion below what the
        // lifter recently handled: floor it at the best recent top-set weight
        // where the rep floor was met. But one light session is a deload; two
        // lighter sessions in a row is a choice, and a floor that ignores it
        // keeps suggesting a weight the lifter has stopped using (beta
        // telemetry: bench suggested at 135 lb for weeks while every session
        // was logged at 115).
        //
        // Only sessions since the last stall count: after a stall's ~10%
        // back-off, the weight that stalled (and the proven sessions before
        // it) must not pull the very next suggestion straight back up to it.
        let sinceStall = logsSinceLastStall(previousLogs, repsMin: repsMin)
        let provenRecentTop = sinceStall
            .compactMap { provenTopWeight(in: $0, repsMin: repsMin) }
            .max() ?? 0
        let choseLighter = previousLogs.count >= 2 && previousLogs.prefix(2).allSatisfy {
            (topWorkingWeight(in: $0) ?? 0) < provenRecentTop - 0.001
        }
        let bestRecentTop = choseLighter ? 0 : increments.baseline(provenRecentTop, for: exerciseInfo)

        if bestReps >= repsMax && allAboveFloor {
            // An increase earned weeks ago isn't one today: after a long
            // gap (a break, or a lift rotated back in after a block away)
            // the lifter re-establishes the old top weight first.
            // `now` is opt-in so pure callers stay date-free; Today and the
            // workout screen both pass theirs so they still agree.
            if let now, let last = lastLog.sets.compactMap(\.completedAt).max(),
               now.timeIntervalSince(last) >= Double(Constants.returnGapDays) * 86_400 {
                return ProgressionSuggestion(
                    exerciseId: exercise.exerciseId,
                    suggestedWeight: topLoadable,
                    suggestedRepsMin: repsMin,
                    suggestedRepsMax: repsMax,
                    reason: .returning(
                        previousTopKg: topLoadable,
                        weeksAway: Int(now.timeIntervalSince(last) / (7 * 86_400))
                    )
                )
            }
            return ProgressionSuggestion(
                exerciseId: exercise.exerciseId,
                suggestedWeight: max(increments.stepUp(from: topLoadable, for: exerciseInfo), bestRecentTop),
                suggestedRepsMin: repsMin,
                suggestedRepsMax: repsMax,
                reason: .increase(previousTopKg: topLoadable)
            )
        }

        // Stall: even the best top-weight set missed the floor for N
        // consecutive sessions at this same weight. Requiring the same weight
        // matters — after an increase the lifter legitimately rebuilds reps
        // from below the ceiling, and that must not read as a stall.
        if bestReps < repsMin {
            let misses = consecutiveFloorMisses(logs: previousLogs, repsMin: repsMin, atWeight: topWeight)
            let backoff = backoffWeight(from: topLoadable, increments: increments, exercise: exerciseInfo)
            // At very light loads there is nothing to back off to; a stall
            // that can't change the weight is just noise.
            if misses >= Constants.stallThreshold, backoff < topLoadable - 0.001 {
                return ProgressionSuggestion(
                    exerciseId: exercise.exerciseId,
                    suggestedWeight: backoff,
                    suggestedRepsMin: repsMin,
                    suggestedRepsMax: repsMax,
                    reason: .stall(stuckKg: topLoadable, sessions: misses)
                )
            }
        }

        let holdWeight = max(topLoadable, bestRecentTop)
        let reason: ProgressionReason
        if !allAboveFloor {
            reason = .holdFloorMissed(previousTopKg: topLoadable, topReps: topReps, bestReps: bestReps)
        } else if let priorTop = previousLogs.dropFirst().first.flatMap({ provenTopWeight(in: $0, repsMin: repsMin) }),
                  priorTop < topWeight - 0.001 {
            reason = .holdRebuilding(previousTopKg: topLoadable, topReps: topReps, repsToGo: repsMax - bestReps)
        } else {
            reason = .holdNearTarget(previousTopKg: topLoadable, topReps: topReps, repsToGo: repsMax - bestReps)
        }
        return ProgressionSuggestion(
            exerciseId: exercise.exerciseId,
            suggestedWeight: holdWeight,
            suggestedRepsMin: repsMin,
            suggestedRepsMax: repsMax,
            reason: reason
        )
    }

    /// The session's top working weight, but only when at least one set at
    /// that weight met the rep floor — an aborted or failed attempt isn't
    /// proof the weight is owned.
    private func provenTopWeight(in log: ExerciseLog, repsMin: Int) -> Double? {
        let sets = log.sets.filter { $0.setType == .working && $0.weightKg > 0 }
        guard let top = topWorkingWeight(in: log) else { return nil }
        let topSets = sets.filter { $0.weightKg >= top - 0.001 }
        return topSets.contains { $0.reps >= repsMin } ? top : nil
    }

    /// The weight for today's range when last session's best top set was far
    /// outside it, else nil. "Far" is 3 or more reps under the floor (5 on
    /// 8-12: a 5RM held for sets of 8 fails every set), or more than
    /// max(3, half the ceiling) reps over the ceiling. The weight targets the
    /// top of the new range from the Epley max, rounded down to a loadable
    /// increment: Epley overestimates from high-rep sets, and a conservative
    /// first session leaves room for the normal increase to take over.
    private func rederivedWeight(
        topWeight: Double, bestReps: Int, repsMin: Int, repsMax: Int,
        increments: WeightIncrements, exercise: Exercise?
    ) -> Double? {
        guard bestReps > 0, increments.increment(for: exercise) > 0 else { return nil }
        let farBelow = bestReps <= repsMin - 3
        let farAbove = bestReps >= repsMax + max(3, repsMax / 2)
        guard farBelow || farAbove else { return nil }
        let estimatedMax = Epley.estimated1RM(weight: topWeight, reps: bestReps)
        let target = estimatedMax / (1 + Double(repsMax) / 30)
        return max(increments.roundedDown(target, for: exercise), increments.lightest(for: exercise))
    }

    /// `logs` (newest first) cut at the most recent stall run: a run of
    /// `Constants.stallThreshold` consecutive floor misses at one top weight.
    /// Empty when the newest session is itself part of such a run.
    private func logsSinceLastStall(_ logs: [ExerciseLog], repsMin: Int) -> [ExerciseLog] {
        for index in logs.indices {
            guard let top = topWorkingWeight(in: logs[index]) else { continue }
            let misses = consecutiveFloorMisses(logs: Array(logs[index...]), repsMin: repsMin, atWeight: top)
            if misses >= Constants.stallThreshold {
                return Array(logs[..<index])
            }
        }
        return logs
    }

    /// Heaviest loaded working set of a session, proven or not.
    private func topWorkingWeight(in log: ExerciseLog) -> Double? {
        log.sets.filter { $0.setType == .working && $0.weightKg > 0 }.map(\.weightKg).max()
    }

    /// ~10% reduction rounded down to a loadable increment, always at least
    /// one increment below the stalled weight.
    private func backoffWeight(from weight: Double, increments: WeightIncrements, exercise: Exercise?) -> Double {
        let target = increments.roundedDown(weight * 0.9, for: exercise)
        var oneStepDown = weight - increments.increment(for: exercise)
        // A light whole-pound weight (12 lb) isn't on the 5 lb grid itself.
        if increments.unit == .imperial { oneStepDown = increments.roundedDown(oneStepDown, for: exercise) }
        return max(min(target, oneStepDown), increments.lightest(for: exercise))
    }

    /// Consecutive recent sessions (newest first) whose top working weight is
    /// at the stalled weight and where every top set missed the rep floor.
    /// Stops at the first session that met the floor on any top set or was
    /// lifted at a different top weight.
    private func consecutiveFloorMisses(logs: [ExerciseLog], repsMin: Int, atWeight weight: Double) -> Int {
        var count = 0
        for log in logs {
            let sets = log.sets.filter { $0.setType == .working && $0.weightKg > 0 }
            guard let top = sets.map(\.weightKg).max(), abs(top - weight) < 0.1 else { break }
            let topSets = sets.filter { $0.weightKg >= top - 0.001 }
            if topSets.allSatisfy({ $0.reps < repsMin }) { count += 1 } else { break }
        }
        return count
    }
}
