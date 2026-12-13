import XCTest
@testable import LiftIQ

/// The workout-complete look ahead: "next time" per lift from today's sets,
/// and the next plan day's preview, both from Today's own suggestion pass.
@MainActor
final class PostWorkoutCoachingTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Fixtures

    private func planned(_ id: String, _ exerciseId: String, sets: Int = 3, repsMin: Int = 8, repsMax: Int = 10) -> PlannedExercise {
        PlannedExercise(
            id: id, exerciseId: exerciseId, order: 1, sets: sets, repsMin: repsMin, repsMax: repsMax,
            rirTarget: nil, rpeTarget: nil, restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: false
        )
    }

    private func day(_ id: String, _ name: String, number: Int, _ exercises: [PlannedExercise]) -> WorkoutTemplate {
        WorkoutTemplate(
            id: id, planId: "plan-1", dayNumber: number, name: name, targetMuscleGroups: [.chest],
            estimatedDurationMinutes: 50,
            exerciseGroups: exercises.map { ExerciseGroup(id: "g-\($0.id)", groupType: .straight, exercises: [$0], restBetweenRoundsSeconds: nil) },
            notes: nil
        )
    }

    private var upper: WorkoutTemplate { day("upper", "Upper", number: 1, [planned("p-bench", "bench"), planned("p-row", "row")]) }
    private var lower: WorkoutTemplate { day("lower", "Lower", number: 2, [planned("p-squat", "squat", repsMin: 5, repsMax: 8), planned("p-curl", "curl")]) }

    private func plan(_ workouts: [WorkoutTemplate], deloadWeek: Int? = nil) -> WorkoutPlan {
        WorkoutPlan(
            id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy, weekCount: 6,
            currentWeek: 1, workoutsPerWeek: 2, workouts: workouts, deloadWeek: deloadWeek,
            isActive: true, createdAt: t0.addingTimeInterval(-86_400 * 30), aiGenerated: true, aiPromptContext: nil
        )
    }

    private func sets(_ kg: Double, _ reps: [Int], done: Bool = true, at date: Date? = nil) -> [SetLog] {
        reps.enumerated().map { i, r in
            SetLog(
                id: UUID().uuidString, setNumber: i + 1, setType: .working,
                weightKg: done ? kg : 0, reps: done ? r : 0, rpe: nil, isPersonalRecord: false,
                completedAt: done ? (date ?? t0) : nil
            )
        }
    }

    private func log(_ exerciseId: String, slot: String?, _ sets: [SetLog], name: String? = nil) -> ExerciseLog {
        ExerciseLog(
            id: UUID().uuidString, sessionId: "s", exerciseId: exerciseId, exerciseName: name ?? exerciseId.capitalized,
            order: 1, groupType: .straight, sets: sets, notes: nil, plannedExerciseId: slot
        )
    }

    private func session(_ id: String, day: String, at date: Date, _ logs: [ExerciseLog]) -> WorkoutSession {
        WorkoutSession(
            id: id, userId: "u1", planId: "plan-1", workoutTemplateId: day, workoutName: day.capitalized,
            startedAt: date, completedAt: date.addingTimeInterval(3600), status: .completed,
            exerciseLogs: logs, durationSeconds: 3600, notes: nil, mood: nil
        )
    }

    private func coaching(
        today: WorkoutSession,
        history: [WorkoutSession] = [],
        plan: WorkoutPlan? = nil
    ) -> PostWorkoutCoaching? {
        let plan = plan ?? self.plan([upper, lower])
        let sessions = history + [today]
        let suggestions = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: sessions, progressionService: ProgressionService(), exercises: [:],
            now: today.completedAt
        )
        return PostWorkoutCoaching.make(
            session: today,
            plan: plan,
            suggestions: suggestions,
            nextDay: DashboardViewModel.nextWorkout(plan: plan, sessions: sessions),
            isDeload: BlockProgress.compute(plan: plan, sessions: sessions).isDeloadWeek(plan.deloadWeek),
            exercises: [:],
            names: ["squat": "Squat", "curl": "Curl", "bench": "Bench", "row": "Row"]
        )
    }

    // MARK: - Next time

    func testTopOfTheRangeGoesUpOneStep() throws {
        let today = session("s1", day: "upper", at: t0, [
            log("bench", slot: "p-bench", sets(60, [10, 10, 10])),
            log("row", slot: "p-row", sets(50, [9, 8, 8])),
        ])
        let c = try XCTUnwrap(coaching(today: today))

        XCTAssertEqual(c.nextTime.map(\.slotId), ["p-bench", "p-row"])
        let bench = c.nextTime[0]
        XCTAssertEqual(bench.target, .weight(kg: 62.5, isUp: true))
        XCTAssertTrue(bench.isOneStepIncrease)
        XCTAssertEqual(bench.detail(unit: .metric), "Top of the range, nice work. It goes up next time.")

        let row = c.nextTime[1]
        XCTAssertEqual(row.target, .weight(kg: 50, isUp: false), "short of the ceiling holds")
        XCTAssertEqual(row.detail(unit: .metric), "Close. Same weight, and 10 on your first set moves it up.")
    }

    func testSkippedAndSwappedLiftsSayNothing() throws {
        let today = session("s1", day: "upper", at: t0, [
            log("bench", slot: "p-bench", sets(60, [10, 10, 10], done: false)),
            // Swapped mid-workout: the slot's exercise is row, this is a different lift.
            log("pendlay", slot: "p-row", sets(50, [10, 10, 10])),
        ])
        XCTAssertNil(coaching(today: today)?.nextTime.first)
    }

    func testTheNumberMatchesWhatTodayWillShow() throws {
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let plan = plan([upper, lower])
        let c = try XCTUnwrap(coaching(today: today, plan: plan))
        let todays = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: [today], progressionService: ProgressionService(), exercises: [:]
        ).first { $0.planned.id == "p-bench" }
        XCTAssertEqual(c.nextTime.first?.suggestion, todays?.suggestion)
    }

    func testThreeMissesAtOneWeightBacksOff() throws {
        let history = (1...2).map { i in
            session("h\(i)", day: "upper", at: t0.addingTimeInterval(Double(-i) * 86_400 * 3), [
                log("bench", slot: "p-bench", sets(100, [6, 6, 5])),
            ])
        }
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(100, [6, 5, 5]))])
        let bench = try XCTUnwrap(coaching(today: today, history: history)?.nextTime.first)
        guard case .stall = bench.suggestion.reason else { return XCTFail("expected a stall, got \(bench.suggestion.reason)") }
        XCTAssertEqual(bench.target, .weight(kg: 90, isUp: false))
        XCTAssertTrue(bench.detail(unit: .metric).hasPrefix("3 tough sessions at 100 kg"))
    }

    func testAnEasyDayGradesNothingAndSaysSo() throws {
        // A readiness easy day isn't progression history, so a row would
        // grade the session before today. The earlier one hit the top.
        let history = [
            session("h1", day: "upper", at: t0.addingTimeInterval(-86_400 * 4), [
                log("bench", slot: "p-bench", sets(60, [10, 10, 10])),
            ]),
        ]
        var today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [8, 7]))])
        today.adaptation = WorkoutAdaptation(
            kind: .readiness, changes: [], usedAI: false, acceptedAt: t0,
            readiness: ReadinessCheckIn(sleep: .rough, soreness: .ok, energy: .good)
        )
        XCTAssertTrue(today.isReadinessAdjusted)
        let c = try XCTUnwrap(coaching(today: today, history: history))
        XCTAssertTrue(c.nextTime.isEmpty)
        XCTAssertTrue(c.todayNotCounted)
        XCTAssertNotNil(c.nextSession, "the preview stays")
    }

    func testDeloadWeekAnnouncesNoIncrease() throws {
        // Two sessions per week: after two more on this plan, week 2 is the deload.
        let history = [
            session("h1", day: "upper", at: t0.addingTimeInterval(-86_400 * 4), [log("bench", slot: "p-bench", sets(57.5, [10, 10, 10]))]),
        ]
        let today = session("s1", day: "lower", at: t0, [log("squat", slot: "p-squat", sets(100, [8, 8, 8]))])
        let c = try XCTUnwrap(coaching(today: today, history: history, plan: plan([upper, lower], deloadWeek: 2)))
        let squat = try XCTUnwrap(c.nextTime.first)
        XCTAssertFalse(squat.isIncrease)
        XCTAssertEqual(squat.target, .weight(kg: 102.5, isUp: false))
        XCTAssertTrue(squat.detail(unit: .metric).contains("Deload week"))
        XCTAssertEqual(c.nextSession?.increaseCount, 0)
    }

    // MARK: - Up next

    func testPreviewIsTheNextDayWithItsStartingWeights() throws {
        let history = [
            session("h1", day: "lower", at: t0.addingTimeInterval(-86_400 * 3), [
                log("squat", slot: "p-squat", sets(100, [8, 8, 8]), name: "Squat"),
                log("curl", slot: "p-curl", sets(15, [9, 8, 8]), name: "Curl"),
            ]),
        ]
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let next = try XCTUnwrap(coaching(today: today, history: history)?.nextSession)

        XCTAssertEqual(next.name, "Lower")
        XCTAssertEqual(next.summaryLine, "50 min · 2 exercises · 6 working sets")
        XCTAssertEqual(next.lifts.map(\.exerciseName), ["Squat", "Curl"])
        XCTAssertEqual(next.lifts[0].weightKg, 102.5)
        XCTAssertTrue(next.lifts[0].isIncrease)
        XCTAssertEqual(next.lifts[0].setsAndReps, "3 × 5-8")
        XCTAssertEqual(next.lifts[1].weightKg, 15)
        XCTAssertFalse(next.lifts[1].isIncrease)
        XCTAssertEqual(next.increaseCount, 1)
    }

    func testALiftBackAfterWeeksAwayHoldsInThePreview() throws {
        // Squat met its range, but seven weeks ago: Today will hold it
        // (`.returning`), so the preview must not arrow or count it.
        let away = t0.addingTimeInterval(-86_400 * 49)
        let history = [
            session("h1", day: "lower", at: away, [
                log("squat", slot: "p-squat", sets(100, [8, 8, 8], at: away), name: "Squat"),
            ]),
        ]
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let next = try XCTUnwrap(coaching(today: today, history: history)?.nextSession)
        let squat = try XCTUnwrap(next.lifts.first)
        guard case .returning = squat.suggestion?.reason else {
            return XCTFail("expected returning, got \(String(describing: squat.suggestion?.reason))")
        }
        XCTAssertEqual(squat.weightKg, 100)
        XCTAssertFalse(squat.isIncrease)
        XCTAssertEqual(next.increaseCount, 0)
    }

    func testARecentBestReturnIsNotAnIncrease() throws {
        // One light week at 80 after 100: the floor brings it back to 100,
        // which is a plain number, not "goes up", here as on Today.
        let history = [
            session("h1", day: "lower", at: t0.addingTimeInterval(-86_400 * 10), [
                log("squat", slot: "p-squat", sets(100, [8, 8, 8]), name: "Squat"),
            ]),
            session("h2", day: "lower", at: t0.addingTimeInterval(-86_400 * 3), [
                log("squat", slot: "p-squat", sets(80, [8, 8, 8]), name: "Squat"),
            ]),
        ]
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let next = try XCTUnwrap(coaching(today: today, history: history)?.nextSession)
        let squat = try XCTUnwrap(next.lifts.first)
        XCTAssertEqual(squat.weightKg, 100)
        XCTAssertFalse(squat.isIncrease)
        XCTAssertEqual(next.increaseCount, 0)
    }

    func testAnUnnamedLiftIsLeftOut() throws {
        let plan = plan([upper, day("lower", "Lower", number: 2, [planned("p-mystery", "mystery"), planned("p-squat", "squat")])])
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let next = try XCTUnwrap(coaching(today: today, plan: plan)?.nextSession)
        XCTAssertEqual(next.lifts.map(\.exerciseName), ["Squat"])
    }

    func testANewSlotHasNoNumber() throws {
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let next = try XCTUnwrap(coaching(today: today)?.nextSession)
        XCTAssertNil(next.lifts[0].weightKg)
        XCTAssertFalse(next.lifts[0].isIncrease)
    }

    func testOneDayPlanHasNoPreview() throws {
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        let c = try XCTUnwrap(coaching(today: today, plan: plan([upper])))
        XCTAssertNil(c.nextSession, "the next session is this day again; next time covers it")
        XCTAssertEqual(c.nextTime.count, 1)
    }

    func testNoPlanNoCoaching() {
        let today = session("s1", day: "upper", at: t0, [log("bench", slot: "p-bench", sets(60, [10, 10, 10]))])
        XCTAssertNil(PostWorkoutCoaching.make(
            session: today, plan: nil, suggestions: [], nextDay: nil, isDeload: false, exercises: [:]
        ))
    }

    // MARK: - Coach line

    func testCoachLineCountsNextDayIncreases() {
        XCTAssertEqual(CoachVoice.nextUp(day: "Lower", increases: 0, seed: "s"), "Lower is next")
        XCTAssertTrue(CoachVoice.nextUp(day: "Lower", increases: 1, seed: "s").contains("one lift"))
        XCTAssertTrue(CoachVoice.nextUp(day: "Lower", increases: 3, seed: "s").contains("**3** lifts"))
    }

    // MARK: - View model

    func testFinishingLoadsCoachingWithThisSessionCounted() async throws {
        let plan = plan([upper, lower])
        let workout = FakeWorkoutService()
        workout.plans = [plan]
        workout.activePlan = plan
        let twoDaysAgo = Date().addingTimeInterval(-86_400 * 2)
        workout.recentSessions = [
            session("h1", day: "lower", at: twoDaysAgo, [
                log("squat", slot: "p-squat", sets(100, [8, 8, 8], at: twoDaysAgo), name: "Squat"),
            ]),
        ]
        let vm = WorkoutExecutionViewModel(
            template: upper, userId: "u1", planId: "plan-1",
            workoutService: workout, exerciseService: FakeExerciseService(),
            progressService: FakeProgressService(), progressionService: ProgressionService()
        )
        defer { vm.stopTimers() }
        await vm.start(userUnitSystem: .metric)
        let benchIndex = try XCTUnwrap(vm.session.exerciseLogs.firstIndex { $0.exerciseId == "bench" })
        for i in vm.session.exerciseLogs[benchIndex].sets.indices where vm.session.exerciseLogs[benchIndex].sets[i].setType == .working {
            vm.session.exerciseLogs[benchIndex].sets[i].weightKg = 60
            vm.session.exerciseLogs[benchIndex].sets[i].reps = 10
            vm.session.exerciseLogs[benchIndex].sets[i].completedAt = Date()
        }

        await vm.finishWorkout()

        let c = try XCTUnwrap(vm.postWorkoutCoaching)
        XCTAssertEqual(c.nextTime.map(\.slotId), ["p-bench"])
        XCTAssertEqual(c.nextTime.first?.target, .weight(kg: 62.5, isUp: true))
        XCTAssertEqual(c.nextSession?.name, "Lower")
        XCTAssertEqual(c.nextSession?.lifts.first?.weightKg, 102.5)
    }
}
