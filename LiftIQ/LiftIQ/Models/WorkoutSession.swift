import Foundation

struct WorkoutSession: Codable, Identifiable, Hashable {
    var id: String
    var userId: String
    var planId: String?
    var workoutTemplateId: String?
    var workoutName: String
    var startedAt: Date
    var completedAt: Date?
    var status: SessionStatus
    var exerciseLogs: [ExerciseLog]
    var durationSeconds: Int
    var notes: String?
    var mood: Int?
    /// How today's workout was adapted before it started, if it was.
    /// Optional-and-last so existing documents decode unchanged.
    var adaptation: WorkoutAdaptation? = nil
    /// The template this session actually runs when it differs from the
    /// plan's saved day (an adaptation or a one-session AI edit). Resume
    /// rebuilds prescriptions from this instead of the plan, so shortened
    /// rest or swapped slots survive a relaunch.
    var templateOverride: WorkoutTemplate? = nil

    var totalVolumeKg: Double {
        exerciseLogs.reduce(0) { $0 + $1.totalVolume }
    }
}

struct ExerciseLog: Codable, Identifiable, Hashable {
    var id: String
    var sessionId: String
    var exerciseId: String
    var exerciseName: String
    var order: Int
    var groupType: GroupType
    var sets: [SetLog]
    var notes: String?
    /// The `PlannedExercise.id` this log was materialized from, so a resumed
    /// session can realign with its plan without guessing from exercise ids
    /// (a swap rewrites `exerciseId` in place, which is otherwise
    /// indistinguishable from a removal plus a swap of the next slot).
    ///
    /// Nil for sessions written before this field existed, and for logs that
    /// no longer correspond to a plan slot — both fall back to the id-based
    /// alignment in `WorkoutExecutionViewModel.reconcileGroups`. Declared last
    /// with a default so the memberwise init stays source-compatible, and
    /// optional so existing Firestore documents decode unchanged.
    var plannedExerciseId: String? = nil

    var totalVolume: Double {
        sets.filter { $0.setType == .working }.reduce(0) { $0 + $1.weightKg * Double($1.reps) }
    }
}

struct SetLog: Codable, Identifiable, Hashable {
    var id: String
    var setNumber: Int
    var setType: SetType
    var weightKg: Double
    var reps: Int
    var rpe: Double?
    var isPersonalRecord: Bool
    var completedAt: Date?
    /// Ids of the PersonalRecords this set produced, so uncompleting the set
    /// can roll back exactly those records. Optional so documents written
    /// before this field existed keep decoding (decodeIfPresent).
    var personalRecordIds: [String]? = nil
    /// Seconds held, for exercises measured in time rather than reps
    /// (`TrackingMode.tracksTime`). Nil everywhere else, and optional-and-last
    /// so existing documents decode unchanged.
    var durationSeconds: Int? = nil

    var estimated1RM: Double {
        Epley.estimated1RM(weight: weightKg, reps: reps)
    }

    /// Seconds held; 0 when this set isn't a timed one.
    var heldSeconds: Int { durationSeconds ?? 0 }

    /// True once the set carries real work — reps, or a hold time. Weight
    /// alone never completes a set.
    var hasLoggedWork: Bool { reps > 0 || heldSeconds > 0 }
}

// MARK: - Session Factory

extension WorkoutSession {
    /// Builds a fresh in-progress session from a template, one exercise log
    /// per planned exercise in group order, with all sets zeroed. Warm-up
    /// sets (from the plan, or synthesized by WarmUpPlanner for the opening
    /// exercises) precede the working sets; setNumber counts within each set
    /// type so working sets always read 1...N.
    static func create(
        from template: WorkoutTemplate,
        userId: String,
        planId: String?,
        exercises: [String: Exercise] = [:]
    ) -> WorkoutSession {
        var exerciseLogs: [ExerciseLog] = []
        var order = 0
        let warmUpSpecs = WarmUpPlanner.specs(forGroups: template.exerciseGroups, exercises: exercises)

        for group in template.exerciseGroups {
            for planned in group.exercises {
                var sets: [SetLog] = []
                for (warmUpIndex, _) in (warmUpSpecs[planned.exerciseId] ?? []).enumerated() {
                    sets.append(SetLog(
                        id: UUID().uuidString,
                        setNumber: warmUpIndex + 1,
                        setType: .warmUp,
                        weightKg: 0,
                        reps: 0,
                        rpe: nil,
                        isPersonalRecord: false,
                        completedAt: nil
                    ))
                }
                for setNum in 1...planned.sets {
                    sets.append(SetLog(
                        id: UUID().uuidString,
                        setNumber: setNum,
                        setType: .working,
                        weightKg: 0,
                        reps: 0,
                        rpe: nil,
                        isPersonalRecord: false,
                        completedAt: nil
                    ))
                }

                let fallbackName = planned.exerciseId
                    .replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "-", with: " ")
                    .capitalized

                exerciseLogs.append(ExerciseLog(
                    id: UUID().uuidString,
                    sessionId: "",
                    exerciseId: planned.exerciseId,
                    exerciseName: fallbackName,
                    order: order,
                    groupType: group.groupType,
                    sets: sets,
                    notes: nil,
                    plannedExerciseId: planned.id
                ))
                order += 1
            }
        }

