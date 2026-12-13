import Foundation

/// Pure decisions behind the Today screen (Hexbar spec, "Today screen").
/// Today answers three questions in three seconds: what am I doing, what
/// changed since last time, and where do I tap to start.
enum TodayPlan {

    // MARK: Coach slot

    /// What the single coach block shows. Exactly one, first that applies.
    enum CoachSlot: Equatable {
        case blockReview
        case programRefresh
        case coachSuggestion
        /// Several readiness-adjusted ("rough") days lately: a fact, not a
        /// diagnosis. Carries the count.
        case roughDays(Int)
        case weeklyCheckIn
        /// Today's progression change, the default.
        case progressionChange(PlanSlotSuggestion)
        /// Deload week, when nothing above applies.
        case deload
        case none
    }

    /// Priority: block review, program refresh, coach suggestion (a stalled
    /// lift), repeated rough days, deload note, today's progression change, weekly check-in.
    /// A deload week never announces an increase: the plan says back off,
    /// and the one coach sentence can't contradict it. Today's change beats
    /// the check-in, which otherwise sits there from Monday until dismissed
    /// and would hide "what changed today" all week (the check-in then gets
    /// a quiet row under the week strip instead).
    static func coachSlot(
        hasBlockReview: Bool,
        hasProgramRefresh: Bool,
        hasCoachSuggestion: Bool,
        weeklyCheckInVisible: Bool,
        todaysChange: PlanSlotSuggestion?,
        isDeloadWeek: Bool,
        roughDayCount: Int? = nil
    ) -> CoachSlot {
        if hasBlockReview { return .blockReview }
        if hasProgramRefresh { return .programRefresh }
        if hasCoachSuggestion { return .coachSuggestion }
        if let roughDayCount { return .roughDays(roughDayCount) }
        if isDeloadWeek { return .deload }
        if let todaysChange { return .progressionChange(todaysChange) }
        if weeklyCheckInVisible { return .weeklyCheckIn }
        return .none
    }

    // MARK: What changed today

    /// Lifts on `dayId` whose weight goes up today, in plan order.
    static func increases(in suggestions: [PlanSlotSuggestion], dayId: String?) -> [PlanSlotSuggestion] {
        guard let dayId else { return [] }
        return suggestions.filter {
            guard $0.dayId == dayId, case .increase = $0.suggestion.reason else { return false }
            return true
        }
    }

    /// Plan slot ids on `dayId` whose weight goes up today, for the "View
    /// exercises" list's up arrows. Slots, not exercise ids: a day with the
    /// same lift twice (top set plus back-off) arrows only the one going up.
    static func increasedSlotIds(in suggestions: [PlanSlotSuggestion], dayId: String?) -> Set<String> {
        Set(increases(in: suggestions, dayId: dayId).map(\.planned.id))
    }

    /// The suggested weight per plan slot on `dayId`, for the exercise list.
    static func suggestedWeights(in suggestions: [PlanSlotSuggestion], dayId: String?) -> [String: Double] {
        guard let dayId else { return [:] }
        var result: [String: Double] = [:]
        for item in suggestions where item.dayId == dayId && item.suggestion.suggestedWeight > 0 {
            result[item.planned.id] = item.suggestion.suggestedWeight
        }
        return result
    }

    // MARK: Hero line

    static func workingSetCount(_ template: WorkoutTemplate) -> Int {
        template.exerciseGroups.flatMap(\.exercises).reduce(0) { $0 + $1.sets }
    }

    static func exerciseCount(_ template: WorkoutTemplate) -> Int {
        template.exerciseGroups.flatMap(\.exercises).count
    }

    /// "52 min · 6 exercises · 18 working sets"
    static func heroLine(_ template: WorkoutTemplate, minutes: Int) -> String {
        let exercises = exerciseCount(template)
        let sets = workingSetCount(template)
        return [
            "\(minutes) min",
            "\(exercises) exercise\(exercises == 1 ? "" : "s")",
            "\(sets) working set\(sets == 1 ? "" : "s")",
        ].joined(separator: " · ")
    }

