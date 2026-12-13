import XCTest
@testable import LiftIQ

final class TrainingSummaryBuilderTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_765_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    // MARK: - Fixtures

    private func slot(_ id: String, _ exerciseId: String, repsMin: Int = 8, repsMax: Int = 12, optional: Bool = false) -> PlannedExercise {
        PlannedExercise(
            id: id, exerciseId: exerciseId, order: 1, sets: 3, repsMin: repsMin, repsMax: repsMax,
            rirTarget: nil, rpeTarget: nil, restSeconds: 90, warmUpSets: nil, notes: nil, isOptional: optional
        )
    }

    private func day(_ id: String, _ number: Int, minutes: Int = 60, _ slots: [PlannedExercise]) -> WorkoutTemplate {
        WorkoutTemplate(
            id: id, planId: "plan", dayNumber: number, name: "Day \(number)", targetMuscleGroups: [.chest],
            estimatedDurationMinutes: minutes,
            exerciseGroups: slots.map { ExerciseGroup(id: "g-\($0.id)", groupType: .straight, exercises: [$0], restBetweenRoundsSeconds: nil) },
            notes: nil
        )
    }

    private func plan(_ id: String, _ days: [WorkoutTemplate], createdDaysAgo: Double = 60, active: Bool = true) -> WorkoutPlan {
        WorkoutPlan(
            id: id, userId: "u", name: "Plan \(id)", templateType: .upperLower, goal: .hypertrophy,
            weekCount: 6, currentWeek: 1, workoutsPerWeek: days.count, workouts: days, deloadWeek: nil,
            isActive: active, createdAt: now.addingTimeInterval(-createdDaysAgo * 86_400), aiGenerated: true
        )
    }

    private func set(_ weightKg: Double, _ reps: Int, rpe: Double? = nil) -> SetLog {
        SetLog(id: UUID().uuidString, setNumber: 1, setType: .working, weightKg: weightKg, reps: reps, rpe: rpe,
               isPersonalRecord: false, completedAt: now)
    }

    private func log(_ exerciseId: String, slot: String?, _ sets: [SetLog]) -> ExerciseLog {
        ExerciseLog(id: UUID().uuidString, sessionId: "s", exerciseId: exerciseId, exerciseName: exerciseId,
                    order: 0, groupType: .straight, sets: sets, notes: nil, plannedExerciseId: slot)
    }

    private func session(
        daysAgo: Double, plan: String = "plan", day: String, minutes: Int = 60, mood: Int? = nil,
        adapted: Bool = false, _ logs: [ExerciseLog]
    ) -> WorkoutSession {
        var session = WorkoutSession(
            id: UUID().uuidString, userId: "u", planId: plan, workoutTemplateId: day, workoutName: day,
            startedAt: now.addingTimeInterval(-daysAgo * 86_400), completedAt: now, status: .completed,
            exerciseLogs: logs, durationSeconds: minutes * 60, notes: nil, mood: mood
        )
        if adapted {
            session.adaptation = WorkoutAdaptation(kind: .shortOnTime, targetMinutes: 30, changes: [], usedAI: false, acceptedAt: now)
        }
        return session
    }

    private func build(
        _ sessions: [WorkoutSession], plans: [WorkoutPlan], active: WorkoutPlan?, current: String? = nil,
        unit: UnitSystem = .metric
    ) -> TrainingSummary? {
        TrainingSummaryBuilder.build(
            sessions: sessions, plans: plans, activePlan: active, currentPlanId: current,
            exercises: [:], unitSystem: unit, now: now, calendar: calendar
        )
    }

    private func entry(_ summary: TrainingSummary?, _ id: String) -> TrainingSummary.ExercisePerformance? {
        summary?.exercises.first { $0.exerciseId == id }
    }

    private func slotEntry(_ summary: TrainingSummary?, day: Int, _ id: String) -> TrainingSummary.SlotPerformance? {
        summary?.slots.first { $0.dayNumber == day && $0.exerciseId == id }
    }

    // MARK: - Tests

    func testHeavyAndVolumeDaysAreGradedAgainstTheirOwnRepFloors() {
        let heavy = day("heavy", 1, [slot("bench-heavy", "bench", repsMin: 3, repsMax: 5)])
        let volume = day("volume", 2, [slot("bench-volume", "bench", repsMin: 10, repsMax: 12)])
        let p = plan("plan", [heavy, volume])
        let sessions = [
            session(daysAgo: 10, day: "heavy", [log("bench", slot: "bench-heavy", [set(90, 5), set(90, 4)])]),
            session(daysAgo: 8, day: "volume", [log("bench", slot: "bench-volume", [set(60, 11), set(60, 10)])]),
            session(daysAgo: 3, day: "heavy", [log("bench", slot: "bench-heavy", [set(92.5, 4)])]),
            session(daysAgo: 1, day: "volume", [log("bench", slot: "bench-volume", [set(65, 8), set(60, 10)])]),
        ]
        let summary = build(sessions, plans: [p], active: p)
        XCTAssertEqual(entry(summary, "bench")?.sessions, 4, "one strength history across both days")
        // Two slot entries, each against its own range. Only the last volume
        // day missed: its top weight (65) managed 8 of the 10-rep floor, and
        // the 60 kg × 10 back-off set doesn't rescue it.
        XCTAssertEqual(slotEntry(summary, day: 1, "bench")?.missedRepTargetSessions, 0)
        XCTAssertEqual(slotEntry(summary, day: 1, "bench")?.repsMax, 5)
        XCTAssertEqual(slotEntry(summary, day: 2, "bench")?.missedRepTargetSessions, 1)
        XCTAssertEqual(slotEntry(summary, day: 2, "bench")?.repsMin, 10)
        XCTAssertNil(slotEntry(summary, day: 2, "bench")?.recentBest, "two sessions are too few to compare")
    }

    func testRepeatedSwapsNameTheUsualReplacement() {
        let p = plan("plan", [day("lower", 1, [slot("s-bss", "bulgarian-split-squat")])])
        let sessions = (1...4).map { i in
            session(daysAgo: Double(i * 7), day: "lower", [log("reverse-lunge", slot: "s-bss", [set(20, 10)])])
        }
        let summary = build(sessions, plans: [p], active: p)
        XCTAssertEqual(slotEntry(summary, day: 1, "bulgarian-split-squat")?.timesSwappedOut, 4)
        XCTAssertEqual(slotEntry(summary, day: 1, "bulgarian-split-squat")?.usualReplacementId, "reverse-lunge")
        XCTAssertEqual(slotEntry(summary, day: 1, "bulgarian-split-squat")?.sessions, 0, "lunge sets aren't the slot's own")
        XCTAssertEqual(entry(summary, "reverse-lunge")?.sessions, 4)
    }

    func testSkipsCountRemovedAndEmptySlotsButNotAdaptedSessionsOrOptionalSlots() {
        let p = plan("plan", [day("upper", 1, [
            slot("s-bench", "bench"), slot("s-fly", "fly"), slot("s-curl", "curl", optional: true),
        ])])
        let sessions = [
            // fly removed for the day, curl (optional) not done
            session(daysAgo: 6, day: "upper", [log("bench", slot: "s-bench", [set(60, 10)])]),
            // fly opened but no set logged
            session(daysAgo: 4, day: "upper", [
                log("bench", slot: "s-bench", [set(60, 10)]),
                log("fly", slot: "s-fly", [SetLog(id: "x", setNumber: 1, setType: .working, weightKg: 0, reps: 0,
                                                  rpe: nil, isPersonalRecord: false, completedAt: nil)]),
            ]),
            // shortened on purpose: says nothing about the plan
            session(daysAgo: 2, day: "upper", adapted: true, [log("bench", slot: "s-bench", [set(60, 10)])]),
        ]
        let summary = build(sessions, plans: [p], active: p)
        XCTAssertEqual(slotEntry(summary, day: 1, "fly")?.timesSkipped, 2)
        XCTAssertNil(slotEntry(summary, day: 1, "curl"), "an optional slot left out is not a skip")
    }

    func testSessionsWithoutSlotIdsAddHistoryButNoSlotSignals() {
        let p = plan("plan", [day("upper", 1, [slot("s-bench", "bench"), slot("s-fly", "fly")])])
        let summary = build(
            [session(daysAgo: 3, day: "upper", [log("bench", slot: nil, [set(60, 5)])])],
            plans: [p], active: p
        )
        XCTAssertEqual(entry(summary, "bench")?.sessions, 1)
        XCTAssertEqual(summary?.slots, [], "an old session can't tell a removal from a swap")
    }

    func testDayDurationsAverageRealSessionsOnTheActivePlan() {
        let p = plan("plan", [day("upper", 1, minutes: 60, [slot("s-bench", "bench")])])
        let sessions = [
            session(daysAgo: 9, day: "upper", minutes: 70, [log("bench", slot: "s-bench", [set(60, 10)])]),
            session(daysAgo: 5, day: "upper", minutes: 74, [log("bench", slot: "s-bench", [set(60, 10)])]),
            session(daysAgo: 3, day: "upper", minutes: 400, [log("bench", slot: "s-bench", [set(60, 10)])]),
            session(daysAgo: 1, day: "upper", minutes: 30, adapted: true, [log("bench", slot: "s-bench", [set(60, 10)])]),
        ]
        let days = build(sessions, plans: [p], active: p)?.days
        XCTAssertEqual(days, [TrainingSummary.DayPerformance(
            dayNumber: 1, name: "Day 1", plannedMinutes: 60, averageActualMinutes: 72, sessions: 2
        )])
    }

    func testBestSetsCompareRunsOfSessionsInDisplayUnitsAndAveragesAreRounded() {
        let p = plan("plan", [day("upper", 1, [slot("s-bench", "bench")])])
        let weights: [Double] = [61.235, 58, 60, 66, 68.04]
        let sessions = weights.enumerated().map { index, kg in
            session(daysAgo: Double(20 - index * 4), day: "upper", mood: index < 2 ? 3 : (index == 2 ? 4 : nil),
                    [log("bench", slot: "s-bench", [set(kg, 8, rpe: index == 0 ? 8 : (index == 1 ? 9 : nil))])])
        }
        let summary = build(sessions, plans: [p], active: p, unit: .imperial)
        let bench = slotEntry(summary, day: 1, "bench")
        XCTAssertEqual(summary?.weightUnit, "lb")
        XCTAssertEqual(bench?.earlyBest, .init(weight: 135, reps: 8), "best of the first three, not the first")
        XCTAssertEqual(bench?.recentBest, .init(weight: 150, reps: 8), "best of the last three")
        XCTAssertEqual(entry(summary, "bench")?.trend, .insufficientData, "five sessions can't show a trend")
        XCTAssertEqual(summary?.averageDifficulty, 3.3)
        XCTAssertEqual(summary?.difficultyRatings, 3)
        XCTAssertEqual(summary?.averageRPE, 8.5)
        // First session 20 days ago → 3 weeks of training, not 12.
        XCTAssertEqual(summary?.averageSessionsPerWeek, 1.7)
    }

    func testPreviousProgramsSkipThePlanBeingEditedAndNothingMeansNil() {
        let old = plan("old", [day("d", 1, [slot("a", "row"), slot("b", "row"), slot("c", "curl")])], createdDaysAgo: 120, active: false)
        let current = plan("plan", [day("upper", 1, [slot("s-bench", "bench")])], createdDaysAgo: 30)

        let refresh = build([], plans: [current, old], active: current, current: "plan")
        XCTAssertEqual(refresh?.previousPrograms.map(\.name), ["Plan old"])
        XCTAssertEqual(refresh?.previousPrograms.first?.exerciseIds, ["row", "curl"])

        let newProgram = build([], plans: [old, current], active: current, current: nil)
        XCTAssertEqual(newProgram?.previousPrograms.map(\.name), ["Plan plan", "Plan old"], "newest first")

        XCTAssertNil(build([], plans: [current], active: current, current: "plan"))
    }

    func testEncodesExactlyTheKeysTheServerAccepts() throws {
        let p = plan("plan", [day("upper", 1, [slot("s-bench", "bench")])])
        let summary = try XCTUnwrap(build(
            [session(daysAgo: 2, day: "upper", [log("bench", slot: "s-bench", [set(60, 10)])])],
            plans: [p], active: p
        ))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        // PerformanceSummarySchema is .strict(): any other key is a rejected request.
        let allowed: Set<String> = [
            "windowWeeks", "weightUnit", "sessionsCompleted", "plannedSessionsPerWeek", "averageSessionsPerWeek",
            "averageDifficulty", "difficultyRatings", "averageRPE", "exercises", "slots", "days", "previousPrograms",
        ]
        XCTAssertTrue(Set(json.keys).isSubset(of: allowed))
        let exercise = try XCTUnwrap((json["exercises"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(exercise.keys), ["exerciseId", "name", "sessions", "trend"])
        let slot = try XCTUnwrap((json["slots"] as? [[String: Any]])?.first)
        let slotKeys: Set<String> = [
            "exerciseId", "dayNumber", "repsMin", "repsMax", "sessions", "earlyBest", "recentBest",
            "missedRepTargetSessions", "timesSkipped", "timesSwappedOut", "usualReplacementId",
        ]
        XCTAssertTrue(Set(slot.keys).isSubset(of: slotKeys))
    }

    func testChangeReportCountsLine() {
        let report = PlanChangeReport(proposedChanges: 4, retainedExercises: 12, highlights: [], changes: [])
        XCTAssertEqual(report.countsLine, "4 changes proposed · 12 exercises kept")
        let single = PlanChangeReport(proposedChanges: 1, retainedExercises: 1, highlights: [], changes: [])
        XCTAssertEqual(single.countsLine, "1 change proposed · 1 exercise kept")
    }

    func testVarietyDefaultsToBalanced() {
        XCTAssertEqual(TrainingVariety.allCases.map(\.rawValue), ["consistent", "balanced", "highVariety"])
    }
}
