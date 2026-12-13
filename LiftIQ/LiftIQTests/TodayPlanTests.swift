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
        XCTAssertEqual(pick(suggestion: true, checkIn: true, change: change), .coachSuggestion)
        XCTAssertEqual(pick(checkIn: true, change: change, deload: true), .weeklyCheckIn)
        XCTAssertEqual(pick(change: change, deload: true), .progressionChange(change))
        XCTAssertEqual(pick(deload: true), .deload)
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
        XCTAssertEqual(TodayPlan.increasedExerciseIds(in: suggestions, dayId: "day-2"), ["squat"])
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

    func testHighlightPicksTheBiggestRelativeGainSinceTheBlockStarted() throws {
        let sessions = [
            session(daysAgo: 40, [("bench", "Bench Press", 200, 1)]),      // before the block: ignored
            session(daysAgo: 20, [("bench", "Bench Press", 80, 5), ("curl", "Curl", 20, 10)]),
            session(daysAgo: 10, [("bench", "Bench Press", 85, 5), ("curl", "Curl", 25, 10)]),
        ]
        let highlight = try XCTUnwrap(ProgressHighlight.best(from: sessions, since: t0.addingTimeInterval(-86_400 * 30)))
        // Curl gained 25% against bench's 6%.
        XCTAssertEqual(highlight.exerciseId, "curl")
        XCTAssertEqual(highlight.series.count, 2)
        XCTAssertGreaterThan(highlight.changeKg, 0)
        XCTAssertEqual(highlight.latestKg, Epley.estimated1RM(weight: 25, reps: 10), accuracy: 0.001)
    }

    func testNoHighlightForFlatOrFallingLiftsOrASingleSession() {
        let since = t0.addingTimeInterval(-86_400 * 30)
        XCTAssertNil(ProgressHighlight.best(from: [session(daysAgo: 5, [("bench", "Bench", 80, 5)])], since: since))
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("bench", "Bench", 80, 5)]),
            session(daysAgo: 5, [("bench", "Bench", 75, 5)]),
        ], since: since))
    }

    func testHighlightIgnoresWarmUpsBodyweightAndUnfinishedSessions() {
        let since = t0.addingTimeInterval(-86_400 * 30)
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("bench", "Bench", 40, 8)], setType: .warmUp),
            session(daysAgo: 5, [("bench", "Bench", 60, 8)], setType: .warmUp),
        ], since: since))
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("pullup", "Pull-up", 0, 8)]),
            session(daysAgo: 5, [("pullup", "Pull-up", 0, 12)]),
        ], since: since))
        XCTAssertNil(ProgressHighlight.best(from: [
            session(daysAgo: 10, [("bench", "Bench", 80, 5)]),
            session(daysAgo: 5, [("bench", "Bench", 90, 5)], status: .inProgress),
        ], since: since))
    }
}
