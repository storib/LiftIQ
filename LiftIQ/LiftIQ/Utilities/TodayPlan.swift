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
        case weeklyCheckIn
        /// Today's progression change, the default.
        case progressionChange(PlanSlotSuggestion)
        /// Deload week, when nothing above applies.
        case deload
        case none
    }

    /// Priority: block review, program refresh, coach suggestion (a stalled
    /// lift), weekly check-in, today's progression change, deload note.
    static func coachSlot(
        hasBlockReview: Bool,
        hasProgramRefresh: Bool,
        hasCoachSuggestion: Bool,
        weeklyCheckInVisible: Bool,
        todaysChange: PlanSlotSuggestion?,
        isDeloadWeek: Bool
    ) -> CoachSlot {
        if hasBlockReview { return .blockReview }
        if hasProgramRefresh { return .programRefresh }
        if hasCoachSuggestion { return .coachSuggestion }
        if weeklyCheckInVisible { return .weeklyCheckIn }
        if let todaysChange { return .progressionChange(todaysChange) }
        if isDeloadWeek { return .deload }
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

    /// Exercise ids on `dayId` whose weight goes up today, for the "View
    /// exercises" list's up arrows.
    static func increasedExerciseIds(in suggestions: [PlanSlotSuggestion], dayId: String?) -> Set<String> {
        Set(increases(in: suggestions, dayId: dayId).map(\.planned.exerciseId))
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

/// Today's one progress highlight: the lift whose estimated max improved
/// most this block, with its per-session series for a small trend line.
struct ProgressHighlight: Equatable {
    let exerciseId: String
    let exerciseName: String
    /// Best estimated max per session, oldest first (kg).
    let series: [Double]

    var latestKg: Double { series.last ?? 0 }
    var changeKg: Double { (series.last ?? 0) - (series.first ?? 0) }

    /// Needs at least two sessions of a loaded lift since `since`, and a
    /// gain: a flat or falling lift isn't a highlight, and per-session e1RM
    /// noise makes a single-lift drop meaningless (see StrengthTrend).
    static func best(from sessions: [WorkoutSession], since: Date) -> ProgressHighlight? {
        var perLift: [String: [(Date, Double)]] = [:]
        var names: [String: String] = [:]
        for session in sessions where session.status == .completed && session.startedAt >= since {
            for log in session.exerciseLogs {
                let best = log.sets
                    .filter { $0.setType == .working && $0.completedAt != nil && $0.weightKg > 0 && $0.reps > 0 }
                    .map(\.estimated1RM)
                    .max()
                guard let best else { continue }
                perLift[log.exerciseId, default: []].append((session.startedAt, best))
                names[log.exerciseId] = log.exerciseName
            }
        }
        let candidates = perLift.compactMap { id, points -> ProgressHighlight? in
            guard points.count >= 2 else { return nil }
            let series = points.sorted { $0.0 < $1.0 }.map(\.1)
            let highlight = ProgressHighlight(exerciseId: id, exerciseName: names[id] ?? id, series: series)
            return highlight.changeKg > 0 ? highlight : nil
        }
        // Biggest relative gain, ties broken by name for a stable pick.
        return candidates.max {
            let a = $0.changeKg / max($0.series.first ?? 1, 1)
            let b = $1.changeKg / max($1.series.first ?? 1, 1)
            return a == b ? $0.exerciseName > $1.exerciseName : a < b
        }
    }
}
