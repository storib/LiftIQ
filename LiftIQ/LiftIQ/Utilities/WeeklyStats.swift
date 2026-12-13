import Foundation

/// Workouts completed and volume lifted in the current Monday-start week.
/// Same rule as `DashboardViewModel.computeStats`: completed sessions that
/// started on or after the week's start. Volume is in kg; convert at the
/// display boundary with `UnitConversionService`.
struct WeeklyStats: Equatable {
    let sessionCount: Int
    let volumeKg: Double

    static func compute(sessions: [WorkoutSession], weekStart: Date) -> WeeklyStats {
        let thisWeek = sessions.filter { $0.status == .completed && $0.startedAt >= weekStart }
        return WeeklyStats(
            sessionCount: thisWeek.count,
            volumeKg: thisWeek.reduce(0) { $0 + $1.totalVolumeKg }
        )
    }

    static func compute(
        sessions: [WorkoutSession],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> WeeklyStats {
        compute(sessions: sessions, weekStart: referenceDate.startOfWeek(using: calendar))
    }
}