    /// The greeting's time of day.
    static func greeting(at date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        default: return "Good evening"
        }
    }
}

/// Today's one progress highlight. A trend claim only when the long-window
/// estimator backs it (`StrengthTrend`, ≥ 8 sessions over ≥ 8 weeks, ~90%
/// confident): per-session e1RM noise (~9%) makes "first vs last session"
/// gains mostly luck, and the biggest of several noisy differences is almost
/// always a convincing-looking one. Without such a trend it states a fact,
/// the best set in the window, which can't be wrong.
struct ProgressHighlight: Equatable {
    enum Kind: Equatable {
        /// The lift's trend is confidently up; `annualRate` 0.05 = +5%/yr.
        case progressing(annualRate: Double)
        /// The best working set (by estimated max) in the recent window.
        case bestSet(weightKg: Double, reps: Int)
    }

    let exerciseId: String
    let exerciseName: String
    let kind: Kind
    /// Best estimated max per session, oldest first (kg). Only for
    /// `.progressing`, where it draws the trend line.
    let series: [Double]

    var latestKg: Double { series.last ?? 0 }

    /// Observations are keyed by plan slot (`plannedExerciseId`, else
    /// session day + exercise), so a lift's heavy day and volume day are
    /// never fitted as one series: Epley disagrees with itself across rep
    /// ranges and the mix would manufacture a trend.
    static func best(
        from sessions: [WorkoutSession],
        recentSince: Date,
        trendSince: Date
    ) -> ProgressHighlight? {
        struct Point { let date: Date; let e1RM: Double; let weightKg: Double; let reps: Int }
        var perSlot: [String: [Point]] = [:]
        var lifts: [String: (id: String, name: String)] = [:]
        // Rough days were light on purpose; never a strength reading.
        for session in sessions where session.status == .completed && !session.isReadinessAdjusted {
            for log in session.exerciseLogs {
                let best = log.sets
                    .filter { $0.setType == .working && $0.completedAt != nil && $0.weightKg > 0 && $0.reps > 0 }
                    .max { $0.estimated1RM < $1.estimated1RM }
                guard let best else { continue }
                let key = log.plannedExerciseId ?? "\(session.workoutTemplateId ?? "-")|\(log.exerciseId)"
                perSlot[key, default: []].append(
                    Point(date: session.startedAt, e1RM: best.estimated1RM, weightKg: best.weightKg, reps: best.reps)
                )
                lifts[key] = (log.exerciseId, log.exerciseName)
            }
        }

        // A confident trend, the strongest one.
        var bestTrend: (key: String, rate: Double, series: [Double])?
        for (key, points) in perSlot {
            let window = points.filter { $0.date >= trendSince }.sorted { $0.date < $1.date }
            guard let fit = StrengthTrend.fit(dates: window.map(\.date), e1RMs: window.map(\.e1RM)),
                  fit.verdict == .progressing else { continue }
            if bestTrend == nil || fit.annualRate > bestTrend!.rate
                || (fit.annualRate == bestTrend!.rate && key < bestTrend!.key) {
                bestTrend = (key, fit.annualRate, window.map(\.e1RM))
            }
        }
        if let bestTrend, let lift = lifts[bestTrend.key] {
            return ProgressHighlight(
                exerciseId: lift.id, exerciseName: lift.name,
                kind: .progressing(annualRate: bestTrend.rate), series: bestTrend.series
            )
        }

        // Otherwise the best set lately: the heaviest estimated max.
        var top: (key: String, point: Point)?
        for (key, points) in perSlot {
            for point in points where point.date >= recentSince {
                if top == nil || point.e1RM > top!.point.e1RM
                    || (point.e1RM == top!.point.e1RM && key < top!.key) {
                    top = (key, point)
                }
            }
        }
        guard let top, let lift = lifts[top.key] else { return nil }
        return ProgressHighlight(
            exerciseId: lift.id, exerciseName: lift.name,
            kind: .bestSet(weightKg: top.point.weightKg, reps: top.point.reps), series: []
        )
    }
}
