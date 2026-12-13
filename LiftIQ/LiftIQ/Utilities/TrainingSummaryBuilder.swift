import Foundation

/// Builds the `TrainingSummary` that plan generation and plan-wide edits
/// receive, from completed sessions and the lifter's plans. Pure, so the
/// exact payload that leaves the device is testable.
///
/// Every per-slot signal is resolved through the session's plan and the
/// log's `plannedExerciseId`, never by exercise id alone: a lift that sits on
/// a heavy day and a volume day is graded against each slot's own rep floor,
/// so 5-rep sets on Monday can't read as "missed reps" against Thursday's
/// 10-12. Logs with no slot (older sessions, one-session AI edits) still feed
/// the exercise's strength history but no slot-based signal.
///
/// Strength direction is `StrengthTrend`'s gated verdict, the same one the
/// Progress tab shows — "unclear" is the expected answer and is never turned
/// into a plateau claim here or by the model.
enum TrainingSummaryBuilder {
    static let windowWeeks = 12
    static let maxExercises = 40
    static let maxPreviousPrograms = 3
    static let maxProgramExerciseIds = 80
    /// Durations past this are forgotten sessions, not long workouts.
    static let maxPlausibleMinutes = 240

    static func windowStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: -windowWeeks * 7, to: now) ?? now
    }

    /// - Parameters:
    ///   - currentPlanId: the plan being edited, left out of
    ///     `previousPrograms`. Nil for a brand-new program, so the active plan
    ///     is the most recent "previous" one.
    /// - Returns: nil when there is no history and no earlier program — there
    ///   is nothing to learn from yet.
    static func build(
        sessions: [WorkoutSession],
        plans: [WorkoutPlan],
        activePlan: WorkoutPlan?,
        currentPlanId: String?,
        exercises: [String: Exercise],
        unitSystem: UnitSystem,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TrainingSummary? {
        let start = windowStart(now: now, calendar: calendar)
        let completed = sessions
            .filter { $0.status == .completed && $0.startedAt >= start && $0.startedAt <= now }
            .sorted { $0.startedAt < $1.startedAt }
        let previousPrograms = programHistory(plans: plans, excluding: currentPlanId, calendar: calendar)
        guard !completed.isEmpty || !previousPrograms.isEmpty else { return nil }

        let plansById = Dictionary(plans.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var stats: [String: ExerciseStats] = [:]
        var durations: [String: [Int]] = [:]  // active-plan day id → minutes

        func touch(_ exerciseId: String, fallbackName: String?) {
            if stats[exerciseId] == nil {
                stats[exerciseId] = ExerciseStats(
                    name: exercises[exerciseId]?.name ?? fallbackName ?? exerciseId
                )
            }
        }

        for session in completed {
            let plan = session.planId.flatMap { plansById[$0] }
            let day = plan?.workouts.first { $0.id == session.workoutTemplateId }
            let slots = day.map(Self.slotsById) ?? [:]
            // Adapted sessions were shortened or re-equipped on purpose;
            // their missing exercises and shorter times say nothing about
            // the plan.
            let adapted = session.adaptation != nil || session.templateOverride != nil

            for log in session.exerciseLogs {
                let slot = log.plannedExerciseId.flatMap { slots[$0] }
                touch(log.exerciseId, fallbackName: log.exerciseName)

                if let slot, slot.exerciseId != log.exerciseId {
                    touch(slot.exerciseId, fallbackName: nil)
                    stats[slot.exerciseId]?.timesSwappedOut += 1
                    stats[slot.exerciseId]?.replacements[log.exerciseId, default: 0] += 1
                }

                let working = log.sets.filter { $0.setType == .working && $0.hasLoggedWork }
                guard !working.isEmpty else {
                    if let slot, !slot.isOptional, !adapted {
                        stats[log.exerciseId]?.timesSkipped += 1
                    }
                    continue
                }

                stats[log.exerciseId]?.sessions += 1
                if let best = working.filter({ $0.weightKg > 0 && $0.reps > 0 })
                    .max(by: { $0.estimated1RM < $1.estimated1RM }) {
                    stats[log.exerciseId]?.observe(best, at: session.startedAt)
                }

                let tracksTime = exercises[log.exerciseId]?.tracksTime ?? false
                if let slot, !tracksTime, missedRepFloor(working, repsMin: slot.repsMin) {
                    stats[log.exerciseId]?.missedRepTargetSessions += 1
                }
            }

            // Slots the session never materialized (removed "just for
            // today"). Only countable when the logs carry slot ids — older
            // sessions can't tell a removal from a swap.
            if let day, !adapted, session.exerciseLogs.contains(where: { $0.plannedExerciseId != nil }) {
                let present = Set(session.exerciseLogs.compactMap(\.plannedExerciseId))
                for slot in day.exerciseGroups.flatMap(\.exercises)
                where !slot.isOptional && !present.contains(slot.id) {
                    touch(slot.exerciseId, fallbackName: nil)
                    stats[slot.exerciseId]?.timesSkipped += 1
                }
            }

            if let day, !adapted, let plan, plan.id == activePlan?.id, session.durationSeconds > 0 {
                let minutes = Int((Double(session.durationSeconds) / 60).rounded())
                if minutes <= maxPlausibleMinutes {
                    durations[day.id, default: []].append(minutes)
                }
            }
        }

        let activeExerciseIds = Set(
            (activePlan?.workouts ?? []).flatMap { $0.exerciseGroups.flatMap(\.exercises).map(\.exerciseId) }
        )
        let ranked = stats
            .filter { $0.value.hasSignal }
            .sorted { lhs, rhs in
                let lhsActive = activeExerciseIds.contains(lhs.key)
                let rhsActive = activeExerciseIds.contains(rhs.key)
                if lhsActive != rhsActive { return lhsActive }
                if lhs.value.sessions != rhs.value.sessions { return lhs.value.sessions > rhs.value.sessions }
                return lhs.key < rhs.key
            }
            .prefix(maxExercises)

        let exercisePerformance = ranked.map { exerciseId, entry in
            TrainingSummary.ExercisePerformance(
                exerciseId: exerciseId,
                name: clippedName(entry.name, fallback: exerciseId),
                sessions: min(entry.sessions, 500),
                firstBest: entry.firstBest.map { bestSet($0, unitSystem: unitSystem) },
                recentBest: entry.recentBest.map { bestSet($0, unitSystem: unitSystem) },
                trend: trend(dates: entry.dates, e1RMs: entry.e1RMs),
                missedRepTargetSessions: min(entry.missedRepTargetSessions, 500),
                timesSkipped: min(entry.timesSkipped, 500),
                timesSwappedOut: min(entry.timesSwappedOut, 500),
                usualReplacementId: entry.replacements
                    .max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
            )
        }

        let days = (activePlan?.workouts ?? [])
            .filter { (1...14).contains($0.dayNumber) }
            .compactMap { day -> TrainingSummary.DayPerformance? in
                guard let minutes = durations[day.id], !minutes.isEmpty else { return nil }
                let average = Double(minutes.reduce(0, +)) / Double(minutes.count)
                return TrainingSummary.DayPerformance(
                    dayNumber: day.dayNumber,
                    name: clippedName(day.name, fallback: "Day \(day.dayNumber)"),
                    plannedMinutes: min(max(day.estimatedDurationMinutes, 0), 600),
                    averageActualMinutes: min(Int(average.rounded()), 600),
                    sessions: min(minutes.count, 500)
                )
            }
            .prefix(7)

        let moods = completed.compactMap(\.mood).filter { (1...5).contains($0) }.map(Double.init)
        let rpes = completed.flatMap(\.exerciseLogs).flatMap(\.sets)
            .filter { $0.setType == .working && $0.hasLoggedWork }
            .compactMap(\.rpe)
            .filter { (1...10).contains($0) }

        return TrainingSummary(
            windowWeeks: windowWeeks,
            weightUnit: UnitConversionService.weightLabel(for: unitSystem),
            sessionsCompleted: min(completed.count, 2000),
            plannedSessionsPerWeek: activePlan.map { min(7, max(1, $0.workoutsPerWeek)) },
            averageSessionsPerWeek: sessionsPerWeek(completed, windowStart: start, now: now),
            averageDifficulty: oneDecimal(mean(moods)),
            averageRPE: oneDecimal(mean(rpes)),
            exercises: Array(exercisePerformance),
            days: Array(days),
            previousPrograms: previousPrograms
        )
    }

    // MARK: - Pieces

    private struct ExerciseStats {
        var name: String
        var sessions = 0
        var dates: [Date] = []
        var e1RMs: [Double] = []
        var firstBest: SetLog?
        var recentBest: SetLog?
        var missedRepTargetSessions = 0
        var timesSkipped = 0
        var timesSwappedOut = 0
        var replacements: [String: Int] = [:]

        init(name: String) { self.name = name }

        /// Sessions arrive oldest first.
        mutating func observe(_ set: SetLog, at date: Date) {
            dates.append(date)
            e1RMs.append(set.estimated1RM)
            if firstBest == nil { firstBest = set }
            recentBest = set
        }

        var hasSignal: Bool { sessions > 0 || timesSkipped > 0 || timesSwappedOut > 0 }
    }

    private static func slotsById(_ day: WorkoutTemplate) -> [String: PlannedExercise] {
        Dictionary(
            day.exerciseGroups.flatMap(\.exercises).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The top set drives progression (`ProgressionService`), so a session
    /// "missed" only when even the best set at the top weight fell short of
    /// the floor — one tired last set is drop-off, not a miss.
    static func missedRepFloor(_ working: [SetLog], repsMin: Int) -> Bool {
        let counted = working.filter { $0.reps > 0 }
        guard let topWeight = counted.map(\.weightKg).max() else { return false }
        let bestAtTop = counted.filter { $0.weightKg == topWeight }.map(\.reps).max() ?? 0
        return bestAtTop < repsMin
    }

    private static func trend(dates: [Date], e1RMs: [Double]) -> TrainingSummary.Trend {
        guard let fit = StrengthTrend.fit(dates: dates, e1RMs: e1RMs) else { return .insufficientData }
        switch fit.verdict {
        case .insufficientData: return .insufficientData
        case .unclear: return .unclear
        case .progressing: return .progressing
        case .declining: return .declining
        }
    }

    private static func programHistory(
        plans: [WorkoutPlan],
        excluding currentPlanId: String?,
        calendar: Calendar
    ) -> [TrainingSummary.ProgramHistoryEntry] {
        plans
            .filter { $0.id != currentPlanId }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(maxPreviousPrograms)
            .map { plan -> TrainingSummary.ProgramHistoryEntry in
                var seen = Set<String>()
                let ids = plan.workouts
                    .flatMap { $0.exerciseGroups.flatMap(\.exercises).map(\.exerciseId) }
                    .filter { !$0.isEmpty && $0.count <= 200 && seen.insert($0).inserted }
                return TrainingSummary.ProgramHistoryEntry(
                    name: clippedName(plan.name, fallback: "Program"),
                    templateType: plan.templateType.rawValue,
                    startedOn: dayString(plan.createdAt, calendar: calendar),
                    exerciseIds: Array(ids.prefix(maxProgramExerciseIds))
                )
            }
    }

    private static func sessionsPerWeek(_ sessions: [WorkoutSession], windowStart: Date, now: Date) -> Double {
        guard let first = sessions.first?.startedAt else { return 0 }
        // A lifter who started three weeks ago trains over three weeks, not
        // twelve.
        let spanStart = max(first, windowStart)
        let weeks = max(1, min(Double(windowWeeks), (now.timeIntervalSince(spanStart) / (7 * 86_400)).rounded(.up)))
        return min(14, (Double(sessions.count) / weeks * 10).rounded() / 10)
    }

    private static func bestSet(_ set: SetLog, unitSystem: UnitSystem) -> TrainingSummary.BestSet {
        let weight = UnitConversionService.convertWeight(set.weightKg, to: unitSystem)
        return TrainingSummary.BestSet(weight: min((weight * 10).rounded() / 10, 2000), reps: min(set.reps, 300))
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private static func oneDecimal(_ value: Double?) -> Double? {
        value.map { ($0 * 10).rounded() / 10 }
    }

    private static func clippedName(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? fallback : trimmed
        return String(value.prefix(120))
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
