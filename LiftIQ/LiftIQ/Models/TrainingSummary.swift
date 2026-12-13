import Foundation

/// The training history sent with plan generation and plan-wide edits, so a
/// new block can keep what is working and fix what isn't. Field names and
/// bounds mirror `PerformanceSummarySchema` on the server (`.strict()` — an
/// extra key is a rejected request); weights are in the lifter's display
/// unit, named by `weightUnit`. Built by `TrainingSummaryBuilder`; nothing in
/// it identifies the person. Optionals encode as absent, which the server
/// accepts.
struct TrainingSummary: Encodable, Equatable {
    struct BestSet: Encodable, Equatable {
        let weight: Double
        let reps: Int
    }

    enum Trend: String, Encodable {
        case progressing, declining, unclear, insufficientData
    }

    /// Strength direction per exercise across every day it appears on
    /// (e1RM normalizes across rep ranges).
    struct ExercisePerformance: Encodable, Equatable {
        let exerciseId: String
        let name: String
        let sessions: Int
        /// `StrengthTrend` verdict over the window — gated at ~90%, so
        /// "unclear" is the normal answer and never a plateau.
        let trend: Trend
    }

    /// One exercise on one day of the plan under review, so heavy and
    /// volume days of a lift are separate and the model knows which day's
    /// prescription a signal belongs to.
    struct SlotPerformance: Encodable, Equatable {
        let exerciseId: String
        let dayNumber: Int
        let repsMin: Int
        let repsMax: Int
        let sessions: Int
        /// Best set of the slot's first three sessions; nil under four.
        let earlyBest: BestSet?
        /// Best set of the slot's last three sessions; nil under four.
        let recentBest: BestSet?
        /// Sessions where even the best set at the top weight missed
        /// `repsMin`.
        let missedRepTargetSessions: Int
        let timesSkipped: Int
        let timesSwappedOut: Int
        let usualReplacementId: String?
    }

    struct DayPerformance: Encodable, Equatable {
        let dayNumber: Int
        let name: String
        let plannedMinutes: Int
        let averageActualMinutes: Int
        let sessions: Int
    }

    struct ProgramHistoryEntry: Encodable, Equatable {
        let name: String
        let templateType: String
        /// yyyy-MM-dd
        let startedOn: String
        let exerciseIds: [String]
    }

    let windowWeeks: Int
    let weightUnit: String
    let sessionsCompleted: Int
    let plannedSessionsPerWeek: Int?
    let averageSessionsPerWeek: Double
    let averageDifficulty: Double?
    /// Sessions that carry a difficulty rating.
    let difficultyRatings: Int
    let averageRPE: Double?
    let exercises: [ExercisePerformance]
    let slots: [SlotPerformance]
    let days: [DayPerformance]
    let previousPrograms: [ProgramHistoryEntry]
}

/// What a plan edit changed, computed by the server from a diff of the old
/// and new plan (the counts are facts, not the model's claim), plus the
/// model's one-line reasons. Missing from responses of older servers.
struct PlanChangeReport: Decodable, Equatable {
    enum Kind: String, Decodable {
        case swapped, added, removed, prescriptionChanged, dayAdded, dayRemoved
    }

    struct Change: Decodable, Equatable {
        let kind: Kind
        let dayNumber: Int
        let dayName: String
        let exerciseId: String?
        let previousExerciseId: String?
    }

    let proposedChanges: Int
    let retainedExercises: Int
    let highlights: [String]
    let changes: [Change]

    /// "4 changes proposed · 12 exercises kept"
    var countsLine: String {
        let changes = proposedChanges == 1 ? "1 change proposed" : "\(proposedChanges) changes proposed"
        let kept = retainedExercises == 1 ? "1 exercise kept" : "\(retainedExercises) exercises kept"
        return "\(changes) · \(kept)"
    }
}

/// For a newly generated program: the reasons the lifter's history shaped
/// it, and how much carried over from the previous program (nil when there
/// was none).
struct ProgramReport: Decodable, Equatable {
    let keptFromPrevious: Int?
    let newExercises: Int?
    let highlights: [String]
}
