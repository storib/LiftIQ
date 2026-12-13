import Foundation

/// Why today's workout was adapted, and what changed. Persisted on the
/// session (`WorkoutSession.adaptation`) so the beta can see which
/// adaptations get used and whether they stick. Flat, string-keyed
/// enums — no payload enums — so Firestore encoding stays trivial.
enum WorkoutAdaptationKind: String, Codable, Identifiable {
    case shortOnTime
    case equipmentBusy
    case differentGym
    /// "Feeling beat up": the readiness check-in took work away. Skipped
    /// as progression history (`WorkoutSession.isReadinessAdjusted`).
    case readiness

    var id: String { rawValue }
}

enum WorkoutChangeKind: String, Codable {
    case removedExercise
    case reducedSets
    case swappedExercise
    case restShortened
    case addedExercise
}

struct WorkoutChange: Codable, Hashable, Identifiable {
    var id: String
    var kind: WorkoutChangeKind
    var exerciseId: String
    var exerciseName: String
    var replacementExerciseId: String? = nil
    var replacementName: String? = nil
    /// Sets or rest seconds, depending on `kind`.
    var fromValue: Int? = nil
    var toValue: Int? = nil
    /// Rule-derived, shown to the lifter as the "why".
    var reason: String
}

struct WorkoutAdaptation: Codable, Hashable {
    var kind: WorkoutAdaptationKind
    var targetMinutes: Int? = nil
    var busyExerciseId: String? = nil
    var gymSetupId: String? = nil
    var changes: [WorkoutChange]
    var usedAI: Bool
    var acceptedAt: Date
    /// The check-in behind a `.readiness` adaptation; nil for the others
    /// and for sessions written before readiness existed.
    var readiness: ReadinessCheckIn? = nil
}

/// In-memory result of an adaptation, before the lifter accepts it.
struct AdaptedWorkout: Hashable {
    var template: WorkoutTemplate
    var changes: [WorkoutChange]
    var record: WorkoutAdaptation
    var minutesBefore: Int
    var minutesAfter: Int
    var sourceTemplateId: String
    var planId: String?

    /// An adaptation that leaves nothing to do must not be startable.
    var isUsable: Bool {
        !template.exerciseGroups.flatMap(\.exercises).isEmpty
    }
}
