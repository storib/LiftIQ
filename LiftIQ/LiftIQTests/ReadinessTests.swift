import XCTest
@testable import LiftIQ

/// "Feeling beat up": a deterministic, take-only adjustment, and a session
/// that never feeds progression.
@MainActor
final class ReadinessTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    // MARK: - Fixtures

    private func exercise(_ id: String, equipment: [Equipment] = [.barbell, .bench],
                          pattern: MovementPattern = .horizontalPush, compound: Bool = true) -> Exercise {
        Exercise(id: id, name: id.capitalized, primaryMuscleGroup: .chest, secondaryMuscleGroups: [], equipment: equipment,
                 movementPattern: pattern, difficulty: .intermediate, youtubeVideoId: "", instructions: "", tips: [],
                 alternatives: [], isCompound: compound, tags: [])
    }

    private var context: WorkoutAdapter.Context {
        let catalog = [
            exercise("bench"),
            exercise("db-press", equipment: [.dumbbell, .bench]),
            exercise("cable-fly", equipment: [.cables], pattern: .isolation, compound: false),
            exercise("pushdown", equipment: [.cables], pattern: .isolation, compound: false),
            exercise("lateral-raise", equipment: [.dumbbell], pattern: .isolation, compound: false),
        ]
        return WorkoutAdapter.Context(exercises: Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) }))
    }

    private func planned(_ exerciseId: String, sets: Int, optional: Bool = false,
                         repsMin: Int = 8, repsMax: Int = 12, slotId: String? = nil) -> PlannedExercise {
        PlannedExercise(id: slotId ?? "slot-\(exerciseId)", exerciseId: exerciseId, order: 1, sets: sets,
                        repsMin: repsMin, repsMax: repsMax, rirTarget: nil, rpeTarget: nil, restSeconds: 90,
                        warmUpSets: nil, notes: nil, isOptional: optional)
    }

    private func template(_ slots: [PlannedExercise], id: String = "day-1") -> WorkoutTemplate {
        WorkoutTemplate(id: id, planId: "plan-1", dayNumber: 1, name: "Push", targetMuscleGroups: [.chest],
                        estimatedDurationMinutes: 60,
                        exerciseGroups: slots.map {
                            ExerciseGroup(id: "g-\($0.id)", groupType: .straight, exercises: [$0], restBetweenRoundsSeconds: nil)
                        },
                        notes: nil)
    }

    private var push: WorkoutTemplate {
        template([
            planned("bench", sets: 4),
            planned("db-press", sets: 3),
            planned("cable-fly", sets: 2),
            planned("pushdown", sets: 3),
            planned("lateral-raise", sets: 3, optional: true),
        ])
    }

    private func checkIn(_ sleep: ReadinessAnswer, _ soreness: ReadinessAnswer, _ energy: ReadinessAnswer) -> ReadinessCheckIn {
        ReadinessCheckIn(sleep: sleep, soreness: soreness, energy: energy)
    }

    private func sets(_ workout: WorkoutTemplate) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: WorkoutAdapter.flatSlots(workout).map { ($0.planned.exerciseId, $0.planned.sets) })
    }

    // MARK: - Check-in

    func testLevelCountsRoughAnswersOnly() {
        XCTAssertEqual(checkIn(.good, .ok, .ok).level, .ready)
        XCTAssertEqual(checkIn(.ok, .rough, .good).level, .easier)
        XCTAssertEqual(checkIn(.rough, .rough, .good).level, .rough)
        XCTAssertEqual(checkIn(.rough, .rough, .rough).level, .rough)
    }

    // MARK: - Template

    func testReadyChangesNothing() {
        let result = Readiness.adapt(push, checkIn: checkIn(.ok, .good, .ok), context: context, now: t0)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(result.template, push)
        XCTAssertEqual(result.record.kind, .readiness)
    }

    func testEasierTakesOneSetFromEachExerciseDownToTwo() {
        let result = Readiness.adapt(push, checkIn: checkIn(.rough, .ok, .ok), context: context, now: t0)
        XCTAssertEqual(sets(result.template), [
            "bench": 3, "db-press": 2, "cable-fly": 2, "pushdown": 2, "lateral-raise": 2,
        ])
        XCTAssertTrue(result.changes.allSatisfy { $0.kind == .reducedSets })
        XCTAssertEqual(result.changes.count, 4, "cable fly was already at the floor")
        XCTAssertEqual(result.record.readiness?.level, .easier)
    }

    func testRoughDropsOptionalAndLastIsolationButKeepsTheFirstLift() {
        let result = Readiness.adapt(push, checkIn: checkIn(.rough, .rough, .ok), context: context, now: t0)
        let remaining = WorkoutAdapter.flatSlots(result.template).map(\.planned.exerciseId)
        XCTAssertEqual(remaining, ["bench", "db-press", "cable-fly"])
        let removed = result.changes.filter { $0.kind == .removedExercise }.map(\.exerciseId)
        XCTAssertEqual(Set(removed), ["lateral-raise", "pushdown"])
        XCTAssertEqual(sets(result.template)["bench"], 3)
        XCTAssertTrue(result.isUsable)
    }

    func testRoughNeverEmptiesASingleExerciseDay() {
        let arms = template([planned("cable-fly", sets: 4)])
        let result = Readiness.adapt(arms, checkIn: checkIn(.rough, .rough, .rough), context: context, now: t0)
        XCTAssertEqual(WorkoutAdapter.flatSlots(result.template).map(\.planned.exerciseId), ["cable-fly"])
        XCTAssertEqual(sets(result.template)["cable-fly"], 3)
    }

    // MARK: - Load

    private func suggestion(_ weight: Double, _ reason: ProgressionReason) -> ProgressionSuggestion {
        ProgressionSuggestion(exerciseId: "bench", suggestedWeight: weight, suggestedRepsMin: 8, suggestedRepsMax: 12, reason: reason)
    }

    func testEasyDayHoldsInsteadOfIncreasing() {
        let up = suggestion(102.5, .increase(previousTopKg: 100))
        let adjusted = Readiness.adjusted(up, level: .easier, exercise: context.exercises["bench"], increments: .standard)
        XCTAssertEqual(adjusted.suggestedWeight, 100)
        XCTAssertEqual(adjusted.reason, .easyDay(anchorKg: 100, lighter: false))
    }

    func testEasyDayDoesNotPullBackUpToARecentBest() {
        // After a light week the floor lifts the suggestion to 100; an easy
        // day stays at what was actually done last time.
        let back = suggestion(100, .holdNearTarget(previousTopKg: 80, topReps: [10, 9, 9], repsToGo: 2))
        let adjusted = Readiness.adjusted(back, level: .easier, exercise: nil, increments: .standard)
        XCTAssertEqual(adjusted.suggestedWeight, 80)
    }

    func testRoughDayIsAboutTenPercentLightRoundedDownToThePlateStep() {
        let up = suggestion(102.5, .increase(previousTopKg: 100))
        let adjusted = Readiness.adjusted(up, level: .rough, exercise: context.exercises["bench"], increments: .standard)
        XCTAssertEqual(adjusted.suggestedWeight, 90)
        XCTAssertEqual(adjusted.reason, .easyDay(anchorKg: 100, lighter: true))

        let odd = suggestion(61, .holdNearTarget(previousTopKg: 61, topReps: [10], repsToGo: 2))
        let lighter = Readiness.adjusted(odd, level: .rough, exercise: context.exercises["bench"], increments: .standard)
        XCTAssertEqual(lighter.suggestedWeight, 52.5, "54.9 rounds down to the 2.5 kg step")
    }

    func testStallBackOffIsKeptAndNotStackedOnForAnEasyDay() {
        let stall = suggestion(90, .stall(stuckKg: 100, sessions: 3))
        let adjusted = Readiness.adjusted(stall, level: .easier, exercise: nil, increments: .standard)
        XCTAssertEqual(adjusted.suggestedWeight, 90)
        XCTAssertFalse(adjusted.isStalled)
        let rough = Readiness.adjusted(stall, level: .rough, exercise: nil, increments: .standard)
        XCTAssertEqual(rough.suggestedWeight, 90, "the back-off is the light day; no second 10% on top")
        XCTAssertEqual(rough.reason, .easyDay(anchorKg: 90, lighter: false))
    }

    func testBodyweightHoldsAndReadyDaysAreUntouched() {
        let bw = suggestion(0, .bodyweight(bestReps: 12))
        XCTAssertEqual(Readiness.adjusted(bw, level: .rough, exercise: nil, increments: .standard), bw)
        let hold = ProgressionSuggestion(exerciseId: "plank", suggestedWeight: 0, suggestedRepsMin: 30, suggestedRepsMax: 60,
                                         reason: .hold(bestSeconds: 45, targetSeconds: 60), suggestedHoldSeconds: 60)
        XCTAssertEqual(Readiness.adjusted(hold, level: .rough, exercise: nil, increments: .standard), hold)
        let up = suggestion(102.5, .increase(previousTopKg: 100))
        XCTAssertEqual(Readiness.adjusted(up, level: .ready, exercise: nil, increments: .standard), up)
    }

    // MARK: - History

    private lazy var benchSlot = planned("bench", sets: 3, repsMin: 10, repsMax: 12, slotId: "slot-day-1-bench")
    private lazy var benchDay = template([benchSlot])
    private lazy var plan = WorkoutPlan(
        id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy,
        weekCount: 6, currentWeek: 1, workoutsPerWeek: 2, workouts: [benchDay], deloadWeek: nil,
        isActive: true, createdAt: t0.addingTimeInterval(-86_400 * 120), aiGenerated: true, aiPromptContext: nil
    )

    private func benchSession(daysAgo: Double, weight: Double, reps: [Int], readiness: ReadinessCheckIn? = nil) -> WorkoutSession {
        let at = t0.addingTimeInterval(-86_400 * daysAgo)
        let id = "s-\(daysAgo)"
        var log = ExerciseLog(
            id: "\(id)-log", sessionId: id, exerciseId: "bench", exerciseName: "Bench", order: 1, groupType: .straight,
            sets: reps.enumerated().map { i, r in
                SetLog(id: "\(id)-\(i)", setNumber: i + 1, setType: .working, weightKg: weight, reps: r,
                       rpe: nil, isPersonalRecord: false, completedAt: at)
            },
            notes: nil
        )
        log.plannedExerciseId = benchSlot.id
        var session = WorkoutSession(
            id: id, userId: "u1", planId: "plan-1", workoutTemplateId: "day-1", workoutName: "Push",
            startedAt: at, completedAt: at.addingTimeInterval(3600), status: .completed, exerciseLogs: [log],
            durationSeconds: 3600, notes: nil, mood: nil
        )
        if let readiness {
            session.adaptation = WorkoutAdaptation(kind: .readiness, changes: [], usedAI: false, acceptedAt: at, readiness: readiness)
        }
        return session
    }

    func testEasyDaysAreNeverProgressionInput() {
        let normal = benchSession(daysAgo: 5, weight: 100, reps: [12, 11, 10])
        let easy = benchSession(daysAgo: 1, weight: 90, reps: [8, 7, 6], readiness: checkIn(.rough, .rough, .ok))
        XCTAssertTrue(easy.isReadinessAdjusted)
        let slot = SlotHistory.Slot(exerciseId: "bench", slotId: benchSlot.id, dayId: "day-1")
        let shape = SlotHistory.PlanShape(plan: plan)

        let logs = SlotHistory.recentLogs(for: slot, in: [easy, normal], plan: shape)
        XCTAssertEqual(logs.map(\.sessionId), [normal.id])

        let suggestions = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: [easy, normal], progressionService: ProgressionService(), exercises: [:]
        )
        XCTAssertEqual(suggestions.first?.suggestion.reason, .increase(previousTopKg: 100),
                       "graded on the last normal session, so the easy day isn't a miss")
    }

    func testOnlyEasyDaysInASlotShowAsReferenceNotHistory() {
        let easy = benchSession(daysAgo: 1, weight: 90, reps: [8, 7, 6], readiness: checkIn(.rough, .ok, .ok))
        let lookup = SlotHistory.lookup(
            for: SlotHistory.Slot(exerciseId: "bench", slotId: benchSlot.id, dayId: "day-1"),
            in: [easy], plan: SlotHistory.PlanShape(plan: plan)
        )
        XCTAssertTrue(lookup.logs.isEmpty)
        XCTAssertEqual(lookup.reference?.sessionId, easy.id)
    }

    func testAReadyCheckInIsNotAnEasyDay() {
        let session = benchSession(daysAgo: 1, weight: 100, reps: [12, 12, 12], readiness: checkIn(.ok, .ok, .good))
        XCTAssertFalse(session.isReadinessAdjusted)
        XCTAssertEqual(session.readinessLevel, .ready)
    }

    // MARK: - Stacking

    func testShortOnTimeOnTopOfAnEasyDayKeepsTheCheckIn() {
        let easy = Readiness.adapt(push, checkIn: checkIn(.rough, .rough, .ok), context: context, now: t0)
        XCTAssertTrue(easy.includes(.readiness))
        XCTAssertFalse(easy.includes(.shortOnTime))
        let short = WorkoutAdapter.shortOnTime(easy.template, targetMinutes: 15, context: context, now: t0)
        let stacked = short.stacked(on: easy)

        XCTAssertEqual(stacked.record.kind, .shortOnTime)
        XCTAssertEqual(stacked.record.readiness, easy.record.readiness)
        XCTAssertEqual(stacked.record.targetMinutes, 15)
        XCTAssertEqual(stacked.changes.count, easy.changes.count + short.changes.count)
        XCTAssertEqual(stacked.minutesBefore, easy.minutesBefore)
        XCTAssertEqual(stacked.sourceTemplateId, push.id)
        XCTAssertTrue(stacked.includes(.readiness), "picking readiness again starts over instead of cutting twice")

        var session = benchSession(daysAgo: 0, weight: 100, reps: [10])
        session.adaptation = stacked.record
        XCTAssertEqual(session.readinessLevel, .rough)
        XCTAssertTrue(session.isReadinessAdjusted)
    }

    func testReplacingAStackedAdaptationKeepsTheEasyDay() async {
        let workout = FakeWorkoutService()
        var pushPlan = plan
        pushPlan.workouts = [push]
        workout.plans = [pushPlan]
        workout.activePlan = pushPlan
        let vm = DashboardViewModel(referenceDate: t0)
        await vm.load(workoutService: workout, healthKitService: FakeHealthKitService(), userId: "u1", referenceDate: t0)
        XCTAssertEqual(vm.todayWorkout?.id, push.id)

        // Beat up...
        let first = vm.adaptationBase(for: .readiness, context: context)
        XCTAssertNil(first?.stacksOn)
        let easy = Readiness.adapt(push, checkIn: checkIn(.rough, .rough, .ok), context: context, now: t0)
        vm.acceptAdaptation(easy, stackedOn: first?.stacksOn)

        // ...then 30 min stacks on it...
        let second = vm.adaptationBase(for: .shortOnTime, context: context)
        XCTAssertEqual(second?.template, easy.template)
        let thirty = WorkoutAdapter.shortOnTime(easy.template, targetMinutes: 30, context: context, now: t0)
        vm.acceptAdaptation(thirty, stackedOn: second?.stacksOn)
        XCTAssertEqual(vm.todaysReadinessLevel, .rough)

        // ...and 45 min replaces the 30, not the check-in.
        let third = vm.adaptationBase(for: .shortOnTime, context: context)
        XCTAssertEqual(third?.template, easy.template, "rebuilt from the plan's day with the check-in re-applied")
        let fortyFive = WorkoutAdapter.shortOnTime(third!.template, targetMinutes: 45, context: context, now: t0)
        vm.acceptAdaptation(fortyFive, stackedOn: third?.stacksOn)
        XCTAssertEqual(vm.todaysReadinessLevel, .rough)
        XCTAssertEqual(vm.adaptedWorkout?.record.targetMinutes, 45)

        // Picking readiness again starts over from the plan's day.
        XCTAssertEqual(vm.adaptationBase(for: .readiness, context: context)?.template, push)
    }

    // MARK: - Repeated rough days

    func testThreeRoughDaysInTwoWeeksNudgeOnceUntilTheNextOne() {
        let rough = checkIn(.rough, .ok, .ok)
        let sessions = [1.0, 5, 9].map { benchSession(daysAgo: $0, weight: 90, reps: [10], readiness: rough) }
            + [benchSession(daysAgo: 3, weight: 100, reps: [12])]
        XCTAssertEqual(Readiness.roughDayNudge(sessions: sessions, dismissedAt: nil, now: t0), 3)
        XCTAssertNil(Readiness.roughDayNudge(sessions: Array(sessions.dropFirst()), dismissedAt: nil, now: t0), "two isn't a pattern")
        XCTAssertNil(Readiness.roughDayNudge(sessions: sessions, dismissedAt: t0.addingTimeInterval(-3600), now: t0),
                     "dismissed after the latest rough day")
        let another = sessions + [benchSession(daysAgo: 0, weight: 90, reps: [10], readiness: rough)]
        XCTAssertEqual(Readiness.roughDayNudge(sessions: another, dismissedAt: t0.addingTimeInterval(-3600), now: t0), 4)
        let old = [16.0, 18, 20].map { benchSession(daysAgo: $0, weight: 90, reps: [10], readiness: rough) }
        XCTAssertNil(Readiness.roughDayNudge(sessions: old, dismissedAt: nil, now: t0), "outside two weeks")
    }

    func testRoughDaysSitBelowTheCoachSuggestionAndAboveDeload() {
        XCTAssertEqual(TodayPlan.coachSlot(hasBlockReview: false, hasProgramRefresh: false, hasCoachSuggestion: true,
                                           weeklyCheckInVisible: false, todaysChange: nil, isDeloadWeek: true,
                                           roughDayCount: 3), .coachSuggestion)
        XCTAssertEqual(TodayPlan.coachSlot(hasBlockReview: false, hasProgramRefresh: false, hasCoachSuggestion: false,
                                           weeklyCheckInVisible: true, todaysChange: nil, isDeloadWeek: true,
                                           roughDayCount: 3), .roughDays(3))
    }

    // MARK: - Progress tab

    func testEasyDayRecordsCountAsVolumeButNotStrength() {
        let calendar = Calendar(identifier: .gregorian)
        func record(_ weeksAgo: Int, e1RM: Double, session: String) -> ProgressRecord {
            ProgressRecord(
                id: "\(session)_bench", userId: "u1", exerciseId: "bench",
                date: t0.addingTimeInterval(-Double(weeksAgo) * 7 * 86_400),
                estimated1RM: e1RM, bestSetWeight: e1RM * 0.75, bestSetReps: 10,
                totalVolume: 1000, totalSets: 3, sessionId: session
            )
        }
        let records = (1...6).map { record($0, e1RM: 100, session: "s\($0)") } + [record(0, e1RM: 90, session: "easy")]

        let filtered = ProgressOverview.compute(records: records, easySessionIds: ["easy"], through: t0, calendar: calendar)
        let unfiltered = ProgressOverview.compute(records: records, through: t0, calendar: calendar)

        XCTAssertEqual(filtered.strengthChangePercent ?? 99, 0, accuracy: 0.001, "no dip from the rough day")
        XCTAssertLessThan(unfiltered.strengthChangePercent ?? 0, -5)
        XCTAssertEqual(filtered.weeklyVolume.last?.value, 1000, "the work still counts as volume")
    }

    // MARK: - Workout screen

    func testWorkoutScreenRunsTheEasyDayNumbers() async {
        let workout = FakeWorkoutService()
        workout.plans = [plan]
        workout.slotHistoryFromSessions = true
        workout.recentSessions = [benchSession(daysAgo: 3, weight: 100, reps: [12, 11, 10])]
        // As Today does: the VM runs the adapted template, stamped with it.
        let adapted = Readiness.adapt(benchDay, checkIn: checkIn(.rough, .rough, .good), context: context, now: t0)
        let vm = WorkoutExecutionViewModel(
            template: adapted.template, userId: "u1", planId: "plan-1",
            workoutService: workout, exerciseService: FakeExerciseService(),
            progressService: FakeProgressService(), progressionService: ProgressionService()
        )
        defer { vm.stopTimers() }
        vm.applyPreStartAdaptation(adapted)

        await vm.start(userUnitSystem: .metric)

        let s = vm.suggestion(forLogAt: 0)
        XCTAssertEqual(s?.suggestedWeight, 90)
        XCTAssertEqual(s?.reason, .easyDay(anchorKg: 100, lighter: true))
        XCTAssertEqual(vm.session.exerciseLogs.first?.sets.filter { $0.setType == .working }.count, 2)
    }
}
