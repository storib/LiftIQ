import XCTest
@testable import LiftIQ

final class ExerciseRotationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var blockStart: Date { now.addingTimeInterval(-86_400 * 42) }

    // MARK: - Fixtures

    private func exercise(
        _ id: String, muscle: MuscleGroup = .chest, equipment: [Equipment] = [.dumbbell, .bench],
        pattern: MovementPattern = .horizontalPush, compound: Bool = true, alternatives: [String] = [],
        mode: TrackingMode? = nil
    ) -> Exercise {
        Exercise(id: id, name: id.capitalized, primaryMuscleGroup: muscle, secondaryMuscleGroups: [],
                 equipment: equipment, movementPattern: pattern, difficulty: .intermediate,
                 youtubeVideoId: "", instructions: "", tips: [], alternatives: alternatives,
                 isCompound: compound, tags: [], trackingMode: mode)
    }

    private var catalog: [String: Exercise] {
        let all = [
            exercise("bench", equipment: [.barbell, .bench]),
            exercise("incline-db"),
            exercise("db-press"),
            exercise("machine-press", equipment: [.machines]),
            exercise("cable-fly", equipment: [.cables], pattern: .isolation, compound: false),
            exercise("db-fly", pattern: .isolation, compound: false),
            exercise("pec-deck", equipment: [.machines], pattern: .isolation, compound: false),
            exercise("pushdown", muscle: .triceps, equipment: [.cables], pattern: .isolation, compound: false),
            exercise("overhead-ext", muscle: .triceps, equipment: [.cables], pattern: .isolation, compound: false),
            exercise("kickback", muscle: .triceps, equipment: [.dumbbell], pattern: .isolation, compound: false),
            exercise("close-grip", muscle: .triceps, equipment: [.barbell, .bench]),
            exercise("plank", muscle: .core, equipment: [.bodyweight], pattern: .core, compound: false, mode: .timeHold),
            exercise("dead-bug", muscle: .core, equipment: [.bodyweight], pattern: .core, compound: false, mode: .repsOnly),
            exercise("side-plank", muscle: .core, equipment: [.bodyweight], pattern: .core, compound: false, mode: .timeHold),
        ]
        return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }

    private let gym: Set<Equipment> = [.barbell, .dumbbell, .bench, .cables, .bodyweight]

    private func planned(_ exerciseId: String, slot: String? = nil, repsMin: Int = 8, repsMax: Int = 12, notes: String? = nil) -> PlannedExercise {
        PlannedExercise(id: slot ?? "slot-\(exerciseId)", exerciseId: exerciseId, order: 1, sets: 3,
                        repsMin: repsMin, repsMax: repsMax, rirTarget: nil, rpeTarget: nil, restSeconds: 90,
                        warmUpSets: nil, notes: notes, isOptional: false)
    }

    private func day(_ id: String, _ number: Int, _ slots: [PlannedExercise]) -> WorkoutTemplate {
        WorkoutTemplate(id: id, planId: "plan-1", dayNumber: number, name: "Day \(number)", targetMuscleGroups: [.chest],
                        estimatedDurationMinutes: 60,
                        exerciseGroups: slots.map { ExerciseGroup(id: "g-\($0.id)", groupType: .straight, exercises: [$0], restBetweenRoundsSeconds: nil) },
                        notes: nil)
    }

    private func plan(_ days: [WorkoutTemplate]) -> WorkoutPlan {
        WorkoutPlan(id: "plan-1", userId: "u1", name: "Plan", templateType: .ppl, goal: .hypertrophy,
                    weekCount: 6, currentWeek: 1, workoutsPerWeek: days.count, workouts: days, deloadWeek: nil,
                    isActive: true, createdAt: blockStart, aiGenerated: true, aiPromptContext: nil)
    }

    private var pushDay: WorkoutTemplate {
        day("day-1", 1, [
            planned("bench", repsMin: 5, repsMax: 8),
            planned("incline-db"),
            planned("cable-fly", repsMin: 12, repsMax: 15, notes: "Squeeze at the top"),
            planned("pushdown"),
        ])
    }

    /// Completed sessions of `template`, every slot logged, `count` of them
    /// ending one day before `now`.
    private func sessions(of template: WorkoutTemplate, count: Int) -> [WorkoutSession] {
        (0..<count).map { i in
            let at = now.addingTimeInterval(-86_400 * Double(1 + i * 7))
            let logs = template.exerciseGroups.flatMap(\.exercises).map { slot -> ExerciseLog in
                var log = ExerciseLog(id: "l-\(i)-\(slot.id)", sessionId: "s-\(i)", exerciseId: slot.exerciseId,
                                      exerciseName: slot.exerciseId, order: 1, groupType: .straight,
                                      sets: [SetLog(id: "x-\(i)-\(slot.id)", setNumber: 1, setType: .working, weightKg: 40,
                                                    reps: 10, rpe: nil, isPersonalRecord: false, completedAt: at)],
                                      notes: nil)
                log.plannedExerciseId = slot.id
                return log
            }
            return WorkoutSession(id: "s-\(template.id)-\(i)", userId: "u1", planId: "plan-1", workoutTemplateId: template.id,
                                  workoutName: template.name, startedAt: at, completedAt: at.addingTimeInterval(3600),
                                  status: .completed, exerciseLogs: logs, durationSeconds: 3600, notes: nil, mood: nil)
        }
    }

    private func propose(
        _ plan: WorkoutPlan, variety: TrainingVariety = .balanced, sessions: [WorkoutSession],
        preferences: [String: ExercisePreference] = [:], stalled: Set<String> = [], equipment: Set<Equipment>? = nil
    ) -> ExerciseRotation.Proposal {
        ExerciseRotation.propose(
            plan: plan, variety: variety, equipment: equipment ?? gym, exercises: catalog,
            preferences: preferences, sessions: sessions, stalledSlotIds: stalled,
            freshSince: blockStart, now: now
        )
    }

    // MARK: - How much rotates

    func testConsistentRotatesNothing() {
        let p = plan([pushDay])
        XCTAssertTrue(propose(p, variety: .consistent, sessions: sessions(of: pushDay, count: 6)).swaps.isEmpty)
    }

    func testBalancedRotatesOneAccessoryPerDay() {
        let p = plan([pushDay])
        let swaps = propose(p, sessions: sessions(of: pushDay, count: 6)).swaps
        XCTAssertEqual(swaps.count, 1)
    }

    func testHighVarietyRotatesMostAccessories() {
        // Eligible: incline-db, cable-fly, pushdown → ceil(3 × 2/3) = 2.
        XCTAssertEqual(ExerciseRotation.swapsPerDay(.highVariety, eligible: 3), 2)
        let p = plan([pushDay])
        XCTAssertEqual(propose(p, variety: .highVariety, sessions: sessions(of: pushDay, count: 6)).swaps.count, 2)
    }

    // MARK: - What never rotates

    func testMainLiftNeverRotates() {
        let p = plan([pushDay])
        let swaps = propose(p, variety: .highVariety, sessions: sessions(of: pushDay, count: 6),
                            stalled: ["slot-bench"]).swaps
        XCTAssertFalse(swaps.contains { $0.fromExerciseId == "bench" })
    }

    func testHeavyCompoundIsAnchoredEvenWhenNotFirst() {
        let d = day("day-1", 1, [planned("bench", repsMin: 8, repsMax: 10), planned("db-press", repsMin: 4, repsMax: 6)])
        XCTAssertEqual(ExerciseRotation.anchorSlotIds(in: d, exercises: catalog), ["slot-bench", "slot-db-press"])
    }

    func testLiftNewToItsSlotWaitsItsTurn() {
        // Only two sessions with these lifts: nothing has had a fair run.
        let p = plan([pushDay])
        XCTAssertTrue(propose(p, sessions: sessions(of: pushDay, count: 2)).swaps.isEmpty)
    }

    // MARK: - Which slot and which lift

    func testStalledAccessoryRotatesFirst() {
        let p = plan([pushDay])
        let swaps = propose(p, sessions: sessions(of: pushDay, count: 6), stalled: ["slot-cable-fly"]).swaps
        XCTAssertEqual(swaps.map(\.fromExerciseId), ["cable-fly"])
        XCTAssertTrue(swaps[0].reason.hasPrefix("Holding at the same weight"))
    }

    func testSwapKeepsSlotPrescriptionAndDropsOldNotes() {
        let p = plan([pushDay])
        let proposal = propose(p, sessions: sessions(of: pushDay, count: 6), stalled: ["slot-cable-fly"])
        let rotated = proposal.rotatedPlan()
        let slot = rotated.workouts[0].exerciseGroups.flatMap(\.exercises).first { $0.id == "slot-cable-fly" }
        XCTAssertEqual(slot?.exerciseId, "db-fly") // cables → dumbbell; pec-deck needs machines
        XCTAssertEqual(slot?.repsMin, 12)
        XCTAssertEqual(slot?.repsMax, 15)
        XCTAssertEqual(slot?.sets, 3)
        XCTAssertEqual(slot?.restSeconds, 90)
        XCTAssertNil(slot?.notes)
        // Everything else untouched.
        XCTAssertEqual(rotated.workouts[0].exerciseGroups.flatMap(\.exercises).map(\.exerciseId),
                       ["bench", "incline-db", "db-fly", "pushdown"])
    }

    func testCandidatesRespectGymAvoidedAndPlan() {
        // Triceps: overhead-ext and kickback are fresh; kickback avoided; no cables → only kickback fits the gym.
        let p = plan([pushDay])
        let noCables: Set<Equipment> = [.barbell, .dumbbell, .bench, .bodyweight]
        let withAvoid = propose(p, sessions: sessions(of: pushDay, count: 6),
                                preferences: ["kickback": ExercisePreference(avoided: true)],
                                stalled: ["slot-pushdown"], equipment: noCables).swaps
        XCTAssertFalse(withAvoid.contains { $0.fromExerciseId == "pushdown" })

        let swaps = propose(p, sessions: sessions(of: pushDay, count: 6), stalled: ["slot-pushdown"], equipment: noCables).swaps
        XCTAssertEqual(swaps.first { $0.fromExerciseId == "pushdown" }?.toExerciseId, "kickback")
    }

    func testUsualAlternativeWins() {
        let p = plan([pushDay])
        let swaps = propose(p, sessions: sessions(of: pushDay, count: 6),
                            preferences: ["incline-db": ExercisePreference(usualAlternativeId: "machine-press")],
                            stalled: ["slot-incline-db"], equipment: gym.union([.machines])).swaps
        XCTAssertEqual(swaps.first?.toExerciseId, "machine-press")
        XCTAssertTrue(swaps.first?.reason.contains("your usual swap") ?? false)
    }

    func testLiftDoneThisBlockIsNotFresh() {
        // db-press appears in a session this block (another day), so incline-db can't rotate to it.
        let other = day("day-2", 2, [planned("bench", slot: "slot-bench-2"), planned("db-press")])
        var p = plan([pushDay, other])
        p.workouts[1].exerciseGroups.removeLast() // db-press no longer in the plan, but was done this block
        let history = sessions(of: pushDay, count: 6) + sessions(of: other, count: 1)
        let swaps = propose(p, sessions: history, stalled: ["slot-incline-db"]).swaps
        XCTAssertNotEqual(swaps.first { $0.fromExerciseId == "incline-db" }?.toExerciseId, "db-press")
    }

    func testNeverDuplicatesALiftAcrossDays() {
        let dayTwo = day("day-2", 2, [planned("bench", slot: "slot-bench-2", repsMin: 5, repsMax: 8),
                                      planned("incline-db", slot: "slot-incline-2")])
        let p = plan([pushDay, dayTwo])
        let history = sessions(of: pushDay, count: 6) + sessions(of: dayTwo, count: 6)
        let swaps = propose(p, sessions: history, stalled: ["slot-incline-db", "slot-incline-2"]).swaps
        let picked = swaps.map(\.toExerciseId)
        XCTAssertEqual(Set(picked).count, picked.count)
    }

    func testTrackingModeMustMatch() {
        // A plank's range is seconds: never swap it for a rep-counted movement.
        let coreDay = day("day-1", 1, [planned("bench", repsMin: 5, repsMax: 8),
                                       planned("plank", repsMin: 30, repsMax: 60)])
        let swaps = propose(plan([coreDay]), sessions: sessions(of: coreDay, count: 6)).swaps
        XCTAssertEqual(swaps.first?.toExerciseId, "side-plank")
    }

    // MARK: - History stays with its lift

    func testRotatedLiftStartsWithNoHistoryInTheSlot() {
        let p = plan([pushDay])
        let history = sessions(of: pushDay, count: 6)
        let rotated = propose(p, sessions: history, stalled: ["slot-cable-fly"]).rotatedPlan()
        let slot = SlotHistory.Slot(exerciseId: "db-fly", slotId: "slot-cable-fly", dayId: "day-1")
        XCTAssertTrue(SlotHistory.recentLogs(for: slot, in: history, plan: SlotHistory.PlanShape(plan: rotated)).isEmpty)
        // The main lift keeps all of its history.
        let bench = SlotHistory.Slot(exerciseId: "bench", slotId: "slot-bench", dayId: "day-1")
        XCTAssertEqual(SlotHistory.recentLogs(for: bench, in: history, plan: SlotHistory.PlanShape(plan: rotated)).count, 5)
    }

    func testDeterministic() {
        let p = plan([pushDay])
        let history = sessions(of: pushDay, count: 6)
        XCTAssertEqual(propose(p, variety: .highVariety, sessions: history),
                       propose(p, variety: .highVariety, sessions: history))
    }

    func testRotatedPlanHonoursDeselection() {
        let p = plan([pushDay])
        let proposal = propose(p, variety: .highVariety, sessions: sessions(of: pushDay, count: 6))
        let keep = proposal.swaps[0].slotId
        let rotated = proposal.rotatedPlan(including: [keep])
        let changed = zip(p.workouts[0].exerciseGroups.flatMap(\.exercises), rotated.workouts[0].exerciseGroups.flatMap(\.exercises))
            .filter { pair in pair.0.exerciseId != pair.1.exerciseId }
        XCTAssertEqual(changed.map { pair in pair.0.id }, [keep])
    }

    // MARK: - Review fixes

    func testUsualSwapCannotCrossCompoundness() {
        // A compound usual swap would inherit an isolation slot's 12-15 reps and short rest.
        let p = plan([pushDay])
        let swaps = propose(p, sessions: sessions(of: pushDay, count: 6),
                            preferences: ["pushdown": ExercisePreference(usualAlternativeId: "close-grip")],
                            stalled: ["slot-pushdown"]).swaps
        XCTAssertEqual(swaps.first { $0.fromExerciseId == "pushdown" }?.toExerciseId, "kickback")
    }

    func testRotatingBackDoesNotResumeAtPlusOneIncrement() {
        // Slot ran incline-db, rotated to db-press for a block, now back: the
        // last incline session met the range, but nine weeks ago.
        let last = now.addingTimeInterval(-86_400 * 63)
        var log = ExerciseLog(id: "old", sessionId: "s-old", exerciseId: "incline-db", exerciseName: "Incline-Db",
                              order: 1, groupType: .straight,
                              sets: (0..<3).map { SetLog(id: "o\($0)", setNumber: $0 + 1, setType: .working, weightKg: 30,
                                                         reps: 12, rpe: nil, isPersonalRecord: false, completedAt: last) },
                              notes: nil)
        log.plannedExerciseId = "slot-incline-db"
        let suggestion = ProgressionService().suggest(
            for: planned("incline-db"), previousLogs: [log], exerciseInfo: catalog["incline-db"], now: now
        )
        XCTAssertEqual(suggestion?.suggestedWeight, 30)
        XCTAssertEqual(suggestion?.reason, .returning(previousTopKg: 30, weeksAway: 9))
    }

    // MARK: - Dashboard wiring

    private func profile(variety: TrainingVariety?, setups: [GymSetup]?) -> UserProfile {
        var p = UserProfile(experienceLevel: .intermediate, goals: [.hypertrophy], availableEquipment: Equipment.allCases,
                            trainingDaysPerWeek: 3, sessionDurationMinutes: 60, injuries: [], bodyWeightKg: nil, heightCm: nil,
                            dateOfBirth: nil, unitSystem: .metric)
        p.trainingVariety = variety
        p.gymSetups = setups
        return p
    }

    func testDashboardWiringUsesDefaultGymStallsAndVariety() {
        let p = plan([pushDay])
        let stall = ProgressionSuggestion(exerciseId: "cable-fly", suggestedWeight: 20, suggestedRepsMin: 12,
                                          suggestedRepsMax: 15, reason: .stall(stuckKg: 22, sessions: 3))
        let suggestions = [PlanSlotSuggestion(dayId: "day-1", dayName: "Day 1",
                                              planned: pushDay.exerciseGroups[2].exercises[0], suggestion: stall)]
        // Default setup has no cables; a second setup that does must be ignored.
        let setups = [
            GymSetup(id: "home", name: "Home", equipment: [.dumbbell, .bench, .bodyweight], isDefault: true),
            GymSetup(id: "gym", name: "Gym", equipment: Equipment.allCases, isDefault: false),
        ]
        let proposal = DashboardViewModel.rotationProposal(
            plan: p, profile: profile(variety: nil, setups: setups), exercises: Array(catalog.values),
            sessions: sessions(of: pushDay, count: 6), slotSuggestions: suggestions, now: now
        )
        XCTAssertEqual(proposal.variety, .balanced) // nil = balanced
        XCTAssertEqual(proposal.swaps.map(\.fromExerciseId), ["cable-fly"]) // the stalled slot goes first
        XCTAssertEqual(proposal.swaps.first?.toExerciseId, "db-fly") // pec-deck needs machines

        let consistent = DashboardViewModel.rotationProposal(
            plan: p, profile: profile(variety: .consistent, setups: setups), exercises: Array(catalog.values),
            sessions: sessions(of: pushDay, count: 6), slotSuggestions: suggestions, now: now
        )
        XCTAssertTrue(consistent.swaps.isEmpty)
    }
}
