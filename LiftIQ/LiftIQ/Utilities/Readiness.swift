import Foundation

/// One answer of the three-tap readiness check-in.
enum ReadinessAnswer: String, Codable, CaseIterable, Identifiable, Hashable {
    case good
    case ok
    case rough

    var id: String { rawValue }

    var label: String {
        switch self {
        case .good: return "Good"
        case .ok: return "OK"
        case .rough: return "Rough"
        }
    }
}

/// How much today's workout gives way. Derived from the answers, never
/// stored on its own, so the rule can't drift from what was recorded.
enum ReadinessLevel: Int, Comparable {
    /// No Rough answers: the plan runs as written.
    case ready = 0
    /// One Rough answer: no weight goes up, one working set fewer.
    case easier = 1
    /// Two or more: as above, plus ~10% lighter top weights and the
    /// optional and last isolation exercise dropped.
    case rough = 2

    static func < (lhs: ReadinessLevel, rhs: ReadinessLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The lifter's own report, persisted on the session inside
/// `WorkoutAdaptation.readiness`. Self-reported on purpose: sleep and HRV
/// from Apple Health would need a new permission, and day-to-day HRV is as
/// noisy as the per-session e1RM we already refuse to read trends from.
struct ReadinessCheckIn: Codable, Hashable {
    var sleep: ReadinessAnswer
    var soreness: ReadinessAnswer
    var energy: ReadinessAnswer

    var roughCount: Int {
        [sleep, soreness, energy].filter { $0 == .rough }.count
    }

    var level: ReadinessLevel {
        switch roughCount {
        case 0: return .ready
        case 1: return .easier
        default: return .rough
        }
    }
}

/// Deterministic "how ready are you" adjustment. Conservative by design:
/// it only ever takes work away (sets, optional and isolation exercises,
/// load). The first exercise is never removed, though it loses a set and
/// runs at the easy-day load like everything else. A session
/// adjusted here still counts for streaks, blocks and PRs, but
/// `SlotHistory` skips it as progression input, so an easy day can't read
/// as a stall or drag the next suggestion down.
enum Readiness {
    static let setFloor = WorkoutAdapter.setFloor
    /// Share of the anchored top weight used on a rough day.
    static let roughLoadFactor = 0.9
    static let roughLoadPercent = 10

    // MARK: - Template

    static func adapt(
        _ template: WorkoutTemplate,
        checkIn: ReadinessCheckIn,
        context: WorkoutAdapter.Context,
        now: Date = Date()
    ) -> AdaptedWorkout {
        let level = checkIn.level
        let before = WorkoutAdapter.estimatedMinutes(template, context: context)
        var working = template
        var changes: [WorkoutChange] = []
        func name(_ id: String) -> String { context.exercises[id]?.name ?? id }

        let firstSlotId = WorkoutAdapter.flatSlots(template).first?.planned.id

        if level >= .rough {
            // Optional exercises, last first.
            for slot in WorkoutAdapter.flatSlots(working).reversed()
            where slot.planned.isOptional && slot.planned.id != firstSlotId {
                working = WorkoutAdapter.removing(slot.planned.id, from: working)
                changes.append(WorkoutChange(
                    id: UUID().uuidString, kind: .removedExercise,
                    exerciseId: slot.planned.exerciseId, exerciseName: name(slot.planned.exerciseId),
                    reason: "Optional. Not today."
                ))
            }
            // The last isolation exercise, as long as something else stays.
            let remaining = WorkoutAdapter.flatSlots(working)
            if remaining.count > 1,
               let last = remaining.last(where: {
                   WorkoutAdapter.isIsolation($0.planned, context: context) && $0.planned.id != firstSlotId
               }) {
                working = WorkoutAdapter.removing(last.planned.id, from: working)
                changes.append(WorkoutChange(
                    id: UUID().uuidString, kind: .removedExercise,
                    exerciseId: last.planned.exerciseId, exerciseName: name(last.planned.exerciseId),
                    reason: "Last isolation exercise. The big lifts get your energy."
                ))
            }
        }

        if level >= .easier {
            for slot in WorkoutAdapter.flatSlots(working) where slot.planned.sets > setFloor {
                let from = slot.planned.sets
                working = WorkoutAdapter.updating(slot.planned.id, in: working) { $0.sets = from - 1 }
                changes.append(WorkoutChange(
                    id: UUID().uuidString, kind: .reducedSets,
                    exerciseId: slot.planned.exerciseId, exerciseName: name(slot.planned.exerciseId),
                    fromValue: from, toValue: from - 1,
                    reason: "One set fewer. Still counts."
                ))
            }
        }

        let after = WorkoutAdapter.estimatedMinutes(working, context: context)
        if level >= .easier { working.estimatedDurationMinutes = after }
        return AdaptedWorkout(
            template: working,
            changes: changes,
            record: WorkoutAdaptation(
                kind: .readiness, changes: changes, usedAI: false, acceptedAt: now, readiness: checkIn
            ),
            minutesBefore: before,
            minutesAfter: after,
            sourceTemplateId: template.id,
            planId: template.planId
        )
    }

    // MARK: - Repeated rough days

    static let roughDayWindowDays = 14
    static let roughDayNudgeCount = 3

    /// Easy days are skipped as progression history, so a lifter who is
    /// rough every week gets no increase and no stall, and nothing would
    /// ever say so. Three in two weeks is worth one fact-only coach line.
    /// Returns the count when it should show: dismissing hides it until the
    /// next rough day after the dismissal.
    static func roughDayNudge(
        sessions: [WorkoutSession],
        dismissedAt: Date?,
        now: Date = Date()
    ) -> Int? {
        let since = now.addingTimeInterval(-Double(roughDayWindowDays) * 86_400)
        let rough = sessions.filter {
            $0.status == .completed && $0.isReadinessAdjusted && $0.startedAt >= since && $0.startedAt <= now
        }
        guard rough.count >= roughDayNudgeCount, let latest = rough.map(\.startedAt).max() else { return nil }
        if let dismissedAt, latest <= dismissedAt { return nil }
        return rough.count
    }

    // MARK: - Load

    /// Today's suggestion on an easy day. No weight goes up: the anchor is
    /// the lighter of the suggestion and last session's top weight (a stall
    /// back-off or a new rep range is already re-derived for today and kept).
    /// A rough day takes ~10% off that, rounded down to the lifter's plate
    /// step, except after a stall: the back-off is already ~10% light, and
    /// stacking another 10% (~19%) is too light to learn anything from. Bodyweight and timed holds are left alone; one set fewer
    /// covers them.
    static func adjusted(
        _ suggestion: ProgressionSuggestion,
        level: ReadinessLevel,
        exercise: Exercise?,
        increments: WeightIncrements
    ) -> ProgressionSuggestion {
        guard level > .ready, suggestion.suggestedWeight > 0 else { return suggestion }
        var anchor = suggestion.suggestedWeight
        switch suggestion.reason {
        case .bodyweight, .hold, .easyDay:
            return suggestion
        case .increase(let previousTopKg),
             .holdNearTarget(let previousTopKg, _, _),
             .holdFloorMissed(let previousTopKg, _, _),
             .holdRebuilding(let previousTopKg, _, _),
             .returning(let previousTopKg, _):
            if previousTopKg > 0 { anchor = min(anchor, previousTopKg) }
        default:
            // Stall back-off, new rep range (and any reason added later):
            // already re-derived for today, so the suggestion is the anchor.
            break
        }
        var weight = anchor
        if level >= .rough, !suggestion.isStalled {
            let step = increments.increment(for: exercise)
            let lighter = anchor * roughLoadFactor
            let rounded = step > 0 ? (lighter / step).rounded(.down) * step : lighter
            // Too light to take a step off (a tiny dumbbell): keep the anchor
            // rather than turn a loaded lift into "bodyweight".
            weight = rounded > 0 ? rounded : anchor
        }
        return ProgressionSuggestion(
            exerciseId: suggestion.exerciseId,
            suggestedWeight: weight,
            suggestedRepsMin: suggestion.suggestedRepsMin,
            suggestedRepsMax: suggestion.suggestedRepsMax,
            reason: .easyDay(anchorKg: anchor, lighter: weight < anchor - 0.001),
            suggestedHoldSeconds: suggestion.suggestedHoldSeconds
        )
    }

    /// The suggestions Today prints for an easy day, so its numbers match
    /// the workout screen's.
    static func adjusted(
        _ suggestions: [PlanSlotSuggestion],
        level: ReadinessLevel,
        exercises: [String: Exercise],
        increments: WeightIncrements
    ) -> [PlanSlotSuggestion] {
        guard level > .ready else { return suggestions }
        return suggestions.map { item in
            PlanSlotSuggestion(
                dayId: item.dayId,
                dayName: item.dayName,
                planned: item.planned,
                suggestion: adjusted(
                    item.suggestion, level: level,
                    exercise: exercises[item.planned.exerciseId], increments: increments
                )
            )
        }
    }
}
