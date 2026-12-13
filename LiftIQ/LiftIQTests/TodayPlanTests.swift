import XCTest
@testable import LiftIQ

final class TodayPlanTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_780_000_000)

    private func slot(_ exerciseId: String, day: String = "day-1", weight: Double = 50,
                      _ reason: ProgressionReason) -> PlanSlotSuggestion {
        PlanSlotSuggestion(
            dayId: day, dayName: "Day \(day)",
            planned: PlannedExercise(
                id: "slot-\(day)-\(exerciseId)", exerciseId: exerciseId, order: 1, sets: 3, repsMin: 8, repsMax: 12,
                rirTarget: nil, rpeTarget: nil, restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: false
            ),
            suggestion: ProgressionSuggestion(exerciseId: exerciseId, suggestedWeight: weight, suggestedRepsMin: 8,
                                              suggestedRepsMax: 12, reason: reason)
        )
    }

    // MARK: Coach slot priority

    func testCoachSlotTakesTheFirstThatApplies() {
        let change = slot("bench", .increase(previousTopKg: 60))
        func pick(review: Bool = false, refresh: Bool = false, suggestion: Bool = false,
                  checkIn: Bool = false, change: PlanSlotSuggestion? = nil, deload: Bool = false) -> TodayPlan.CoachSlot {
            TodayPlan.coachSlot(hasBlockReview: review, hasProgramRefresh: refresh, hasCoachSuggestion: suggestion,
                                weeklyCheckInVisible: checkIn, todaysChange: change, isDeloadWeek: deload)
        }
        XCTAssertEqual(pick(review: true, refresh: true, suggestion: true, checkIn: true, change: change, deload: true), .blockReview)
        XCTAssertEqual(pick(refresh: true, suggestion: true, checkIn: true, change: change), .programRefresh)
        XCTAssertEqual(pick(suggestion: true, checkIn: true, change: change, deload: true), .coachSuggestion)
        // A deload week never announces an increase.
        XCTAssertEqual(pick(checkIn: true, change: change, deload: true), .deload)
        // Today's change beats the check-in, which would otherwise hide it all week.
        XCTAssertEqual(pick(checkIn: true, change: change), .progressionChange(change))
        XCTAssertEqual(pick(checkIn: true), .weeklyCheckIn)
        XCTAssertEqual(pick(), .none)
    }

    // MARK: What changed today

    func testIncreasesAreTodaysDayOnlyAndOnlyIncreases() {
        let suggestions = [
            slot("bench", day: "day-1", weight: 62.5, .increase(previousTopKg: 60)),
            slot("row", day: "day-1", .holdNearTarget(previousTopKg: 50, topReps: [10, 9, 9], repsToGo: 2)),
            slot("squat", day: "day-2", weight: 102.5, .increase(previousTopKg: 100)),
            slot("pullup", day: "day-1", weight: 0, .bodyweight(bestReps: 8)),
        ]
        XCTAssertEqual(TodayPlan.increases(in: suggestions, dayId: "day-1").map(\.planned.exerciseId), ["bench"])
        XCTAssertEqual(TodayPlan.increasedSlotIds(in: suggestions, dayId: "day-2"), ["slot-day-2-squat"])
        XCTAssertTrue(TodayPlan.increases(in: suggestions, dayId: nil).isEmpty)

        // Weights for the exercise list: loaded slots on that day, by slot id.
        let weights = TodayPlan.suggestedWeights(in: suggestions, dayId: "day-1")
        XCTAssertEqual(weights, ["slot-day-1-bench": 62.5, "slot-day-1-row": 50])
    }

    // MARK: Hero line

    func testHeroLineCountsExercisesAndWorkingSets() {
        let a = slot("bench", .increase(previousTopKg: 60)).planned
        var b = slot("row", .increase(previousTopKg: 60)).planned
        b.sets = 4
        let template = WorkoutTemplate(
            id: "day-1", planId: "plan-1", dayNumber: 1, name: "Upper", targetMuscleGroups: [.chest],
            estimatedDurationMinutes: 52,
            exerciseGroups: [ExerciseGroup(id: "g1", groupType: .superset, exercises: [a, b], restBetweenRoundsSeconds: 90)],
            notes: nil
        )
        XCTAssertEqual(TodayPlan.heroLine(template, minutes: 52), "52 min · 2 exercises · 7 working sets")
    }

    func testGreetingFollowsTheHour() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: hour))!
        }
        XCTAssertEqual(TodayPlan.greeting(at: at(7), calendar: calendar), "Good morning")
        XCTAssertEqual(TodayPlan.greeting(at: at(13), calendar: calendar), "Good afternoon")
        XCTAssertEqual(TodayPlan.greeting(at: at(21), calendar: calendar), "Good evening")
        XCTAssertEqual(TodayPlan.greeting(at: at(2), calendar: calendar), "Good evening")
    }

    // MARK: Today uses the lifter's increments

    @MainActor
    func testTodaysSuggestionUsesTheLiftersIncrementsLikeTheWorkoutScreen() {
        let planned = slot("bench", .increase(previousTopKg: 60)).planned
        let template = WorkoutTemplate(
            id: "day-1", planId: "plan-1", dayNumber: 1, name: "Upper", targetMuscleGroups: [.chest],
            estimatedDurationMinutes: 52,
            exerciseGroups: [ExerciseGroup(id: "g1", groupType: .straight, exercises: [planned], restBetweenRoundsSeconds: nil)],
            notes: nil
        )
        let plan = WorkoutPlan(
            id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy,
            weekCount: 6, currentWeek: 1, workoutsPerWeek: 1, workouts: [template], deloadWeek: nil,
            isActive: true, createdAt: t0.addingTimeInterval(-86_400 * 60), aiGenerated: true, aiPromptContext: nil
        )
        let last = session(daysAgo: 2, [("bench", "Bench", 60, 12)])
        let micro = WeightIncrements(barbellKg: 1.25, dumbbellKg: 1, machineKg: 2.5)
        let today = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: [last], progressionService: ProgressionService(), exercises: [:], increments: micro
        )
        let workoutScreen = ProgressionService().suggest(
            for: planned, previousLogs: last.exerciseLogs, exerciseInfo: nil, increments: micro
        )
        XCTAssertEqual(today.first?.suggestion.suggestedWeight, 61.25)
        XCTAssertEqual(today.first?.suggestion, workoutScreen)
    }

    // MARK: Progress highlight

    private func session(daysAgo: Double, _ lifts: [(id: String, name: String, kg: Double, reps: Int)],
                         status: SessionStatus = .completed, setType: SetType = .working) -> WorkoutSession {
        let at = t0.addingTimeInterval(-86_400 * daysAgo)
        let id = "s-\(daysAgo)"
        let logs = lifts.enumerated().map { i, lift in
            ExerciseLog(
                id: "\(id)-\(i)", sessionId: id, exerciseId: lift.id, exerciseName: lift.name,
                order: i, groupType: .straight,
                sets: [SetLog(id: "\(id)-\(i)-0", setNumber: 1, setType: setType, weightKg: lift.kg, reps: lift.reps,
                              rpe: nil, isPersonalRecord: false, completedAt: at)],
                notes: nil
            )
        }
        return WorkoutSession(
            id: id, userId: "u1", planId: "plan-1", workoutTemplateId: "day-1", workoutName: "Day",
            startedAt: at, completedAt: at.addingTimeInterval(3600), status: status, exerciseLogs: logs,
            durationSeconds: 3600, notes: nil, mood: nil
        )
    }

    func testNoConfidentTrendShowsTheBestSetLately() throws {
        // Two sessions with a gain: the old version called this progress.
        // Without a confident long-window trend it's a fact, the best set.
        let sessions = [
            session(daysAgo: 40, [("bench", "Bench Press", 120, 3)]),      // outside the window
            session(daysAgo: 20, [("bench", "Bench Press", 80, 5), ("curl", "Curl", 20, 10)]),
            session(daysAgo: 10, [("bench", "Bench Press", 85, 5), ("curl", "Curl", 25, 10)]),
        ]
        let highlight = try XCTUnwrap(ProgressHighlight.best(
            from: sessions, recentSince: t0.addingTimeInterval(-86_400 * 30), trendSince: t0.addingTimeInterval(-86_400 * 182)
        ))
        XCTAssertEqual(highlight.exerciseId, "bench")
        XCTAssertEqual(highlight.kind, .bestSet(weightKg: 85, reps: 5))
    }

    func testASteadyLongTrendIsShownAsProgress() throws {
        // 12 sessions over ~16 weeks, +1 kg each: a trend StrengthTrend backs.
        let sessions = (0..<12).map { i in
            session(daysAgo: Double(112 - i * 10), [("squat", "Squat", 100 + Double(i * 3), 5)])
        }
        let highlight = try XCTUnwrap(ProgressHighlight.best(
            from: sessions, recentSince: t0.addingTimeInterval(-86_400 * 42), trendSince: t0.addingTimeInterval(-86_400 * 182)
        ))
        guard case .progressing(let rate) = highlight.kind else { return XCTFail("expected a trend, got \(highlight.kind)") }
        XCTAssertGreaterThan(rate, 0)
        XCTAssertEqual(highlight.series.count, 12)
    }

    func testFlatButNoisySeriesIsNotProgress() throws {
        let noise: [Double] = [100, 108, 94, 104, 97, 110, 92, 103, 99, 106, 95, 101]
        let sessions = noise.enumerated().map { i, kg in
            session(daysAgo: Double(112 - i * 10), [("squat", "Squat", kg, 5)])
        }
        let highlight = try XCTUnwrap(ProgressHighlight.best(
            from: sessions, recentSince: t0.addingTimeInterval(-86_400 * 42), trendSince: t0.addingTimeInterval(-86_400 * 182)
        ))
        if case .progressing = highlight.kind { XCTFail("noise is not a trend") }
    }

    func testHeavyAndVolumeDaysAreNeverOneSeries() throws {
        // Bench on a volume day (60 x 12) and a heavy day (90 x 4) on
        // alternating sessions, each flat. Pooled, their e1RMs zig-zag;
        // ordered volume-first then heavy-last it would read as a big gain.
        var sessions: [WorkoutSession] = []
        for i in 0..<12 {
            var s = session(daysAgo: Double(112 - i * 9),
                            i.isMultiple(of: 2) ? [("bench", "Bench", 60, 12)] : [("bench", "Bench", 90, 4)])
            s.exerciseLogs[0].plannedExerciseId = i.isMultiple(of: 2) ? "slot-volume" : "slot-heavy"
            sessions.append(s)
        }
        let highlight = try XCTUnwrap(ProgressHighlight.best(
            from: sessions, recentSince: t0.addingTimeInterval(-86_400 * 42), trendSince: t0.addingTimeInterval(-86_400 * 182)
        ))
        if case .progressing = highlight.kind { XCTFail("two flat slots are not a trend") }
    }

    func testBestSetIgnoresWarmUpsBodyweightAndUnfinishedSessions() {
        let recent = t0.addingTimeInterval(-86_400 * 30)
        let trend = t0.addingTimeInterval(-86_400 * 182)
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("bench", "Bench", 40, 8)], setType: .warmUp),
        ], recentSince: recent, trendSince: trend))
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("pullup", "Pull-up", 0, 8)]),
        ], recentSince: recent, trendSince: trend))
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 5, [("bench", "Bench", 90, 5)], status: .inProgress),
        ], recentSince: recent, trendSince: trend))
    }
}