        let sessionId = UUID().uuidString
        // Backfill sessionId into exercise logs
        for i in exerciseLogs.indices {
            exerciseLogs[i].sessionId = sessionId
        }

        return WorkoutSession(
            id: sessionId,
            userId: userId,
            planId: planId,
            workoutTemplateId: template.id,
            workoutName: template.name,
            startedAt: Date(),
            completedAt: nil,
            status: .inProgress,
            exerciseLogs: exerciseLogs,
            durationSeconds: 0,
            notes: nil,
            mood: nil
        )
    }
}

// MARK: - Equipment in effect

extension WorkoutSession {
    /// The equipment swaps should stay within: the adaptation's gym when
    /// the session was adapted to another gym, else the profile's default.
    /// Read on start and on resume, so a hotel workout never suggests the
    /// home gym's machines.
    func activeEquipment(in profile: UserProfile?) -> Set<Equipment> {
        guard let profile else { return Set(Equipment.allCases) }
        if let setupId = adaptation?.gymSetupId,
           let setup = profile.effectiveGymSetups.first(where: { $0.id == setupId }) {
            return Set(setup.equipment)
        }
        return Set(profile.effectiveGymSetup.equipment)
    }
}

// MARK: - Forgotten-session helpers

extension WorkoutSession {
    /// When the most recent set was completed, across every exercise.
    var lastCompletedSetAt: Date? {
        exerciseLogs.flatMap(\.sets).compactMap(\.completedAt).max()
    }

    /// The lifter took work away for a rough day. Still a real session
    /// (streaks, blocks, PRs), but `SlotHistory` skips it as progression
    /// input: lighter, shorter work says nothing about what's next.
    /// Read from `adaptation.readiness`, not the kind: a readiness check-in
    /// stays in force when "I have 30 min" is stacked on top of it.
    var isReadinessAdjusted: Bool {
        readinessLevel > .ready
    }

    /// The readiness level this session runs at; `.ready` when unadjusted.
    var readinessLevel: ReadinessLevel {
        adaptation?.readiness?.level ?? .ready
    }

    /// An in-progress session older than the stale threshold — almost
    /// certainly one the lifter forgot to finish.
    func isLikelyForgotten(at now: Date = Date()) -> Bool {
        status == .inProgress && now.timeIntervalSince(startedAt) > Constants.staleSessionThresholdSeconds
    }

    var isLikelyForgotten: Bool { isLikelyForgotten() }

    /// The literal "finish at last set" end: the last completed set, else
    /// start + threshold; never in the future and never at or before the start.
    func repairEndDate(now: Date = Date()) -> Date {
        let candidate = lastCompletedSetAt ?? startedAt.addingTimeInterval(Constants.staleSessionThresholdSeconds)
        let capped = min(candidate, now)
        return capped > startedAt ? capped : startedAt.addingTimeInterval(1)
    }

    /// End date to use when Finish is tapped. A fresh session ends now. A
    /// forgotten session ends at its last set — unless the lifter came back,
    /// resumed, and logged sets recently, in which case now is right again.
    func inferredFinishDate(now: Date = Date()) -> Date {
        guard isLikelyForgotten(at: now) else { return now }
        if let lastSet = lastCompletedSetAt,
           now.timeIntervalSince(lastSet) <= Constants.staleSessionThresholdSeconds {
            return now
        }
        return repairEndDate(now: now)
    }
}
