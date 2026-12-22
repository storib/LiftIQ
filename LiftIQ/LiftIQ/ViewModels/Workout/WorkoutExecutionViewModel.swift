import Foundation
import Observation

/// Text-field backing storage for a single set row. Keyed by SetLog.id in
/// `WorkoutExecutionViewModel.setInputs`, so adding/removing/reordering sets
/// can never desynchronize inputs from their sets.
struct SetInput: Hashable {
    var weight = ""
    var reps = ""
    var rpe = ""
    /// Seconds held, for exercises measured in time (planks). Separate from
    /// `reps` so a hold is never mistaken for a rep count anywhere downstream.
    var duration = ""
}

extension Dictionary where Value == SetInput {
    /// Writable defaulting subscript usable from SwiftUI Bindings.
    /// The stdlib `[key, default:]` subscript takes its default as
    /// `@autoclosure`, which cannot appear in a key path, so
    /// `$viewModel.setInputs[id, default: SetInput()]` does not compile.
    /// This overload takes a plain value and forms a writable key path:
    /// `$viewModel.setInputs[setId: id].weight`.
    subscript(setId key: Key) -> SetInput {
        get { self[key] ?? SetInput() }
        set { self[key] = newValue }
    }
}

@MainActor
@Observable
final class WorkoutExecutionViewModel: Identifiable {
    let id = UUID().uuidString

    // MARK: - Dependencies

    private let workoutService: any WorkoutServicing
    private let exerciseService: any ExerciseServicing
    private let progressService: any ProgressServicing
    let progressionService: ProgressionService
    let userId: String

    // MARK: - Session State

    var session: WorkoutSession
    var exerciseDetails: [String: Exercise] = [:]
    /// Keyed by `historyKey(for:)` (the log's plan slot, else its exercise),
    /// so the same lift in two slots of one session keeps two histories and
    /// two suggestions. Read through `previousLog(for:)` / `suggestion(for:)`.
    var previousLogs: [String: ExerciseLog] = [:]
    var progressionSuggestions: [String: ProgressionSuggestion] = [:]

    // MARK: - Input State (keyed by SetLog.id)

    var setInputs: [String: SetInput] = [:]
    /// Ghost layer: progression/warm-up suggestions rendered behind empty
    /// fields and adopted by ✓, never written into `setInputs` — typed text
    /// always belongs to the user.
    var suggestedSetInputs: [String: SetInput] = [:]

    // MARK: - UI State

    var isLoading = false
    var errorMessage: String?
    var elapsedSeconds: Int = 0
    var unitSystem: UnitSystem = .imperial {
        didSet {
            guard unitSystem != oldValue else { return }
            convertWeightInputs(from: oldValue, to: unitSystem)
            // Loadable weights differ per unit, so a converted suggestion
            // (100 kg = 220.5 lb) isn't one: derive it again.
            weightIncrements = savedIncrements.loadable(in: unitSystem)
            guard !recentLogsBySlot.isEmpty else { return }
            computeSuggestions(recentLogs: recentLogsBySlot)
            computeSuggestedInputs()
        }
    }
    var completedSetIds: Set<String> = []

    // MARK: - Live Activity

    private let liveActivity: (any WorkoutLiveActivitying)?
    private(set) var liveActivityStarted = false

    /// Mirrors the session into the Lock Screen / Dynamic Island. Starts the
    /// activity on the first call (after `start()` has rebuilt template
    /// context, so supersets and ghost weights are right on resume), then
    /// updates. Never ends it — that is finish/abandon's job, because the
    /// screen disappearing (`stopTimers`) must leave the banner up.
    func syncLiveActivity() {
        guard let liveActivity, hasStarted, session.status == .inProgress else { return }
        let state = WorkoutActivityStateBuilder.contentState(
            session: session,
            completedSetIds: completedSetIds,
            groupMap: exerciseGroupMap,
            groups: templateGroups,
            setInputs: setInputs,
            suggestedSetInputs: suggestedSetInputs,
            unitSystem: unitSystem,
            restEndDate: restTimer.isActive ? restTimer.endDate : nil,
            restTotalSeconds: restTimer.isActive ? restTimer.totalSeconds : nil,
            pinnedLogId: activeExerciseLogId,
            preferredSetId: preferredSetId
        )
        if liveActivityStarted {
            liveActivity.update(state)
        } else {
            liveActivity.start(
                attributes: WorkoutActivityAttributes(
                    workoutName: session.workoutName,
                    startedAt: session.startedAt,
                    sessionId: session.id
                ),
                state: state
            )
            liveActivityStarted = true
        }
    }

    private func endLiveActivity() {
        liveActivity?.end()
        liveActivityStarted = false
    }

    // MARK: - Beta signal

    private let betaEvents: any BetaEventLogging
    /// Where this session was started from (dashboard / history / day / resume).
    let startSource: String
    private let isResumed: Bool

    // MARK: - Memory (from the profile, via start)

    /// Loadable steps used by progression and the pill copy.
    private(set) var weightIncrements: WeightIncrements = .standard
    /// The steps as saved, before `loadable(in:)`, so switching units
    /// mid-workout starts from what the lifter chose.
    private var savedIncrements: WeightIncrements = .standard
    /// The history behind `progressionSuggestions`, by `historyKey(for:)`.
    private var recentLogsBySlot: [String: [ExerciseLog]] = [:]
    /// Notes, usual alternatives, avoided flags — read-only here; writes go
    /// through `memory`.
    var exercisePreferences: [String: ExercisePreference] = [:]
    /// The default gym's equipment; swap candidates stay within it.
    private(set) var activeEquipment: Set<Equipment> = Set(Equipment.allCases)
    private let memory: (any MemoryServicing)?

    /// Stamps a pre-start adaptation onto the session: the record for the
    /// beta signal, and the effective template so resume honours it.
    func applyPreStartAdaptation(_ adapted: AdaptedWorkout) {
        session.adaptation = adapted.record
        session.templateOverride = adapted.template
    }

    /// A one-session AI edit made before starting (plan untouched).
    func applyPreStartTemplateOverride(_ template: WorkoutTemplate) {
        session.templateOverride = template
    }

    /// Saves a per-exercise note to the profile and mirrors it locally so
    /// the card updates without a reload.
    func setNote(exerciseId: String, note: String?) async {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        var pref = exercisePreferences[exerciseId] ?? ExercisePreference()
        pref.note = (trimmed ?? "").isEmpty ? nil : trimmed
        exercisePreferences[exerciseId] = pref
        try? await memory?.setNote(trimmed, for: exerciseId)
    }

    func setAvoided(exerciseId: String, avoided: Bool) async {
        var pref = exercisePreferences[exerciseId] ?? ExercisePreference()
        pref.avoided = avoided ? true : nil
        exercisePreferences[exerciseId] = pref
        try? await memory?.setAvoided(avoided, for: exerciseId)
    }

    // MARK: - Rest Timer

    let restTimer = RestTimerController()
    /// "Still working out?" reminder. Cancelled only on finish/abandon —
    /// never in `stopTimers()`, which runs when the screen merely disappears.
    private let sessionReminder = SessionReminderScheduler()

    /// A resumed session the lifter almost certainly forgot to finish; the
    /// screen shows a banner and Finish ends it at the last set.
    var isResumedStale: Bool { session.isLikelyForgotten }

    func scheduleSessionReminderIfNeeded() {
        guard session.status == .inProgress else { return }
        sessionReminder.schedule(for: session)
    }

    // MARK: - PR Tracking

    var newPR: PersonalRecord?
    var sessionPRs: [PersonalRecord] = []

    /// Milestones this session crossed, loaded after completion so the
    /// summary never waits on the network. Empty on any fetch failure.
    var milestones: [Milestone] = []

    /// Next time per lift and the next plan day, for the workout-complete
    /// screen. Loaded after completion like `milestones`; nil without a plan
    /// or on a fetch failure (the screen just leaves the sections out).
    var postWorkoutCoaching: PostWorkoutCoaching?

    // Session-scoped cache of each exercise's existing PRs so completing a
    // set doesn't re-query Firestore on every checkmark tap.
    private var prCache: [String: [PersonalRecord]] = [:]

    // MARK: - Navigation

    var showingSummary = false
    var showingExerciseSwap = false
    var showingAbandonConfirmation = false
    var showingAIModify = false
    var swapTargetExerciseLogIndex: Int?

    /// Template the session was started from (rebuilt on resume). It supplies
    /// the plan-only fields for `workoutForAIModification`; nil when the
    /// originating plan is gone, which hides that entry point.
    private(set) var template: WorkoutTemplate?

    /// The current session projected back into its template shape for the AI
    /// modify request. This keeps one-off swaps and working-set edits made
    /// before opening the sheet from being silently replaced by the original
    /// plan state.
    var workoutForAIModification: WorkoutTemplate? {
        guard var current = template else { return nil }
        var logIndex = 0

        for groupIndex in current.exerciseGroups.indices {
            for exerciseIndex in current.exerciseGroups[groupIndex].exercises.indices {
                guard session.exerciseLogs.indices.contains(logIndex) else { return nil }
                let log = session.exerciseLogs[logIndex]
                current.exerciseGroups[groupIndex].exercises[exerciseIndex].exerciseId = log.exerciseId
                current.exerciseGroups[groupIndex].exercises[exerciseIndex].sets = max(
                    1,
                    log.sets.count { $0.setType == .working }
                )
                logIndex += 1
            }
        }

        current.name = session.workoutName
        return current
    }

    /// Set whenever this session changes the saved plan, and read back by
    /// `planForAIModification` below.
    private var locallyEditedPlan: WorkoutPlan?

    /// The plan this session edits: this session's own copy when it has made
    /// a permanent change, else the saved one. Enables the "Entire plan"
    /// scope in the mid-workout AI modify sheet, and is the base every
    /// permanent edit builds on.
    ///
    /// The in-session copy has to win. `workoutService.plans` only refreshes
    /// once the server acknowledges a write, so a pending removal would
    /// otherwise hand the AI sheet (or a second removal) a plan that still
    /// lists the exercise — and accepting that edit would write it back.
    /// Nil when the originating plan is gone, which hides those entry points.
    var planForAIModification: WorkoutPlan? {
        if let locallyEditedPlan { return locallyEditedPlan }
        guard let planId = session.planId else { return nil }
        return workoutService.plans.first { $0.id == planId }
    }

    // MARK: - Progression history

    /// The latest outside-plan log per `historyKey(for:)`, for slots that
    /// have no history of their own (first session of a new program). Display
    /// only ("last time on your previous program"): never progression input
    /// or a pre-filled weight, since the old program may have run the lift at
    /// a different rep range.
    var referenceLogs: [String: ExerciseLog] = [:]

    /// The key progression state is stored under for one log: its plan slot
    /// (`plannedExerciseId`, which survives a mid-workout swap), else its
    /// exercise. Matches `SlotHistory.Slot.key`. A bench top set and a bench
    /// back-off in one session are two slots, so two keys.
    func historyKey(for log: ExerciseLog) -> String {
        log.plannedExerciseId ?? log.exerciseId
    }

    func previousLog(for log: ExerciseLog) -> ExerciseLog? {
        previousLogs[historyKey(for: log)]
    }

    func suggestion(for log: ExerciseLog) -> ProgressionSuggestion? {
        progressionSuggestions[historyKey(for: log)]
    }

    func referenceLog(for log: ExerciseLog) -> ExerciseLog? {
        referenceLogs[historyKey(for: log)]
    }

    func previousLog(forLogAt index: Int) -> ExerciseLog? {
        session.exerciseLogs.indices.contains(index) ? previousLog(for: session.exerciseLogs[index]) : nil
    }

    func suggestion(forLogAt index: Int) -> ProgressionSuggestion? {
        session.exerciseLogs.indices.contains(index) ? suggestion(for: session.exerciseLogs[index]) : nil
    }

    func referenceLog(forLogAt index: Int) -> ExerciseLog? {
        session.exerciseLogs.indices.contains(index) ? referenceLog(for: session.exerciseLogs[index]) : nil
    }

    /// The previous log per exerciseId (first slot wins), for slot-free
    /// consumers such as swap-candidate ranking.
    private var previousLogsByExerciseId: [String: ExerciseLog] {
        var result: [String: ExerciseLog] = [:]
        for log in session.exerciseLogs where result[log.exerciseId] == nil {
            if let previous = previousLog(for: log) {
                result[log.exerciseId] = previous
            }
        }
        return result
    }

    /// Recent history for `logs`, keyed by `historyKey(for:)`, each slot read
    /// only from its own plan slot (`SlotHistory`). Also refreshes
    /// `referenceLogs` for those slots. The plan comes from the
    /// in-session copy when there is one; a plan that isn't loaded yet is
    /// fetched once. Without a plan every log is slot-free and this is the
    /// plain per-exercise history.
    func slotHistory(for logs: [ExerciseLog]) async throws -> [String: [ExerciseLog]] {
        if planForAIModification == nil, session.planId != nil {
            try? await workoutService.loadPlans(userId: userId)
            if planForAIModification == nil {
                // Degrades to exercise-id history; worth knowing how often.
                betaEvents.log("slot_history_plan_missing")
            }
        }
        let slots = logs.map {
            SlotHistory.Slot(exerciseId: $0.exerciseId, slotId: $0.plannedExerciseId, dayId: session.workoutTemplateId)
        }
        let lookups = try await workoutService.getRecentSlotLogs(
            userId: userId,
            slots: slots,
            plan: SlotHistory.PlanShape(plan: planForAIModification),
            excludingSessionId: session.id,
            limit: 5
        )
        for slot in slots {
            referenceLogs[slot.key] = lookups[slot.key]?.reference
        }
        return lookups.mapValues(\.logs)
    }

    // MARK: - Group Mapping (for superset rest logic)

    var exerciseGroupMap: [Int: Int] = [:]   // exerciseLogIndex -> group index
    var templateGroups: [ExerciseGroup] = []

    // Fallback rest duration when a planned exercise has no restSeconds set.
    // Sourced from the user's profile via start(...).
    var userDefaultRestSeconds: Int = 60

    // A rest duration the user set explicitly in Profile. When present it
    // wins over the plan's per-exercise/per-group rest values ("my setting
    // rules everywhere"); when nil, planned rest applies with the default
    // as fallback.
    var userRestOverride: Int?

    // Optional: when set before presenting, the view scrolls to the matching
    // exercise log on first appear (used for deep-links from program day view).
    var scrollToExerciseLogIndex: Int?

    // MARK: - Timers

    // Derives its displayed value from wall-clock dates so the count survives
    // backgrounding (foreground Timers suspend). Rest is in RestTimerController.
    private var elapsedTimer: Timer?
    private var hasStarted = false

    // MARK: - Init (new session from template)

    init(
        template: WorkoutTemplate,
        userId: String,
        planId: String?,
        workoutService: any WorkoutServicing,
        exerciseService: any ExerciseServicing,
        progressService: any ProgressServicing,
        progressionService: ProgressionService,
        startSource: String = "unknown",
        betaEvents: any BetaEventLogging = NoopBetaEventLogger(),
        liveActivity: (any WorkoutLiveActivitying)? = nil,
        memory: (any MemoryServicing)? = nil
    ) {
        self.workoutService = workoutService
        self.exerciseService = exerciseService
        self.progressService = progressService
        self.progressionService = progressionService
        self.betaEvents = betaEvents
        self.liveActivity = liveActivity
        self.memory = memory
        self.startSource = startSource
        self.isResumed = false
        self.userId = userId
        // The catalog is loaded at launch (ContentView) and served
        // cache-first, so this lookup is normally populated — unloaded
        // exercises must not be given warm-up rows to begin with. `start()`
        // prunes any that slipped through once the catalog is in.
        var catalog: [String: Exercise] = [:]
        for group in template.exerciseGroups {
            for planned in group.exercises where catalog[planned.exerciseId] == nil {
                if let info = exerciseService.getExercise(id: planned.exerciseId) {
                    catalog[planned.exerciseId] = info
                }
            }
        }
        self.exerciseDetails = catalog
        self.session = WorkoutSession.create(
            from: template,
            userId: userId,
            planId: planId,
            exercises: catalog
        )
        self.template = template
        self.templateGroups = template.exerciseGroups
        buildGroupMap(from: template.exerciseGroups)
        initializeInputs()
        restTimer.onStateChange = { [weak self] in self?.syncLiveActivity() }
    }

    // MARK: - Init (resume existing session)

    init(
        existingSession: WorkoutSession,
        workoutService: any WorkoutServicing,
        exerciseService: any ExerciseServicing,
        progressService: any ProgressServicing,
        progressionService: ProgressionService,
        betaEvents: any BetaEventLogging = NoopBetaEventLogger(),
        liveActivity: (any WorkoutLiveActivitying)? = nil,
        memory: (any MemoryServicing)? = nil
    ) {
        self.workoutService = workoutService
        self.exerciseService = exerciseService
        self.progressService = progressService
        self.progressionService = progressionService
        self.betaEvents = betaEvents
        self.liveActivity = liveActivity
        self.memory = memory
        self.startSource = "resume"
        self.isResumed = true
        self.userId = existingSession.userId
        self.session = existingSession
        self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(existingSession.startedAt)))
        initializeInputs()
        // Mark sets that have real data as completed. completedAt is the
        // authoritative marker (bodyweight sets complete at weight 0); the
        // weight/reps fallback covers sets saved before it was stamped.
        for exerciseLog in session.exerciseLogs {
            for setLog in exerciseLog.sets
            where setLog.completedAt != nil || (setLog.weightKg > 0 && setLog.reps > 0) {
                completedSetIds.insert(setLog.id)
            }
        }
        restTimer.onStateChange = { [weak self] in self?.syncLiveActivity() }
    }

    // MARK: - Start

    func start(
        userUnitSystem: UnitSystem,
        userDefaultRestSeconds: Int = 60,
        userRestOverride: Int? = nil,
        weightIncrements: WeightIncrements = .standard,
        exercisePreferences: [String: ExercisePreference] = [:],
        activeEquipment: Set<Equipment> = Set(Equipment.allCases)
    ) async {
        guard !hasStarted else { return }
        hasStarted = true
        isLoading = true
        savedIncrements = weightIncrements
        unitSystem = userUnitSystem
        self.userDefaultRestSeconds = userDefaultRestSeconds
        self.userRestOverride = userRestOverride
        self.weightIncrements = weightIncrements.loadable(in: userUnitSystem)
        self.exercisePreferences = exercisePreferences
        self.activeEquipment = activeEquipment

        do {
            try await exerciseService.loadExercises()

            // Load exercise details from the in-memory catalog.
            let exerciseIds = Set(session.exerciseLogs.map(\.exerciseId))
            for exerciseId in exerciseIds {
                if let exercise = exerciseService.getExercise(id: exerciseId) {
                    exerciseDetails[exerciseId] = exercise
                    // Update exercise name in logs
                    for i in session.exerciseLogs.indices where session.exerciseLogs[i].exerciseId == exerciseId {
                        session.exerciseLogs[i].exerciseName = exercise.name
                    }
                }
            }
            pruneUnloadedWarmUps()

            // Persist after pruning so the stored session never carries
            // warm-up rows the catalog says don't belong.
            try await workoutService.startSession(session)

            // Resumed sessions arrive without template context; rebuild it
            // from the plan so superset rest and progression suggestions work.
            await rebuildTemplateContextIfNeeded()

            // One bounded history fetch serves previous logs and progression
            // input for every exercise (sessions embed their logs, so a
            // per-exercise query would re-download the same documents).
            // History is per plan slot, the same matching Today uses, so a
            // volume day is never graded on the heavy day's sets.
            recentLogsBySlot = (try? await slotHistory(for: session.exerciseLogs)) ?? [:]
            for (key, recent) in recentLogsBySlot {
                if let mostRecent = recent.first {
                    previousLogs[key] = mostRecent
                }
            }

            computeSuggestions(recentLogs: recentLogsBySlot)
            var loggedKeys: Set<String> = []
            for log in session.exerciseLogs {
                let key = historyKey(for: log)
                guard loggedKeys.insert(key).inserted,
                      let suggestion = progressionSuggestions[key] else { continue }
                betaEvents.log("suggestion_pill_shown", [
                    "exerciseId": log.exerciseId,
                    "reason": suggestion.reason.analyticsName,
                ])
            }

            // Ghost suggested weights behind the empty fields (with
            // previous-session fallback)
            computeSuggestedInputs()

            // Start elapsed timer
            startElapsedTimer()

            syncLiveActivity()
            if !isResumed {
                betaEvents.log("session_started", [
                    "source": startSource,
                    "adapted": session.adaptation?.kind.rawValue ?? "none",
                    "usedAI": session.adaptation?.usedAI ?? false,
                    "exercises": session.exerciseLogs.count,
                    "liveActivity": liveActivityStarted,
                ])
            }
        } catch {
            hasStarted = false
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    /// Resume path: `init(existingSession:)` has no template, so the group
    /// map and templateGroups start empty. Look the template back up via the
    /// session's plan. Best effort — when the plan or template is gone the
    /// session simply behaves as straight sets (the pre-existing behavior).
    private func rebuildTemplateContextIfNeeded() async {
        guard templateGroups.isEmpty else { return }
        // A session started from an adapted or one-session-edited day
        // carries that template; the plan's saved day would silently undo
        // the adaptation (rest, sets, swaps) on relaunch.
        var source = session.templateOverride
        if source == nil, let planId = session.planId {
            try? await workoutService.loadPlans(userId: userId)
            source = workoutService.plans
                .first(where: { $0.id == planId })?
                .workouts.first(where: { $0.id == session.workoutTemplateId })
        }
        guard let template = source else { return }
        // Mid-workout removals and swaps are session-scoped and deliberately
        // never written back to the plan, so the saved template can name more
        // exercises than the session holds, or different ones. Realign before
        // mapping, or the group map ends up addressing logs that don't exist.
        let reconciled = Self.reconcileGroups(template.exerciseGroups, with: session.exerciseLogs)
        var resolved = template
        resolved.exerciseGroups = reconciled
        self.template = resolved
        templateGroups = reconciled
        buildGroupMap(from: reconciled)
    }

    /// Realigns a saved template with the exercises a session actually holds,
    /// preserving each survivor's group and prescription.
    ///
    /// Both of the session-scoped mid-workout edits leave the saved plan
    /// alone, so a resumed session can disagree with it in two different ways
    /// that must not be confused: `removeExercise` drops a log (the plan has a
    /// slot with no log), and `swapExercise` rewrites a log's `exerciseId`
    /// in place (the plan has a slot whose log names a different exercise).
    /// Reading a swap as a deletion would cascade — every later slot would
    /// fall out of alignment and be discarded, costing the session its rep
    /// targets, suggestions, and superset grouping.
    ///
    /// Planned slots and logs are walked together in order. Equal ids match.
    /// Otherwise the log decides: if it turns up at a *later* slot, the
    /// current slot was removed and is skipped; if it appears nowhere ahead,
    /// this is a substitution and the slot keeps its sets/reps/rest under the
    /// swapped-in exercise. Slots left over once the logs run out were
    /// removed. Logs left over once the slots run out stay unmapped and
    /// render as straight sets.
    ///
    /// Groups emptied this way are dropped, and a superset that *lost* an
    /// exercise degrades to straight sets — the same shape `removeExercise`
    /// produces live, so a resumed session looks like it did before the app
    /// was backgrounded.
    static func reconcileGroups(
        _ groups: [ExerciseGroup],
        with logs: [ExerciseLog]
    ) -> [ExerciseGroup] {
        alignBySlotIdentity(groups, logs) ?? alignByExerciseId(groups, logs)
    }

    /// Exact realignment via each log's originating `PlannedExercise.id`.
    ///
    /// Slot identity survives both mid-workout edits — a swap rewrites the
    /// log's `exerciseId` but keeps its slot, a removal takes the whole log —
    /// so removals and substitutions never have to be told apart by guesswork.
    /// Exercise ids can't do that: a plan of A, then B+C as a superset, whose
    /// session holds [X, C], is equally "swap A, remove B" and "remove A, swap
    /// B", and the two reconstruct to different groupings.
    ///
    /// Returns nil — falling through to `alignByExerciseId` — when the session
    /// predates the field (no log carries a slot id), when no log's slot id
    /// appears in this plan at all, or when the surviving slots don't line up
    /// positionally with the session's leading logs. That last case matters
    /// because `buildGroupMap` pairs groups to logs by position, so an
    /// alignment that doesn't preserve that ordering must not be used.
    private static func alignBySlotIdentity(
        _ groups: [ExerciseGroup],
        _ logs: [ExerciseLog]
    ) -> [ExerciseGroup]? {
        var logForSlot: [String: ExerciseLog] = [:]
        for log in logs {
            guard let slotId = log.plannedExerciseId, logForSlot[slotId] == nil else { continue }
            logForSlot[slotId] = log
        }
        guard !logForSlot.isEmpty else { return nil }

        var reconciled: [ExerciseGroup] = []
        var matchedLogIds: [String] = []

        for var group in groups {
            let plannedCount = group.exercises.count
            var survivors: [PlannedExercise] = []
            for var planned in group.exercises {
                guard let log = logForSlot[planned.id] else { continue }
                // The slot keeps its sets/reps/rest; a swap only changes which
                // exercise fills it.
                planned.exerciseId = log.exerciseId
                survivors.append(planned)
                matchedLogIds.append(log.id)
            }
            guard !survivors.isEmpty else { continue }
            group.exercises = survivors
            if survivors.count < plannedCount, survivors.count == 1 {
                group.groupType = .straight
            }
            reconciled.append(group)
        }

        // Matching nothing is a failure, not a clean trim to zero: a
        // workout-scope AI edit re-points logs at the modified template's
        // slots while the saved plan keeps its own, so every log can carry a
        // slot id that the plan has never heard of. Without this, the
        // positional check below passes vacuously ([] == the first 0 logs),
        // the session resumes with no groups at all, and the legacy fallback
        // never gets a chance to recover it by exercise id.
        guard !matchedLogIds.isEmpty,
              matchedLogIds == logs.prefix(matchedLogIds.count).map(\.id)
        else { return nil }
        return reconciled
    }

    /// Legacy alignment for sessions written before logs carried their slot
    /// id. Walks slots and logs together, resolving unequal ids by lookahead:
    /// a log found at a later slot means the current slot was removed, a log
    /// found nowhere ahead is a substitution.
    ///
    /// This is a heuristic and cannot be otherwise — ids alone underdetermine
    /// the edit history. Where it guesses wrong the session reconstructs with
    /// coarser grouping (unmapped logs render as straight sets); nothing
    /// traps, and per-exercise history and progression still resolve.
    private static func alignByExerciseId(
        _ groups: [ExerciseGroup],
        _ logs: [ExerciseLog]
    ) -> [ExerciseGroup] {
        let plannedIds = groups.flatMap { $0.exercises.map(\.exerciseId) }
        let logIds = logs.map(\.exerciseId)

        var isKept = [Bool](repeating: false, count: plannedIds.count)
        var substitution: [Int: String] = [:]
        var slot = 0
        var log = 0

        while slot < plannedIds.count, log < logIds.count {
            if plannedIds[slot] == logIds[log] {
                isKept[slot] = true
                slot += 1
                log += 1
            } else if plannedIds[(slot + 1)...].contains(logIds[log]) {
                slot += 1
            } else {
                isKept[slot] = true
                substitution[slot] = logIds[log]
                slot += 1
                log += 1
            }
        }

        var reconciled: [ExerciseGroup] = []
        var flatIndex = 0
        for var group in groups {
            let plannedCount = group.exercises.count
            var survivors: [PlannedExercise] = []
            for var planned in group.exercises {
                if isKept[flatIndex] {
                    if let swapped = substitution[flatIndex] {
                        planned.exerciseId = swapped
                    }
                    survivors.append(planned)
                }
                flatIndex += 1
            }
            guard !survivors.isEmpty else { continue }
            group.exercises = survivors
            if survivors.count < plannedCount, survivors.count == 1 {
                group.groupType = .straight
            }
            reconciled.append(group)
        }
        return reconciled
    }

    // MARK: - Set Completion

    func completeSet(exerciseLogIndex: Int, setIndex: Int) async {
        guard exerciseLogIndex < session.exerciseLogs.count,
              setIndex < session.exerciseLogs[exerciseLogIndex].sets.count else { return }

        let setId = session.exerciseLogs[exerciseLogIndex].sets[setIndex].id
        var input = setInputs[setId] ?? SetInput()

        // Parse inputs, adopting the ghost values when the fields were left
        // empty. Suggestion ghosts (progression weight, warm-up ramp) win
        // over the previous-session ghost — they're what the row displays.
        var weightDisplay = Double(input.weight) ?? 0
        var reps = Int(input.reps) ?? 0
        var heldSeconds = Int(input.duration) ?? 0
        // RPE is opt-in ("Log RPE"); with it off a set never carries one.
        let rpe = logsRPE ? Double(input.rpe) : nil

        let exerciseId = session.exerciseLogs[exerciseLogIndex].exerciseId
        let mode = trackingMode(forExerciseId: exerciseId)
        // A typed weight that differs from the ghost is the lifter overriding
        // the suggestion — the signal the beta most wants to see.
        if weightDisplay > 0,
           let suggested = suggestedSetInputs[setId],
           let ghostWeight = Double(suggested.weight), ghostWeight > 0,
           abs(ghostWeight - weightDisplay) > 0.001,
           session.exerciseLogs[exerciseLogIndex].sets[setIndex].setType == .working {
            betaEvents.log("set_completed_with_ghost_overridden", [
                "exerciseId": exerciseId,
                "suggestedKg": UnitConversionService.convertToKg(ghostWeight, from: unitSystem),
                "enteredKg": UnitConversionService.convertToKg(weightDisplay, from: unitSystem),
                "reason": suggestion(for: session.exerciseLogs[exerciseLogIndex])?.reason.analyticsName ?? "none",
            ])
        }
        if let suggested = suggestedSetInputs[setId] {
            if weightDisplay <= 0, let w = Double(suggested.weight), w > 0 {
                weightDisplay = w
                input.weight = suggested.weight
            }
            if reps <= 0, let r = Int(suggested.reps), r > 0 {
                reps = r
                input.reps = suggested.reps
            }
            if heldSeconds <= 0, let d = Int(suggested.duration), d > 0 {
                heldSeconds = d
                input.duration = suggested.duration
            }
            setInputs[setId] = input
        }
        // Only consult the previous session when something is still missing;
        // for a hold that's the seconds, not the reps.
        let missingPrimary = mode.tracksTime ? heldSeconds <= 0 : reps <= 0
        if weightDisplay <= 0 || missingPrimary,
           let prevSet = previousSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) {
            if weightDisplay <= 0 && prevSet.weightKg > 0 {
                weightDisplay = loadableDisplay(prevSet.weightKg, exerciseId: exerciseId)
                input.weight = weightDisplay.formatted(decimals: 1)
            }
            if reps <= 0 && prevSet.reps > 0 {
                reps = prevSet.reps
                input.reps = "\(prevSet.reps)"
            }
            if heldSeconds <= 0 && prevSet.heldSeconds > 0 {
                heldSeconds = prevSet.heldSeconds
                input.duration = "\(prevSet.heldSeconds)"
            }
            setInputs[setId] = input
        }

        // First-session fallback: with no history to ghost, tapping ✓ adopts
        // the plan's target so a brand-new program still completes in one
        // tap once a weight is chosen. A hold's target is in seconds.
        if mode.tracksTime {
            if heldSeconds <= 0,
               let target = targetHoldSeconds(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) {
                heldSeconds = target
                input.duration = "\(target)"
                setInputs[setId] = input
            }
        } else if reps <= 0, let target = targetReps(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) {
            reps = target
            input.reps = "\(target)"
            setInputs[setId] = input
        }

        // What makes a set complete depends on how the exercise is measured:
        // a hold needs seconds, everything else needs reps, and only
        // externally loaded movements need a weight (bodyweight and band work
        // treat an entered weight as added load).
        heldSeconds = min(heldSeconds, Constants.maxHoldSeconds)
        let hasWork = mode.tracksTime ? heldSeconds > 0 : reps > 0
        guard hasWork && (weightDisplay > 0 || !mode.requiresWeight) else {
            Haptics.error()
            return
        }
        if mode.tracksTime { reps = 0 }

        // Convert to kg for storage
        let weightKg = UnitConversionService.convertToKg(weightDisplay, from: unitSystem)

        // Update the set log
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].weightKg = weightKg
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].reps = reps
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].durationSeconds = mode.tracksTime ? heldSeconds : nil
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].rpe = rpe
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].completedAt = Date()

        let blockOnScreen = activeBlockIndex
        completedSetIds.insert(setId)
        if preferredSetId == setId { preferredSetId = nil }
        let finishedExercise = advanceFocusIfFinished(
            afterCompletingLogIndex: exerciseLogIndex,
            blockOnScreen: blockOnScreen
        )
        coachMessage = feedbackMessage(
            exerciseLogIndex: exerciseLogIndex,
            setIndex: setIndex,
            finishedExercise: finishedExercise
        )

        // Feedback and rest start immediately; PR detection and persistence
        // follow so a slow connection never delays the gym-floor loop.
        Haptics.medium()
        if finishedExercise { Haptics.success() }
        let restInfo = restDuration(forExerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        if restInfo.shouldTrigger {
            restTimer.start(seconds: restInfo.seconds)   // callback syncs the activity
        } else {
            syncLiveActivity()
        }

        // Check for PR against the session-cached records
        let exerciseLog = session.exerciseLogs[exerciseLogIndex]
        let setLog = exerciseLog.sets[setIndex]
        if setLog.setType == .working {
            do {
                let existing = try await existingPRs(for: exerciseLog.exerciseId)
                let prs = try await progressService.checkForPRs(
                    userId: userId,
                    exerciseId: exerciseLog.exerciseId,
                    exerciseName: exerciseLog.exerciseName,
                    setLog: setLog,
                    sessionId: session.id,
                    existingPRs: existing
                )
                if !prs.isEmpty {
                    prCache[exerciseLog.exerciseId, default: []].append(contentsOf: prs)
                    session.exerciseLogs[exerciseLogIndex].sets[setIndex].isPersonalRecord = true
                    session.exerciseLogs[exerciseLogIndex].sets[setIndex].personalRecordIds = prs.map(\.id)
                    sessionPRs.append(contentsOf: prs)
                    newPR = prs.first
                    // The record outranks the routine set feedback.
                    coachMessage = CoachVoice.personalRecord(
                        exercise: exerciseLog.exerciseName,
                        record: WorkoutFocus.loggedDescription(
                            weightKg: setLog.weightKg,
                            reps: setLog.reps,
                            heldSeconds: setLog.heldSeconds,
                            tracksTime: mode.tracksTime,
                            unit: unitSystem
                        ),
                        seed: session.id + setLog.id + "pr"
                    )
                    Haptics.success()
                }
            } catch {
                // PR detection is best-effort; the set itself persists below.
            }
        }

        // Persist session
        session.durationSeconds = elapsedSeconds
        do {
            try await workoutService.updateSession(session)
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
        }
    }

    /// Returns (and lazily fetches) the exercise's pre-session PRs.
    private func existingPRs(for exerciseId: String) async throws -> [PersonalRecord] {
        if let cached = prCache[exerciseId] { return cached }
        let records = try await progressService.getExercisePRs(userId: userId, exerciseId: exerciseId)
        prCache[exerciseId] = records
        return records
    }

    /// Deletes the PR documents a set created and clears every piece of local
    /// PR state that references them. Every path that un-completes, resets, or
    /// removes a completed set must go through here. Works from the ids
    /// persisted on the SetLog — not `sessionPRs` — so it also covers resumed
    /// sessions where the in-memory records were never re-fetched. Deletion is
    /// best effort per record; a failed delete never blocks the edit itself.
    private func rollBackPersonalRecords(exerciseLogIndex: Int, setIndex: Int) async {
        guard exerciseLogIndex < session.exerciseLogs.count,
              setIndex < session.exerciseLogs[exerciseLogIndex].sets.count,
              let recordIds = session.exerciseLogs[exerciseLogIndex].sets[setIndex].personalRecordIds,
              !recordIds.isEmpty else { return }

        for recordId in recordIds {
            try? await progressService.deleteRecord(userId: userId, recordId: recordId)
        }

        let idSet = Set(recordIds)
        let exerciseId = session.exerciseLogs[exerciseLogIndex].exerciseId
        sessionPRs.removeAll { idSet.contains($0.id) }
        prCache[exerciseId]?.removeAll { idSet.contains($0.id) }
        if let currentPR = newPR, idSet.contains(currentPR.id) {
            newPR = nil
        }
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].personalRecordIds = nil
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].isPersonalRecord = false
    }

    func uncompleteSet(exerciseLogIndex: Int, setIndex: Int) async {
        guard exerciseLogIndex < session.exerciseLogs.count,
              setIndex < session.exerciseLogs[exerciseLogIndex].sets.count else { return }

        let setId = session.exerciseLogs[exerciseLogIndex].sets[setIndex].id
        completedSetIds.remove(setId)

        // Roll back exactly the records this set created (identity-based via
        // the ids stamped on the set, so it works on resumed sessions and
        // equal-weight sets can't delete each other's PRs).
        await rollBackPersonalRecords(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)

        session.exerciseLogs[exerciseLogIndex].sets[setIndex].weightKg = 0
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].reps = 0
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].durationSeconds = nil
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].rpe = nil
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].isPersonalRecord = false
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].personalRecordIds = nil
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].completedAt = nil

        setInputs[setId] = SetInput()

        session.durationSeconds = elapsedSeconds
        do {
            try await workoutService.updateSession(session)
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
        }
        syncLiveActivity()
    }

    // MARK: - Set Management

    func addSet(exerciseLogIndex: Int) {
        guard exerciseLogIndex < session.exerciseLogs.count else { return }

        let newSet = SetLog(
            id: UUID().uuidString,
            setNumber: 0, // renumberSets assigns the real number
            setType: .working,
            weightKg: 0,
            reps: 0,
            rpe: nil,
            isPersonalRecord: false,
            completedAt: nil
        )
        session.exerciseLogs[exerciseLogIndex].sets.append(newSet)
        setInputs[newSet.id] = SetInput()
        renumberSets(exerciseLogIndex: exerciseLogIndex)
        syncLiveActivity()
    }

    func removeSet(exerciseLogIndex: Int, setIndex: Int) async {
        guard exerciseLogIndex < session.exerciseLogs.count,
              session.exerciseLogs[exerciseLogIndex].sets.count > 1,
              setIndex < session.exerciseLogs[exerciseLogIndex].sets.count else { return }

        // A removed set's PRs must not outlive it.
        await rollBackPersonalRecords(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)

        let setId = session.exerciseLogs[exerciseLogIndex].sets[setIndex].id
        completedSetIds.remove(setId)
        session.exerciseLogs[exerciseLogIndex].sets.remove(at: setIndex)
        setInputs.removeValue(forKey: setId)

        renumberSets(exerciseLogIndex: exerciseLogIndex)
        syncLiveActivity()
    }

    func updateSetType(exerciseLogIndex: Int, setIndex: Int, newType: SetType) {
        guard exerciseLogIndex < session.exerciseLogs.count,
              setIndex < session.exerciseLogs[exerciseLogIndex].sets.count else { return }
        session.exerciseLogs[exerciseLogIndex].sets[setIndex].setType = newType
        renumberSets(exerciseLogIndex: exerciseLogIndex)
        syncLiveActivity()
    }

    /// The catalog entry for an exercise, falling back to the service in
    /// case the session was built before the catalog finished loading.
    /// `completeSet` depends on this: an unknown exercise would be treated as
    /// externally loaded and refuse a bodyweight set.
    func exerciseInfo(for exerciseId: String) -> Exercise? {
        if let cached = exerciseDetails[exerciseId] { return cached }
        guard let fetched = exerciseService.getExercise(id: exerciseId) else { return nil }
        exerciseDetails[exerciseId] = fetched
        return fetched
    }

    /// How this exercise's sets are measured; `weightAndReps` when the
    /// catalog has nothing to say.
    func trackingMode(forExerciseId exerciseId: String) -> TrackingMode {
        exerciseInfo(for: exerciseId)?.effectiveTrackingMode ?? .weightAndReps
    }

    /// Drops warm-up rows from exercises that carry no external load — a
    /// 50%-of-a-pull-up ramp is meaningless, and plans generated before the
    /// prompt forbade it still prescribe them. Completed rows are left alone:
    /// logged work is never deleted behind the lifter's back.
    private func pruneUnloadedWarmUps() {
        for logIndex in session.exerciseLogs.indices {
            let exerciseId = session.exerciseLogs[logIndex].exerciseId
            guard let info = exerciseInfo(for: exerciseId), !info.allowsWarmUpSets else { continue }
            let doomed = session.exerciseLogs[logIndex].sets.filter {
                $0.setType == .warmUp && $0.completedAt == nil && !completedSetIds.contains($0.id)
            }
            guard !doomed.isEmpty else { continue }
            let doomedIds = Set(doomed.map(\.id))
            session.exerciseLogs[logIndex].sets.removeAll { doomedIds.contains($0.id) }
            for id in doomedIds {
                setInputs.removeValue(forKey: id)
                suggestedSetInputs.removeValue(forKey: id)
                completedSetIds.remove(id)
            }
            renumberSets(exerciseLogIndex: logIndex)
        }
    }

    /// setNumber counts within each set type (warm-ups W1...Wn, working
    /// 1...N) so relabeling or removing a set keeps working sets reading
    /// 1...N in the UI.
    private func renumberSets(exerciseLogIndex: Int) {
        var counts: [SetType: Int] = [:]
        for i in session.exerciseLogs[exerciseLogIndex].sets.indices {
            let type = session.exerciseLogs[exerciseLogIndex].sets[i].setType
            let next = (counts[type] ?? 0) + 1
            counts[type] = next
            session.exerciseLogs[exerciseLogIndex].sets[i].setNumber = next
        }
    }

    // MARK: - Exercise Swap

    /// Ranked alternatives for the swap sheet: memory first, then catalog
    /// similarity, then history. Catalog ranking is synchronous so the sheet
    /// opens instantly; history arrives a moment later and re-ranks.
    var swapCandidates: [WorkoutAdapter.SwapCandidate] = []

    func requestSwap(exerciseLogIndex: Int) {
        swapTargetExerciseLogIndex = exerciseLogIndex
        swapCandidates = computeSwapCandidates(exerciseLogIndex: exerciseLogIndex, lastLogs: previousLogsByExerciseId)
        showingExerciseSwap = true
        let candidateIds = Set(swapCandidates.map(\.id))
        guard !candidateIds.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let recent = (try? await workoutService.getRecentExerciseLogs(
                userId: userId, exerciseIds: candidateIds, excludingSessionId: session.id, limit: 1
            )) ?? [:]
            var lastLogs = previousLogsByExerciseId
            for (id, logs) in recent { if let first = logs.first { lastLogs[id] = first } }
            // Only re-rank if the sheet is still for the same exercise.
            guard swapTargetExerciseLogIndex == exerciseLogIndex else { return }
            swapCandidates = computeSwapCandidates(exerciseLogIndex: exerciseLogIndex, lastLogs: lastLogs)
        }
    }

    private func computeSwapCandidates(exerciseLogIndex: Int, lastLogs: [String: ExerciseLog]) -> [WorkoutAdapter.SwapCandidate] {
        guard exerciseLogIndex < session.exerciseLogs.count,
              let template = workoutForAIModification ?? template else { return [] }
        let catalog = Dictionary(uniqueKeysWithValues: exerciseService.exercises.map { ($0.id, $0) })
        let context = WorkoutAdapter.Context(
            exercises: catalog,
            preferences: exercisePreferences,
            lastLogs: lastLogs,
            userRestOverride: userRestOverride,
            defaultRestSeconds: userDefaultRestSeconds
        )
        return WorkoutAdapter.candidates(
            replacing: session.exerciseLogs[exerciseLogIndex].exerciseId,
            in: template,
            equipment: activeEquipment,
            context: context
        )
    }

    func swapExercise(newExercise: Exercise) async {
        guard let index = swapTargetExerciseLogIndex,
              index < session.exerciseLogs.count else { return }

        let oldExerciseId = session.exerciseLogs[index].exerciseId

        // Swapping resets every set, so any PRs those sets earned must be
        // deleted first (while the log still carries the old exerciseId).
        for setIndex in session.exerciseLogs[index].sets.indices {
            await rollBackPersonalRecords(exerciseLogIndex: index, setIndex: setIndex)
        }

        // Update exercise info
        session.exerciseLogs[index].exerciseId = newExercise.id
        session.exerciseLogs[index].exerciseName = newExercise.name
        exerciseDetails[newExercise.id] = newExercise

        // The swapped-in exercise inherits the plan slot's prescription:
        // rename the slot so planned-exercise lookups (rest seconds, rep
        // targets, first-time guidance, suggestion recompute below) keep
        // working under the new exerciseId.
        if let gi = exerciseGroupMap[index], gi < templateGroups.count,
           let pos = exerciseLogIndices(forGroupIndex: gi).firstIndex(of: index),
           pos < templateGroups[gi].exercises.count {
            templateGroups[gi].exercises[pos].exerciseId = newExercise.id
            template?.exerciseGroups = templateGroups
        }

        // Reset sets and their inputs
        for setIndex in session.exerciseLogs[index].sets.indices {
            let setId = session.exerciseLogs[index].sets[setIndex].id
            completedSetIds.remove(setId)
            session.exerciseLogs[index].sets[setIndex].weightKg = 0
            session.exerciseLogs[index].sets[setIndex].reps = 0
            session.exerciseLogs[index].sets[setIndex].durationSeconds = nil
            session.exerciseLogs[index].sets[setIndex].rpe = nil
            session.exerciseLogs[index].sets[setIndex].isPersonalRecord = false
            session.exerciseLogs[index].sets[setIndex].personalRecordIds = nil
            session.exerciseLogs[index].sets[setIndex].completedAt = nil
            setInputs[setId] = SetInput()
        }
        // Swapping a barbell lift for pull-ups must not leave a 50%/70%
        // ramp behind; all the sets were just reset, so none are completed.
        pruneUnloadedWarmUps()

        // Only this slot's state goes: another slot of the old exercise keeps
        // its own history. A slot-less log's key was the old exerciseId.
        let swappedLog = session.exerciseLogs[index]
        var staleKeys: Set<String> = [historyKey(for: swappedLog)]
        if swappedLog.plannedExerciseId == nil,
           !session.exerciseLogs.contains(where: { historyKey(for: $0) == oldExerciseId }) {
            staleKeys.insert(oldExerciseId)
        }
        for key in staleKeys {
            previousLogs.removeValue(forKey: key)
            progressionSuggestions.removeValue(forKey: key)
            referenceLogs.removeValue(forKey: key)
            recentLogsBySlot.removeValue(forKey: key)
        }
        do {
            // The swapped-in exercise keeps the slot, so its history is
            // what it did in this slot before, else outside the plan.
            let key = historyKey(for: swappedLog)
            let recentBySlot = try await slotHistory(for: [swappedLog])
            let recent = recentBySlot[key] ?? []
            recentLogsBySlot[key] = recent
            if let mostRecent = recent.first {
                previousLogs[key] = mostRecent
            }
            // Recompute the suggestion for just this slot
            if let planned = plannedExercise(for: swappedLog), !recent.isEmpty,
               let suggestion = todaysSuggestion(for: planned, previousLogs: recent, exerciseId: newExercise.id) {
                progressionSuggestions[key] = suggestion
            }
        } catch {}
        // The ghost numbers behind empty fields are keyed by set id, which a
        // swap keeps: rebuild them from the new lift's own history (or none),
        // or the old lift's weight shows — and ✓ on empty fields logs it.
        computeSuggestedInputs()

        // Persist
        do {
            try await workoutService.updateSession(session)
        } catch {
            errorMessage = "Failed to save swap: \(error.localizedDescription)"
        }

        let rank = swapCandidates.firstIndex { $0.id == newExercise.id }
        betaEvents.log("swap_taken", [
            "from": oldExerciseId,
            "to": newExercise.id,
            "wasUsualAlternative": swapCandidates.first { $0.id == newExercise.id }?.isUsualAlternative ?? false,
            "suggestedRank": rank ?? -1,
        ])
        // Remember the choice: next time this is the first suggestion.
        var pref = exercisePreferences[oldExerciseId] ?? ExercisePreference()
        pref.usualAlternativeId = newExercise.id
        exercisePreferences[oldExerciseId] = pref
        await memory?.recordUsualAlternative(for: oldExerciseId, replacement: newExercise.id)
        swapCandidates = []
        swapTargetExerciseLogIndex = nil
        syncLiveActivity()
    }

    // MARK: - Exercise Removal

    /// The in-flight plan write from a `.plan`-scope removal. Firestore
    /// applies the batch to its local cache the moment it is enqueued, but
    /// `WriteBatch.commit()` only *completes* on a server acknowledgement,
    /// which never arrives offline. The save therefore runs alongside
    /// today's removal rather than in front of it — tests await this handle.
    private(set) var planRemovalSaveTask: Task<Void, Never>?

    /// How far a manual removal reaches.
    enum RemovalScope {
        /// Today's session only; the saved plan still prescribes it.
        case session
        /// Today's session *and* the plan day it came from, permanently.
        case plan
    }

    /// Whether this exercise can also be dropped from the saved plan — false
    /// when the session has no plan loaded, the plan day is gone, or it is
    /// the day's only exercise. The card uses it to decide whether to offer
    /// the permanent option at all.
    func canRemoveFromPlan(exerciseLogIndex: Int) -> Bool {
        guard let plan = planForAIModification,
              let dayId = session.workoutTemplateId,
              session.exerciseLogs.indices.contains(exerciseLogIndex) else { return false }
        let log = session.exerciseLogs[exerciseLogIndex]
        return PlanEditor.canRemoveExercise(
            plannedExerciseId: log.plannedExerciseId,
            exerciseId: log.exerciseId,
            fromDayId: dayId,
            in: plan
        )
    }

    /// Removes an entire exercise from the live session (long-press on its
    /// card). Completed sets are discarded and their PRs rolled back, so the
    /// view must confirm with the user first. The exercise also leaves its
    /// template group, keeping the position-based group map, warm-up specs,
    /// and the AI-modify projection aligned with the remaining logs.
    ///
    /// With `scope: .plan` the saved plan day loses the slot too, so the
    /// exercise stops coming back next time. That edit is resolved up front
    /// but written off the critical path (`enqueuePlanRemoval`), so the
    /// removal the lifter asked for always lands — a plan save that fails,
    /// or that no server ever acknowledges, costs them a message, not the
    /// tap.
    func removeExercise(exerciseLogIndex: Int, scope: RemovalScope = .session) async {
        guard session.exerciseLogs.count > 1,
              exerciseLogIndex < session.exerciseLogs.count else { return }

        // Resolve the plan edit while the indices still line up, and enqueue
        // its write without awaiting the acknowledgement — today's removal
        // must land on screen whether or not the device is online.
        if scope == .plan {
            enqueuePlanRemoval(exerciseLogIndex: exerciseLogIndex)
        }

        for setIndex in session.exerciseLogs[exerciseLogIndex].sets.indices {
            await rollBackPersonalRecords(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        }

        // Locate the template slot before indices shift.
        let groupIndex = exerciseGroupMap[exerciseLogIndex]
        let positionInGroup = groupIndex.flatMap {
            exerciseLogIndices(forGroupIndex: $0).firstIndex(of: exerciseLogIndex)
        }

        let removed = session.exerciseLogs.remove(at: exerciseLogIndex)
        for set in removed.sets {
            completedSetIds.remove(set.id)
            setInputs.removeValue(forKey: set.id)
        }
        for i in session.exerciseLogs.indices {
            session.exerciseLogs[i].order = i
        }

        if let gi = groupIndex, gi < templateGroups.count,
           let pos = positionInGroup, pos < templateGroups[gi].exercises.count {
            templateGroups[gi].exercises.remove(at: pos)
            if templateGroups[gi].exercises.isEmpty {
                templateGroups.remove(at: gi)
            } else if templateGroups[gi].exercises.count == 1 {
                // A one-exercise "superset" is just straight sets; leaving the
                // group type would keep the superset header and fire round
                // rest even after the final set.
                templateGroups[gi].groupType = .straight
            }
            template?.exerciseGroups = templateGroups
        }
        buildGroupMap(from: templateGroups)
        // Re-sync log group types with the (possibly degraded) groups so the
        // rest logic and rendering agree with the new template shape.
        for (logIndex, gi) in exerciseGroupMap where gi < templateGroups.count
            && logIndex < session.exerciseLogs.count {
            session.exerciseLogs[logIndex].groupType = templateGroups[gi].groupType
        }

        // Only forget history/suggestions when no surviving log shares the
        // removed log's key (a slot-less duplicate of the same exercise).
        let removedKey = historyKey(for: removed)
        if !session.exerciseLogs.contains(where: { historyKey(for: $0) == removedKey }) {
            previousLogs.removeValue(forKey: removedKey)
            progressionSuggestions.removeValue(forKey: removedKey)
            referenceLogs.removeValue(forKey: removedKey)
        }

        // Indices captured before the removal are stale now.
        swapTargetExerciseLogIndex = nil
        scrollToExerciseLogIndex = nil

        session.durationSeconds = elapsedSeconds
        do {
            try await workoutService.updateSession(session)
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
        }
        syncLiveActivity()
    }

    /// Drops the exercise's slot from the saved plan day and starts the
    /// write. Addressed by slot identity (`plannedExerciseId`), so a swapped
    /// slot and a removed one are never confused.
    ///
    /// Nothing here is awaited: the plan edit is computed synchronously (so
    /// it sees the session before the removal shifts it) and the write runs
    /// in `planRemovalSaveTask`. A session started from an adapted or
    /// AI-edited day keeps its own template, so the plan's new shape can't
    /// resurrect the slot on resume either way.
    private func enqueuePlanRemoval(exerciseLogIndex: Int) {
        guard let plan = planForAIModification,
              let dayId = session.workoutTemplateId else {
            errorMessage = "Removed for today — your saved plan couldn't be found."
            return
        }
        let log = session.exerciseLogs[exerciseLogIndex]
        guard let updated = PlanEditor.removingExercise(
            plannedExerciseId: log.plannedExerciseId,
            exerciseId: log.exerciseId,
            fromDayId: dayId,
            in: plan
        ) else {
            errorMessage = "Removed for today — it's the only exercise left in that plan day, so the plan is unchanged."
            return
        }
        // Record the edit immediately so a second removal in the same
        // session builds on this one rather than on the service's older copy.
        locallyEditedPlan = updated
        let exerciseId = log.exerciseId
        let planId = plan.id
        // Deliberately not cancelling an earlier save: its write is already
        // queued in Firestore, and cancelling would only drop its reporting.
        planRemovalSaveTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.workoutService.savePlan(updated)
                self.betaEvents.log("exercise_removed_from_plan", [
                    "exerciseId": exerciseId,
                    "planId": planId,
                ])
            } catch {
                self.errorMessage = "Removed for today — saving the change to your plan failed."
            }
        }
    }

    // MARK: - AI Mid-Workout Modification

    /// Applies an AI-modified template to the live session without losing
    /// completed work: exercises the modification keeps retain their logs
    /// (completed sets, PR ids, typed inputs) with only their uncompleted
    /// set shape reconciled to the new template; exercises it removes stay in
    /// the session when they hold completed sets (so the logged work and its
    /// PRs survive) and are dropped otherwise; new exercises get fresh logs
    /// with warm-ups, history ghosts, and progression prefills.
    func applyModifiedWorkout(_ modified: WorkoutTemplate) async {
        // Fresh logs supply new exercises' warm-ups and set counts.
        let fresh = WorkoutSession.create(
            from: modified,
            userId: userId,
            planId: session.planId,
            exercises: exerciseDetails
        )

        var unmatched = session.exerciseLogs
        var mergedLogs: [ExerciseLog] = []

        for freshLog in fresh.exerciseLogs {
            if let matchIndex = unmatched.firstIndex(where: { $0.exerciseId == freshLog.exerciseId }) {
                var kept = unmatched.remove(at: matchIndex)
                kept.groupType = freshLog.groupType
                // Re-point at the modified template's slot: the old one may
                // not survive the edit, and a stale id would misalign a later
                // resume.
                kept.plannedExerciseId = freshLog.plannedExerciseId
                reconcileSets(in: &kept, toMatch: freshLog)
                mergedLogs.append(kept)
            } else {
                var added = freshLog
                added.sessionId = session.id
                if let exercise = exerciseService.getExercise(id: added.exerciseId) {
                    added.exerciseName = exercise.name
                    exerciseDetails[added.exerciseId] = exercise
                }
                mergedLogs.append(added)
            }
        }

        // Removed exercises keep only the work already done. Appending them
        // after the modified template's exercises keeps the group map (which
        // pairs logs with template groups by position) aligned; unmapped logs
        // render and rest as straight sets.
        for var orphan in unmatched {
            orphan.sets.removeAll { !completedSetIds.contains($0.id) }
            guard !orphan.sets.isEmpty else { continue }
            orphan.groupType = .straight
            // The modification dropped this exercise, so it no longer answers
            // to a plan slot; clearing the id keeps a resume from rebinding it.
            orphan.plannedExerciseId = nil
            mergedLogs.append(orphan)
        }

        for i in mergedLogs.indices {
            mergedLogs[i].order = i
        }
        session.exerciseLogs = mergedLogs
        session.workoutName = modified.name
        template = modified
        templateGroups = modified.exerciseGroups
        // The saved session must carry the same template resume will need:
        // a one-session edit never reaches the plan, and an adapted
        // session's earlier snapshot is now stale (plan-scope edits pass
        // through here too, so the override simply equals the saved day).
        session.templateOverride = modified
        buildGroupMap(from: modified.exerciseGroups)
        for i in session.exerciseLogs.indices {
            renumberSets(exerciseLogIndex: i)
        }

        // Keep typed inputs for surviving sets; new sets start empty with
        // ghost suggestions computed below. Dropped sets' inputs (and set
        // ids) go with them.
        var inputs: [String: SetInput] = [:]
        for log in session.exerciseLogs {
            for set in log.sets {
                inputs[set.id] = setInputs[set.id] ?? SetInput()
            }
        }
        setInputs = inputs
        completedSetIds.formIntersection(Set(inputs.keys))
        // Newly added exercises arrived with whatever warm-ups the template
        // prescribed; the catalog decides whether they make sense.
        pruneUnloadedWarmUps()

        // The modified rep ranges may change progression advice even for a
        // retained exercise. One bounded session query refreshes every active
        // exercise and also clears state belonging to removed exercises.
        // Kept logs were re-pointed at the modified template's slots, so
        // their keys are the fresh logs' keys.
        let activeKeys = Set(fresh.exerciseLogs.map { historyKey(for: $0) })
        previousLogs = previousLogs.filter { activeKeys.contains($0.key) }
        referenceLogs = referenceLogs.filter { activeKeys.contains($0.key) }
        progressionSuggestions.removeAll()
        if !activeKeys.isEmpty {
            do {
                let recentBySlot = try await slotHistory(for: session.exerciseLogs)
                for key in activeKeys {
                    if let mostRecent = recentBySlot[key]?.first {
                        previousLogs[key] = mostRecent
                    } else {
                        previousLogs.removeValue(forKey: key)
                    }
                }
                recentLogsBySlot = recentBySlot
                computeSuggestions(recentLogs: recentBySlot)
            } catch {
                // History and progression are best effort; the workout edit
                // and the user's existing inputs still apply without them.
            }
        }
        computeSuggestedInputs()

        session.durationSeconds = elapsedSeconds
        do {
            try await workoutService.updateSession(session)
        } catch {
            errorMessage = "Failed to save changes: \(error.localizedDescription)"
        }
        syncLiveActivity()
    }

    /// Plan-scope AI edit made mid-workout: the sheet has already saved the
    /// modified plan; here the plan's version of this session's day is merged
    /// into the live workout with the same completed-work guarantees as a
    /// one-off edit. The server reclaims model-minted day ids, but a client
    /// talking to an older deployment could still see one — fall back to the
    /// day occupying this session's dayNumber. If the AI removed this day
    /// from the plan entirely, the running session is left untouched.
    func applyModifiedPlan(_ plan: WorkoutPlan) async {
        // The sheet already saved this plan; it supersedes any in-session
        // removals we were tracking.
        locallyEditedPlan = plan
        let day = plan.workouts.first { $0.id == session.workoutTemplateId }
            ?? template.flatMap { current in
                plan.workouts.first { $0.dayNumber == current.dayNumber }
            }
        guard let day else { return }
        // The fallback can match a day with a different id; repoint the
        // session so resume looks up the right template afterwards.
        session.workoutTemplateId = day.id
        await applyModifiedWorkout(day)
    }

    /// Aligns a retained log with the modified template without touching
    /// completed work. This matters when a straight exercise moves into a
    /// superset: its uncompleted warm-ups must not shift the working rounds.
    private func reconcileSets(in log: inout ExerciseLog, toMatch freshLog: ExerciseLog) {
        reconcileSetType(
            .warmUp,
            in: &log,
            target: freshLog.sets.count { $0.setType == .warmUp },
            insertBeforeOtherTypes: true
        )
        reconcileSetType(
            .working,
            in: &log,
            target: freshLog.sets.count { $0.setType == .working },
            insertBeforeOtherTypes: false
        )
    }

    private func reconcileSetType(
        _ type: SetType,
        in log: inout ExerciseLog,
        target: Int,
        insertBeforeOtherTypes: Bool
    ) {
        var count = log.sets.count { $0.setType == type }

        var index = log.sets.count - 1
        while count > target, index >= 0 {
            let set = log.sets[index]
            if set.setType == type && !completedSetIds.contains(set.id) {
                log.sets.remove(at: index)
                count -= 1
            }
            index -= 1
        }

        while count < target {
            let set = SetLog(
                id: UUID().uuidString,
                setNumber: 0, // renumberSets assigns the real number
                setType: type,
                weightKg: 0,
                reps: 0,
                rpe: nil,
                isPersonalRecord: false,
                completedAt: nil
            )
            if insertBeforeOtherTypes,
               let insertionIndex = log.sets.firstIndex(where: { $0.setType != type }) {
                log.sets.insert(set, at: insertionIndex)
            } else {
                log.sets.append(set)
            }
            count += 1
        }
    }

    // MARK: - Rest Timer (delegated to RestTimerController)

    func startRestTimer(seconds: Int) {
        restTimer.start(seconds: seconds)
    }

    func skipRestTimer() {
        restTimer.skip()
    }

    func adjustRestTimer(by seconds: Int) {
        restTimer.adjust(by: seconds)
    }

    /// Re-syncs displayed timer values from the wall clock. Called when the
    /// app returns to the foreground, since Timers suspend in the background.
    func refreshTimersFromWallClock() {
        elapsedSeconds = max(0, Int(Date().timeIntervalSince(session.startedAt)))
        restTimer.refreshFromWallClock()
    }

    // MARK: - Finish / Abandon

    func finishWorkout() async {
        stopTimers()
        session.durationSeconds = elapsedSeconds

        do {
            // A forgotten session ends at its last set, not at the moment
            // the lifter noticed; the service derives duration from the end.
            session = try await workoutService.completeSession(session, endingAt: session.inferredFinishDate())
            sessionReminder.cancel()
            endLiveActivity()
            showingSummary = true
            async let milestonesLoaded: Void = loadMilestones()
            async let coachingLoaded: Void = loadPostWorkoutCoaching()
            _ = await (milestonesLoaded, coachingLoaded)
            betaEvents.log("session_finished", [
                "durationSeconds": session.durationSeconds,
                "completedSets": completedSetsCount,
                "totalSets": totalSetsCount,
                "milestones": milestones.count,
                "adapted": session.adaptation?.kind.rawValue ?? "none",
                "source": startSource,
            ])
        } catch {
            errorMessage = "Failed to complete workout: \(error.localizedDescription)"
        }
    }

    func abandonWorkout() async {
        stopTimers()
        session.durationSeconds = elapsedSeconds

        // An abandoned session's sets don't count, so its PRs must not stick
        // around either. Collect ids from the sets (survives resume, when
        // sessionPRs is empty) plus anything in memory. Best effort per
        // record; deletion failures shouldn't block abandoning the session.
        var recordIds = Set(sessionPRs.map(\.id))
        for log in session.exerciseLogs {
            for set in log.sets {
                recordIds.formUnion(set.personalRecordIds ?? [])
            }
        }
        for recordId in recordIds {
            try? await progressService.deleteRecord(userId: userId, recordId: recordId)
        }
        sessionPRs.removeAll()
        newPR = nil

        do {
            try await workoutService.abandonSession(session)
            sessionReminder.cancel()
            endLiveActivity()
        } catch {
            errorMessage = "Failed to abandon workout: \(error.localizedDescription)"
        }
    }

    private func loadMilestones() async {
        guard let completedAt = session.completedAt else { return }
        let since = Calendar.current.date(byAdding: .weekOfYear, value: -Milestones.streakWindowWeeks, to: completedAt) ?? .distantPast
        guard let count = try? await workoutService.completedSessionCount(userId: userId),
              let dates = try? await workoutService.completedSessionDates(userId: userId, since: since) else { return }
        let target = workoutService.plans.first { $0.id == session.planId }?.workoutsPerWeek
            ?? workoutService.activePlan?.workoutsPerWeek ?? 2
        // The just-saved session may not be in the fetched dates yet
        // (eventual read-after-write); make sure it's counted once.
        var allDates = dates
        if !allDates.contains(where: { abs($0.timeIntervalSince(session.startedAt)) < 1 }) {
            allDates.append(session.startedAt)
        }
        milestones = Milestones.evaluate(
            totalCompletedCount: count,
            completedSessionDates: allDates,
            weeklyTarget: target,
            now: completedAt
        )
    }

    /// Runs Today's own suggestion pass over completed sessions with this
    /// one included, so "next time" and the Up next preview show exactly the
    /// numbers Today and the workout screen will.
    func loadPostWorkoutCoaching() async {
        guard let plan = planForAIModification, session.planId == plan.id,
              let completedAt = session.completedAt else { return }
        let since = Calendar.current.date(
            byAdding: .weekOfYear, value: -Milestones.streakWindowWeeks, to: completedAt
        ) ?? .distantPast
        let fetched: [WorkoutSession]
        do {
            fetched = try await workoutService.completedSessions(userId: userId, since: min(since, plan.effectiveBlockStart))
        } catch {
            // The sections just stay out; worth seeing in telemetry.
            betaEvents.log("post_workout_coaching_failed")
            return
        }
        // The just-saved session may not be in the fetch yet (eventual
        // read-after-write); use the in-memory copy either way.
        let sessions = fetched.filter { $0.id != session.id } + [session]

        var catalog = exerciseDetails
        for planned in plan.workouts.flatMap({ $0.exerciseGroups.flatMap(\.exercises) }) where catalog[planned.exerciseId] == nil {
            if let info = exerciseService.getExercise(id: planned.exerciseId) {
                catalog[planned.exerciseId] = info
            }
        }
        var names: [String: String] = [:]
        for log in sessions.flatMap(\.exerciseLogs) where names[log.exerciseId] == nil {
            names[log.exerciseId] = log.exerciseName
        }
        let suggestions = DashboardViewModel.currentSuggestions(
            plan: plan, sessions: sessions, progressionService: progressionService,
            exercises: catalog, increments: weightIncrements,
            // Today and the workout screen pass a date, which is what turns a
            // lift back after weeks away into a hold (`.returning`).
            now: completedAt
        )
        postWorkoutCoaching = PostWorkoutCoaching.make(
            session: session,
            plan: plan,
            suggestions: suggestions,
            nextDay: DashboardViewModel.nextWorkout(plan: plan, sessions: sessions),
            isDeload: BlockProgress.compute(plan: plan, sessions: sessions).isDeloadWeek(plan.deloadWeek),
            exercises: catalog,
            names: names,
            incrementKg: { [weightIncrements] id in weightIncrements.increment(for: catalog[id]) }
        )
    }

    func saveMoodAndNotes(mood: Int?, notes: String?) async {
        session.mood = mood
        session.notes = notes
        do {
            try await workoutService.updateSession(session)
        } catch {}
    }

    func stopTimers() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        restTimer.stop()
    }

    // MARK: - Computed Properties

    var completedSetsCount: Int {
        completedSetIds.count
    }

    var totalSetsCount: Int {
        session.exerciseLogs.reduce(0) { $0 + $1.sets.count }
    }

    var progressFraction: Double {
        guard totalSetsCount > 0 else { return 0 }
        return Double(completedSetsCount) / Double(totalSetsCount)
    }

    var elapsedFormatted: String {
        Formatters.elapsedString(from: elapsedSeconds)
    }

    var isAnySetCompleted: Bool {
        !completedSetIds.isEmpty
    }

    /// What the workout-complete screen says: full finish vs called early,
    /// lifts that went up today, and the next plan day. Read after finish.
    var celebration: WorkoutCelebration {
        WorkoutCelebration.make(
            session: session,
            suggestions: progressionSuggestions,
            plan: planForAIModification,
            incrementKg: { [weightIncrements, exerciseDetails] log in
                weightIncrements.increment(for: exerciseDetails[log.exerciseId])
            }
        )
    }

    // MARK: - Private Helpers

    /// Maps log index -> group index by position. Never maps past the end of
    /// `session.exerciseLogs`: every key here is handed to the view as a
    /// subscript into that array, so a template describing more exercises
    /// than the session holds must not widen the map.
    private func buildGroupMap(from groups: [ExerciseGroup]) {
        exerciseGroupMap.removeAll()
        var logIndex = 0
        for (groupIndex, group) in groups.enumerated() {
            for _ in group.exercises where logIndex < session.exerciseLogs.count {
                exerciseGroupMap[logIndex] = groupIndex
                logIndex += 1
            }
        }
    }

    private func initializeInputs() {
        setInputs.removeAll()
        for log in session.exerciseLogs {
            for set in log.sets {
                var input = SetInput()
                if set.weightKg > 0 {
                    input.weight = UnitConversionService.convertWeight(set.weightKg, to: unitSystem).formatted(decimals: 1)
                }
                if set.reps > 0 {
                    input.reps = "\(set.reps)"
                }
                if let rpe = set.rpe {
                    input.rpe = rpe.formatted(decimals: 1)
                }
                if set.heldSeconds > 0 {
                    input.duration = "\(set.heldSeconds)"
                }
                setInputs[set.id] = input
            }
        }
    }

    private func convertWeightInputs(from oldUnit: UnitSystem, to newUnit: UnitSystem) {
        for (setId, input) in setInputs {
            guard let oldValue = Double(input.weight), oldValue > 0 else { continue }
            let kg = UnitConversionService.convertToKg(oldValue, from: oldUnit)
            var newValue = UnitConversionService.convertWeight(kg, to: newUnit)
            // 135 lb → 61.2 kg → 134.9 lb: an open set reads as a whole pound.
            if newUnit == .imperial, !completedSetIds.contains(setId) { newValue = newValue.rounded() }
            setInputs[setId]?.weight = newValue.formatted(decimals: 1)
        }
        // The ghost layer is stored in display units too.
        for (setId, input) in suggestedSetInputs {
            guard let oldValue = Double(input.weight), oldValue > 0 else { continue }
            let kg = UnitConversionService.convertToKg(oldValue, from: oldUnit)
            let newValue = UnitConversionService.convertWeight(kg, to: newUnit)
            suggestedSetInputs[setId]?.weight = newValue.formatted(decimals: 1)
        }
    }

    /// Pure helper: given recent logs per `historyKey(for:)`, populate
    /// `progressionSuggestions` by routing each slot through
    /// `ProgressionService` with that slot's own prescription.
    /// Exposed (not private) so tests can drive it directly without async I/O.
    func computeSuggestions(recentLogs: [String: [ExerciseLog]]) {
        progressionSuggestions.removeAll()
        for log in session.exerciseLogs {
            let key = historyKey(for: log)
            guard progressionSuggestions[key] == nil,
                  let logs = recentLogs[key], !logs.isEmpty,
                  let planned = plannedExercise(for: log) else { continue }
            if let suggestion = todaysSuggestion(for: planned, previousLogs: logs, exerciseId: log.exerciseId) {
                progressionSuggestions[key] = suggestion
            }
        }
    }

    /// The slot's progression suggestion with today's readiness on top: on
    /// a rough day nothing goes up and a very rough one runs ~10% light
    /// (`Readiness.adjusted`). Read from the session, so resume keeps it.
    private func todaysSuggestion(
        for planned: PlannedExercise,
        previousLogs: [ExerciseLog],
        exerciseId: String
    ) -> ProgressionSuggestion? {
        guard let suggestion = progressionService.suggest(
            for: planned,
            previousLogs: previousLogs,
            exerciseInfo: exerciseDetails[exerciseId],
            increments: weightIncrements,
            now: session.startedAt
        ) else { return nil }
        return Readiness.adjusted(
            suggestion,
            level: session.readinessLevel,
            exercise: exerciseDetails[exerciseId],
            increments: weightIncrements
        )
    }

    /// The first planned exercise for `exerciseId`. When the exercise fills
    /// two slots this is only the first; use `plannedExercise(for log:)` for
    /// anything about a specific card.
    func plannedExercise(for exerciseId: String) -> PlannedExercise? {
        for group in templateGroups {
            if let p = group.exercises.first(where: { $0.exerciseId == exerciseId }) {
                return p
            }
        }
        return nil
    }

    /// The plan slot `log` was materialized from (by `plannedExerciseId`,
    /// which a swap keeps), falling back to the first slot of its exercise.
    func plannedExercise(for log: ExerciseLog) -> PlannedExercise? {
        if let slotId = log.plannedExerciseId {
            for group in templateGroups {
                if let p = group.exercises.first(where: { $0.id == slotId }) {
                    return p
                }
            }
        }
        return plannedExercise(for: log.exerciseId)
    }

    /// The plan's starting rep prescription for a working set, used as the
    /// ghost value (and one-tap ✓ adoption) when there is no previous session
    /// to repeat. repsMin is the bottom of the planned range — the intended
    /// starting point the user progresses up from.
    func targetReps(exerciseLogIndex: Int, setIndex: Int) -> Int? {
        guard exerciseLogIndex < session.exerciseLogs.count else { return nil }
        let log = session.exerciseLogs[exerciseLogIndex]
        guard !trackingMode(forExerciseId: log.exerciseId).tracksTime,
              setIndex < log.sets.count,
              log.sets[setIndex].setType == .working,
              let planned = plannedExercise(for: log),
              planned.repsMin > 0 else { return nil }
        return planned.repsMin
    }

    /// The prescribed hold for a timed exercise, in seconds — see
    /// `HoldPrescription` for why the plan's rep range is read this way.
    func targetHoldSeconds(exerciseLogIndex: Int, setIndex: Int) -> Int? {
        guard exerciseLogIndex < session.exerciseLogs.count else { return nil }
        let log = session.exerciseLogs[exerciseLogIndex]
        guard setIndex < log.sets.count else { return nil }
        return holdPrescription(for: log)?.min
    }

    /// The slot's hold prescription, or nil when this exercise isn't timed.
    func holdPrescription(for log: ExerciseLog) -> (min: Int, max: Int)? {
        guard trackingMode(forExerciseId: log.exerciseId).tracksTime,
              let planned = plannedExercise(for: log),
              planned.repsMin > 0 else { return nil }
        return HoldPrescription.seconds(for: planned)
    }

    /// Previous-session set matching this one by set type and position within
    /// that type. Index-based matching would bleed working weights into
    /// warm-up rows whenever the two sessions' warm-up counts differ.
    func previousSet(exerciseLogIndex: Int, setIndex: Int) -> SetLog? {
        guard exerciseLogIndex < session.exerciseLogs.count else { return nil }
        let log = session.exerciseLogs[exerciseLogIndex]
        guard setIndex < log.sets.count,
              let prevLog = previousLog(for: log) else { return nil }
        let type = log.sets[setIndex].setType
        let positionInType = log.sets[..<setIndex].count { $0.setType == type }
        let prevOfType = prevLog.sets.filter { $0.setType == type }
        guard positionInType < prevOfType.count else { return nil }
        return prevOfType[positionInType]
    }

    /// Populates `suggestedSetInputs` — the ghost layer shown behind empty
    /// fields — from progression suggestions and the warm-up ramp. Never
    /// touches `setInputs`: suggestions must not become text the user has to
    /// delete before typing their own numbers.
    private func computeSuggestedInputs() {
        suggestedSetInputs.removeAll()
        let warmUpSpecs = WarmUpPlanner.specs(forGroups: templateGroups, exercises: exerciseDetails)

        for i in session.exerciseLogs.indices {
            let exerciseId = session.exerciseLogs[i].exerciseId
            let suggestion = self.suggestion(for: session.exerciseLogs[i])

            // Timed holds ghost seconds instead of weight/reps: the
            // progression target when there is history, else the plan's
            // prescribed hold.
            if trackingMode(forExerciseId: exerciseId).tracksTime {
                for j in session.exerciseLogs[i].sets.indices
                where session.exerciseLogs[i].sets[j].heldSeconds == 0 {
                    let set = session.exerciseLogs[i].sets[j]
                    // Each fallback only counts when it carries a real
                    // value — a previous set logged at 0s must not swallow
                    // the plan's prescription.
                    var seconds = suggestion?.suggestedHoldSeconds ?? 0
                    if seconds <= 0 {
                        seconds = previousSet(exerciseLogIndex: i, setIndex: j)?.heldSeconds ?? 0
                    }
                    if seconds <= 0 {
                        seconds = targetHoldSeconds(exerciseLogIndex: i, setIndex: j) ?? 0
                    }
                    if seconds > 0 {
                        suggestedSetInputs[set.id, default: SetInput()].duration = "\(seconds)"
                    }
                }
                continue
            }

            // The working weight the warm-up ramp builds toward.
            var workingKg: Double = 0
            if let s = suggestion, s.suggestedWeight > 0 {
                workingKg = s.suggestedWeight
            } else if let prev = previousLog(for: session.exerciseLogs[i]) {
                workingKg = prev.sets.first { $0.setType == .working && $0.weightKg > 0 }?.weightKg ?? 0
            }

            for j in session.exerciseLogs[i].sets.indices {
                let set = session.exerciseLogs[i].sets[j]
                guard set.weightKg == 0 else { continue }

                if set.setType == .warmUp {
                    let specs = warmUpSpecs[exerciseId] ?? []
                    let position = session.exerciseLogs[i].sets[..<j].count { $0.setType == .warmUp }
                    guard position < specs.count else { continue }
                    let spec = specs[position]
                    var input = SetInput()
                    if spec.reps > 0 {
                        input.reps = "\(spec.reps)"
                    }
                    if workingKg > 0 && spec.percentageOf1RM > 0 {
                        let display = UnitConversionService.convertWeight(workingKg * spec.percentageOf1RM, to: unitSystem)
                        // Plate-friendly rounding; skip if it collapses to 0.
                        let grid = unitSystem == .imperial
                            ? min(WorkoutFocus.weightStep(incrementKg: weightIncrements.increment(for: exerciseDetails[exerciseId]), unit: .imperial), 5)
                            : 2.5
                        let rounded = (display / grid).rounded() * grid
                        if rounded > 0 {
                            input.weight = rounded.formatted(decimals: 1)
                        }
                    }
                    if input != SetInput() {
                        suggestedSetInputs[set.id] = input
                    }
                } else if set.setType == .working {
                    var weightKg = workingKg
                    if weightKg == 0, let prevSet = previousSet(exerciseLogIndex: i, setIndex: j) {
                        weightKg = prevSet.weightKg
                    }
                    if weightKg > 0 {
                        let displayWeight = loadableDisplay(weightKg, exerciseId: exerciseId)
                        suggestedSetInputs[set.id, default: SetInput()].weight = displayWeight.formatted(decimals: 1)
                    }
                }
            }
        }
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        // Derives from startedAt instead of counting ticks, and deliberately
        // does NOT touch `session` — mutating it here re-rendered every
        // exercise card once per second for the whole workout.
        // `durationSeconds` is stamped at each persistence point instead.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                self.elapsedSeconds = max(0, Int(Date().timeIntervalSince(self.session.startedAt)))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    func restDuration(forExerciseLogIndex exerciseLogIndex: Int, setIndex: Int) -> (shouldTrigger: Bool, seconds: Int) {
        let exerciseLog = session.exerciseLogs[exerciseLogIndex]

        // For straight sets, always trigger rest
        if exerciseLog.groupType == .straight {
            // Check if this is the last set — no rest after last set of exercise
            let isLastSet = setIndex == exerciseLog.sets.count - 1
            let allCompleted = exerciseLog.sets.allSatisfy { completedSetIds.contains($0.id) }
            if isLastSet && allCompleted { return (false, 0) }

            // Warm-ups take a short breather, not the plan's working rest.
            // The user's explicit override still rules everywhere.
            if setIndex < exerciseLog.sets.count, exerciseLog.sets[setIndex].setType == .warmUp {
                return (true, userRestOverride ?? min(userDefaultRestSeconds, 60))
            }

            guard let groupIndex = exerciseGroupMap[exerciseLogIndex],
                  groupIndex < templateGroups.count else {
                return (true, userDefaultRestSeconds)
            }
            let group = templateGroups[groupIndex]
            let planned = group.exercises.first { $0.exerciseId == exerciseLog.exerciseId }
            return (true, userRestOverride ?? planned?.restSeconds ?? userDefaultRestSeconds)
        }

        // For supersets/circuits: rest only after all exercises in the group complete the current round
        guard let groupIndex = exerciseGroupMap[exerciseLogIndex] else {
            return (true, userDefaultRestSeconds)
        }

        // Find all exercise log indices in this group
        let groupLogIndices = exerciseGroupMap.filter { $0.value == groupIndex }.map(\.key).sorted()

        // Pair the same position within the same set type. Completed warm-ups
        // can survive a mid-workout straight-to-superset edit without shifting
        // working rounds against the partner exercise.
        let setType = exerciseLog.sets[setIndex].setType
        let round = exerciseLog.sets[..<setIndex].count { $0.setType == setType }

        // Check if all exercises in the group have completed this round
        for logIndex in groupLogIndices {
            guard logIndex < session.exerciseLogs.count else { continue }
            let matchingSets = session.exerciseLogs[logIndex].sets.filter { $0.setType == setType }
            guard round < matchingSets.count else { continue }
            let setId = matchingSets[round].id
            if !completedSetIds.contains(setId) {
                return (false, 0) // Not all exercises done for this round
            }
        }

        // All done for this round — trigger rest
        guard groupIndex < templateGroups.count else {
            return (true, userDefaultRestSeconds)
        }
        let group = templateGroups[groupIndex]
        let restSeconds = userRestOverride ?? group.restBetweenRoundsSeconds ?? userDefaultRestSeconds
        return (true, restSeconds)
    }

    // MARK: - Focused layout (workout mode)

    /// The exercise on screen, by log id so removals and merges can't leave
    /// it pointing at the wrong row. Nil means "the first unfinished one".
    /// Set by tapping a finished or upcoming row, and by auto-advance.
    var activeExerciseLogId: String?
    /// A set the lifter tapped in the table to log next; otherwise the
    /// current set follows gym-floor order.
    var preferredSetId: String?
    /// One line of coach feedback for the toast. The view clears it.
    var coachMessage: String?
    /// Mirrors the device-local "Log RPE" setting
    /// (`WorkoutPreferences.logRPEKey`, off by default). Off: completed sets
    /// carry no RPE even if an old value sits in the input.
    var logsRPE = false

    /// The session as focused-mode units: one exercise, or a superset group.
    var exerciseBlocks: [WorkoutFocus.Block] {
        WorkoutFocus.blocks(
            logCount: session.exerciseLogs.count,
            groupMap: exerciseGroupMap,
            groups: templateGroups
        )
    }

    var activeBlockIndex: Int? {
        WorkoutFocus.activeBlockIndex(
            blocks: exerciseBlocks,
            logs: session.exerciseLogs,
            completed: completedSetIds,
            pinnedLogId: activeExerciseLogId
        )
    }

    var activeBlock: WorkoutFocus.Block? {
        let blocks = exerciseBlocks
        guard let index = activeBlockIndex, blocks.indices.contains(index) else { return nil }
        return blocks[index]
    }

    /// The set the current-set panel is for; nil when the active block is
    /// done (a reopened finished exercise, or everything logged).
    var currentSetRef: WorkoutFocus.SetRef? {
        guard let block = activeBlock else { return nil }
        return WorkoutFocus.currentSet(
            in: block,
            logs: session.exerciseLogs,
            completed: completedSetIds,
            preferredSetId: preferredSetId
        )
    }

    func isFinished(_ block: WorkoutFocus.Block) -> Bool {
        WorkoutFocus.isFinished(block, logs: session.exerciseLogs, completed: completedSetIds)
    }

    func isLogFinished(_ exerciseLogIndex: Int) -> Bool {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex) else { return true }
        return WorkoutFocus.isFinished(session.exerciseLogs[exerciseLogIndex], completed: completedSetIds)
    }

    /// Makes a block the active one (tapping a finished or Up next row).
    func activateBlock(at blockIndex: Int) {
        let blocks = exerciseBlocks
        guard blocks.indices.contains(blockIndex),
              let first = blocks[blockIndex].logIndices.first,
              session.exerciseLogs.indices.contains(first) else { return }
        activeExerciseLogId = session.exerciseLogs[first].id
        preferredSetId = nil
        // The banner follows the exercise on screen, not plan order.
        syncLiveActivity()
    }

    /// Picks an open set in the active exercise as the one to log next.
    func selectSet(exerciseLogIndex: Int, setIndex: Int) {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return }
        let set = session.exerciseLogs[exerciseLogIndex].sets[setIndex]
        guard !completedSetIds.contains(set.id) else { return }
        activeExerciseLogId = session.exerciseLogs[exerciseLogIndex].id
        preferredSetId = set.id
        syncLiveActivity()
    }

    /// After a set lands: when it finished the block that was on screen,
    /// move to the next unfinished block (wrapping to skipped ones). Returns
    /// whether the completed set finished its exercise block.
    private func advanceFocusIfFinished(afterCompletingLogIndex logIndex: Int, blockOnScreen: Int?) -> Bool {
        let blocks = exerciseBlocks
        guard let blockIndex = blocks.firstIndex(where: { $0.logIndices.contains(logIndex) }),
              WorkoutFocus.isFinished(blocks[blockIndex], logs: session.exerciseLogs, completed: completedSetIds)
        else { return false }
        guard blockOnScreen == nil || blockOnScreen == blockIndex else { return true }
        if let next = WorkoutFocus.nextUnfinishedBlockIndex(
            after: blockIndex,
            blocks: blocks,
            logs: session.exerciseLogs,
            completed: completedSetIds
        ), let first = blocks[next].logIndices.first, session.exerciseLogs.indices.contains(first) {
            activeExerciseLogId = session.exerciseLogs[first].id
        } else {
            activeExerciseLogId = nil
        }
        preferredSetId = nil
        return true
    }

    // MARK: Current-set values

    /// A past weight as today's prefill, in display units: what the gym can
    /// load, not the odd value an older version suggested.
    private func loadableDisplay(_ kg: Double, exerciseId: String) -> Double {
        UnitConversionService.convertWeight(
            weightIncrements.baseline(kg, for: exerciseDetails[exerciseId]), to: unitSystem
        )
    }

    /// What an empty field shows, in `completeSet`'s adoption order:
    /// suggestion → previous-session set → plan target. Display units.
    func ghostInput(exerciseLogIndex: Int, setIndex: Int) -> SetInput {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return SetInput() }
        let set = session.exerciseLogs[exerciseLogIndex].sets[setIndex]
        let suggested = suggestedSetInputs[set.id] ?? SetInput()
        let previous = previousSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        var ghost = SetInput()

        if let w = Double(suggested.weight), w > 0 {
            ghost.weight = suggested.weight
        } else if let previous, previous.weightKg > 0 {
            ghost.weight = loadableDisplay(
                previous.weightKg, exerciseId: session.exerciseLogs[exerciseLogIndex].exerciseId
            ).formatted(decimals: 1)
        }

        if let r = Int(suggested.reps), r > 0 {
            ghost.reps = suggested.reps
        } else if let previous, previous.reps > 0 {
            ghost.reps = "\(previous.reps)"
        } else if let target = targetReps(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) {
            ghost.reps = "\(target)"
        }

        if let d = Int(suggested.duration), d > 0 {
            ghost.duration = suggested.duration
        } else if let previous, previous.heldSeconds > 0 {
            ghost.duration = "\(previous.heldSeconds)"
        } else if let target = targetHoldSeconds(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) {
            ghost.duration = "\(target)"
        }
        return ghost
    }

    private func setId(exerciseLogIndex: Int, setIndex: Int) -> String? {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return nil }
        return session.exerciseLogs[exerciseLogIndex].sets[setIndex].id
    }

    /// One weight stepper tap, in the lifter's saved increment for this
    /// exercise's equipment, from whatever the field shows.
    /// Writes into `setInputs`, so the number becomes the lifter's own.
    /// Stepping to zero clears the field (the ghost shows again).
    func stepWeight(exerciseLogIndex: Int, setIndex: Int, direction: Int) {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return }
        let typed = setInputs[id]?.weight ?? ""
        let shown = typed.isEmpty ? ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex).weight : typed
        let next = WorkoutFocus.stepped(
            Double(shown) ?? 0,
            direction: direction,
            step: WorkoutFocus.weightStep(
                incrementKg: weightIncrements.increment(for: exerciseDetails[session.exerciseLogs[exerciseLogIndex].exerciseId]),
                unit: unitSystem
            ),
            unit: unitSystem
        )
        setInputs[setId: id].weight = next > 0 ? next.formatted(decimals: 1) : ""
    }

    /// One rep per tap; never below 1.
    func stepReps(exerciseLogIndex: Int, setIndex: Int, direction: Int) {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return }
        let typed = setInputs[id]?.reps ?? ""
        let shown = typed.isEmpty ? ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex).reps : typed
        let next = max(1, (Int(shown) ?? 0) + direction * WorkoutFocus.repStep)
        setInputs[setId: id].reps = "\(next)"
    }

    /// Five seconds per tap for a hold; never below one step, never past
    /// the typo cap.
    func stepDuration(exerciseLogIndex: Int, setIndex: Int, direction: Int) {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return }
        let typed = setInputs[id]?.duration ?? ""
        let shown = typed.isEmpty ? ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex).duration : typed
        let next = min(
            Constants.maxHoldSeconds,
            max(WorkoutFocus.holdStepSeconds, (Int(shown) ?? 0) + direction * WorkoutFocus.holdStepSeconds)
        )
        setInputs[setId: id].duration = "\(next)"
    }

    /// Whether the panel shows a weight column: always for loaded lifts;
    /// for bodyweight and band work only once there is load to show.
    func showsWeight(exerciseLogIndex: Int, setIndex: Int) -> Bool {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return true }
        let exerciseId = session.exerciseLogs[exerciseLogIndex].exerciseId
        if trackingMode(forExerciseId: exerciseId).requiresWeight { return true }
        return !(setInputs[id]?.weight ?? "").isEmpty
            || !ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex).weight.isEmpty
    }

    /// Sets (or, tapping the same value again, clears) the set's RPE.
    func setRPE(_ value: Int, exerciseLogIndex: Int, setIndex: Int) {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return }
        let current = Double(setInputs[id]?.rpe ?? "").map { Int($0.rounded()) }
        setInputs[setId: id].rpe = current == value ? "" : "\(value)"
    }

    // MARK: Labels and coach lines

    /// "Exercise 2 of 6", or "Superset · A of 2" inside a group.
    func positionLabel(forLogIndex logIndex: Int) -> String {
        if let block = exerciseBlocks.first(where: { $0.logIndices.contains(logIndex) }),
           block.isGrouped,
           let position = block.logIndices.firstIndex(of: logIndex) {
            let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            let letter = position < letters.count ? String(letters[position]) : "\(position + 1)"
            let name = block.groupIndex.flatMap { $0 < templateGroups.count ? templateGroups[$0].groupType.displayName : nil } ?? "Superset"
            return "\(name) · \(letter) of \(block.logIndices.count)"
        }
        return "Exercise \(logIndex + 1) of \(session.exerciseLogs.count)"
    }

    /// An increase the lifter earned last session: at most one increment
    /// over last time's top weight. A bigger jump is the recent-best floor
    /// lifting a light week back up, which is a return, not progress.
    func isOneStepIncrease(_ suggestion: ProgressionSuggestion, from previousTopKg: Double, exerciseId: String) -> Bool {
        suggestion.suggestedWeight - previousTopKg <= weightIncrements.increment(for: exerciseDetails[exerciseId]) + 0.001
    }

    /// "up 5 lb today" when progression raised the weight by one earned
    /// step; nil otherwise (including a return to a recent best).
    func todayChangeLabel(forLogIndex logIndex: Int) -> String? {
        guard session.exerciseLogs.indices.contains(logIndex),
              let suggestion = self.suggestion(for: session.exerciseLogs[logIndex]),
              case .increase(let previousTopKg) = suggestion.reason,
              isOneStepIncrease(suggestion, from: previousTopKg, exerciseId: session.exerciseLogs[logIndex].exerciseId)
        else { return nil }
        let delta = UnitConversionService.convertWeight(suggestion.suggestedWeight, to: unitSystem)
            - UnitConversionService.convertWeight(previousTopKg, to: unitSystem)
        guard delta > 0.001 else { return nil }
        return "up \(delta.formatted(decimals: 1)) \(UnitConversionService.weightLabel(for: unitSystem)) today"
    }

    /// The prescribed range a working set is judged against: reps, or
    /// seconds for a hold.
    /// Read from the log's own plan slot, so a lift in two slots of one
    /// session (top set and back-off) is judged against each slot's range.
    func prescribedRange(for log: ExerciseLog) -> (min: Int, max: Int)? {
        if trackingMode(forExerciseId: log.exerciseId).tracksTime {
            return holdPrescription(for: log)
        }
        guard let planned = plannedExercise(for: log), planned.repsMin > 0 else { return nil }
        return (planned.repsMin, max(planned.repsMin, planned.repsMax))
    }

    /// One coach line about last time, under the active exercise's name.
    func coachLine(forLogIndex logIndex: Int) -> String? {
        guard session.exerciseLogs.indices.contains(logIndex) else { return nil }
        let log = session.exerciseLogs[logIndex]
        let seed = session.id + log.id
        let mode = trackingMode(forExerciseId: log.exerciseId)
        guard let previous = self.previousLog(for: log) else {
            guard let range = prescribedRange(for: log) else { return nil }
            let span = range.min == range.max ? "\(range.min)" : "\(range.min)-\(range.max)"
            return CoachVoice.firstTime(targetReps: mode.tracksTime ? "\(span)s" : span, seed: seed)
        }
        let lastTime = Self.workSummary(previous, tracksTime: mode.tracksTime, unit: unitSystem)
        guard let suggestion = self.suggestion(for: log) else {
            return lastTime.isEmpty ? nil : "Last time \(lastTime)."
        }
        switch suggestion.reason {
        case .increase(let previousTopKg)
            where isOneStepIncrease(suggestion, from: previousTopKg, exerciseId: log.exerciseId):
            return CoachVoice.weightUp(
                exercise: log.exerciseName,
                earnedWith: lastTime,
                newWeight: suggestion.suggestedWeight.asWeight(unit: unitSystem),
                seed: seed
            )
        case .holdNearTarget, .holdFloorMissed, .holdRebuilding:
            // Same weight as last time: the before-exercise template. A
            // suggestion lifted back to a recent best needs its own copy.
            if let previousTopKg = Self.holdPreviousTopKg(suggestion.reason),
               suggestion.suggestedWeight <= previousTopKg + 0.001, !lastTime.isEmpty {
                return CoachVoice.beforeExercise(lastTime: lastTime, targetReps: suggestion.suggestedRepsMax, seed: seed)
            }
            return progressionCopy(suggestion)
        default:
            return progressionCopy(suggestion)
        }
    }

    private static func holdPreviousTopKg(_ reason: ProgressionReason) -> Double? {
        switch reason {
        case .holdNearTarget(let kg, _, _), .holdFloorMissed(let kg, _, _), .holdRebuilding(let kg, _, _):
            return kg
        default:
            return nil
        }
    }

    /// "135 lb × 10, 9, 8", "12, 10, 9 reps" or "45s, 40s" — a log's
    /// working sets as the coach reads them.
    static func workSummary(_ log: ExerciseLog, tracksTime: Bool, unit: UnitSystem) -> String {
        let working = log.sets.filter { $0.setType == .working && $0.hasLoggedWork }
        guard !working.isEmpty else { return "" }
        if tracksTime {
            return working.map { Formatters.holdString(from: $0.heldSeconds) }.joined(separator: ", ")
        }
        let reps = working.map { "\($0.reps)" }.joined(separator: ", ")
        let top = working.map(\.weightKg).max() ?? 0
        guard top > 0 else { return "\(reps) reps" }
        let display = UnitConversionService.convertWeight(top, to: unit).formatted(decimals: 1)
        return "\(display) × \(reps)"
    }

    /// A finished exercise's one-line summary for its collapsed row.
    func loggedSummary(forLogIndex logIndex: Int) -> String {
        guard session.exerciseLogs.indices.contains(logIndex) else { return "" }
        let log = session.exerciseLogs[logIndex]
        let tracksTime = trackingMode(forExerciseId: log.exerciseId).tracksTime
        let summary = Self.workSummary(log, tracksTime: tracksTime, unit: unitSystem)
        if summary.isEmpty { return "Done" }
        let top = log.sets.filter { $0.setType == .working && $0.hasLoggedWork }.map(\.weightKg).max() ?? 0
        guard top > 0, !tracksTime, let cross = summary.range(of: " × ") else { return summary }
        // "135 × 10, 9, 8" reads as "135 lb × 10, 9, 8" in the row.
        return summary.replacingCharacters(
            in: cross,
            with: " \(UnitConversionService.weightLabel(for: unitSystem)) × "
        )
    }

    /// "3 × 8-10" / "3 × 30-60s" for an Up next row.
    func prescriptionSummary(forLogIndex logIndex: Int) -> String {
        guard session.exerciseLogs.indices.contains(logIndex) else { return "" }
        let log = session.exerciseLogs[logIndex]
        let sets = log.sets.count { $0.setType == .working }
        guard let range = prescribedRange(for: log) else {
            return "\(sets) set\(sets == 1 ? "" : "s")"
        }
        let span = range.min == range.max ? "\(range.min)" : "\(range.min)-\(range.max)"
        return "\(sets) × \(span)\(trackingMode(forExerciseId: log.exerciseId).tracksTime ? "s" : "")"
    }

    /// "Set 2 of 3", "Warm-up 1 of 2", "Drop set", "Failure set".
    func setTitle(exerciseLogIndex: Int, setIndex: Int) -> String {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return "" }
        let log = session.exerciseLogs[exerciseLogIndex]
        switch log.sets[setIndex].setType {
        case .dropSet: return "Drop set"
        case .failureSet: return "Failure set"
        case .warmUp, .working: return WorkoutActivityStateBuilder.setName(in: log, setIndex: setIndex)
        }
    }

    /// The panel's hint: "Edited" once the lifter changed a number,
    /// otherwise where the suggestion comes from and the target.
    func setHint(exerciseLogIndex: Int, setIndex: Int) -> String {
        guard let id = setId(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return "" }
        let input = setInputs[id] ?? SetInput()
        if !input.weight.isEmpty || !input.reps.isEmpty || !input.duration.isEmpty {
            return "Edited"
        }
        let log = session.exerciseLogs[exerciseLogIndex]
        let set = log.sets[setIndex]
        let tracksTime = trackingMode(forExerciseId: log.exerciseId).tracksTime
        var target = ""
        if set.setType == .working, let range = prescribedRange(for: log) {
            target = range.min == range.max
                ? "target \(range.min)\(tracksTime ? "s" : "")"
                : "target \(range.min) to \(range.max)\(tracksTime ? "s" : "")"
        }
        // A loaded lift with nothing to ghost is a first time: the lifter
        // picks the weight, the reps are the plan's.
        let ghost = ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        let needsWeight = trackingMode(forExerciseId: log.exerciseId).requiresWeight
        let lead = needsWeight && ghost.weight.isEmpty ? "Pick a starting weight" : "Suggested"
        return target.isEmpty ? lead : "\(lead), \(target)"
    }

    /// The toast line for a just-completed set: exercise finished, warm-ups
    /// done, or where a working set landed against its range. Nil for drop
    /// and failure sets and for sets with no prescription to judge.
    func feedbackMessage(exerciseLogIndex: Int, setIndex: Int, finishedExercise: Bool) -> String? {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return nil }
        let log = session.exerciseLogs[exerciseLogIndex]
        let set = log.sets[setIndex]
        let seed = session.id + set.id
        let mode = trackingMode(forExerciseId: log.exerciseId)
        let range = prescribedRange(for: log)

        if finishedExercise {
            let allHit = range != nil && log.sets.indices
                .filter { log.sets[$0].setType == .working }
                .allSatisfy { index in
                    setResult(exerciseLogIndex: exerciseLogIndex, setIndex: index)
                        .map(WorkoutFocus.isOnTarget) ?? false
                }
            return CoachVoice.exerciseFinished(exercise: log.exerciseName, allSetsHit: allHit, seed: seed)
        }

        switch set.setType {
        case .warmUp:
            let warmUpsLeft = log.sets.contains { $0.setType == .warmUp && !completedSetIds.contains($0.id) }
            return warmUpsLeft ? nil : CoachVoice.warmUpDone(seed: seed)
        case .working:
            guard let result = setResult(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex) else { return nil }
            let logged = WorkoutFocus.loggedDescription(
                weightKg: set.weightKg,
                reps: set.reps,
                heldSeconds: set.heldSeconds,
                tracksTime: mode.tracksTime,
                unit: unitSystem
            )
            let planned = plannedWeightKg(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                .flatMap { $0 > 0 ? $0.asWeight(unit: unitSystem) : nil }
            return CoachVoice.afterSet(result, logged: logged, planned: planned, seed: seed)
        case .dropSet, .failureSet:
            return nil
        }
    }

    /// Where a completed working set landed against its range and the
    /// weight the screen suggested. Nil with no prescription to judge.
    func setResult(exerciseLogIndex: Int, setIndex: Int) -> CoachVoice.SetResult? {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex),
              session.exerciseLogs[exerciseLogIndex].sets.indices.contains(setIndex) else { return nil }
        let log = session.exerciseLogs[exerciseLogIndex]
        guard let range = prescribedRange(for: log) else { return nil }
        let set = log.sets[setIndex]
        let mode = trackingMode(forExerciseId: log.exerciseId)
        return WorkoutFocus.setResult(
            value: mode.tracksTime ? set.heldSeconds : set.reps,
            min: range.min,
            max: range.max,
            loggedKg: set.weightKg,
            plannedKg: plannedWeightKg(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex),
            tracksTime: mode.tracksTime
        )
    }

    /// The weight the screen suggested for this set, in kg: the
    /// progression suggestion, else its ghost (last session's set). The
    /// suggestion comes first because a resumed session builds no ghost for
    /// a set already logged, and the ghost would then fall back to last
    /// session's weight. 0 for unloaded work with nothing suggested
    /// (bodyweight, bands); nil when a loaded lift had no suggestion (first
    /// time), so only reps are judged.
    func plannedWeightKg(exerciseLogIndex: Int, setIndex: Int) -> Double? {
        guard session.exerciseLogs.indices.contains(exerciseLogIndex) else { return nil }
        if let suggested = suggestion(for: session.exerciseLogs[exerciseLogIndex])?.suggestedWeight,
           suggested > 0 {
            return suggested
        }
        let ghost = ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        if let display = Double(ghost.weight), display > 0 {
            return UnitConversionService.convertToKg(display, from: unitSystem)
        }
        let mode = trackingMode(forExerciseId: session.exerciseLogs[exerciseLogIndex].exerciseId)
        return mode.requiresWeight ? nil : 0
    }

    /// Encouraging copy for the suggestion reasons the coach templates
    /// don't cover (stalls, holds, bodyweight, back to a recent best):
    /// what the lifter just did and exactly what moves them up.
    func progressionCopy(_ s: ProgressionSuggestion) -> String {
        let unit = unitSystem
        let unitLabel = UnitConversionService.weightLabel(for: unit)
        func weight(_ kg: Double) -> String {
            "\(UnitConversionService.convertWeight(kg, to: unit).formatted(decimals: 1)) \(unitLabel)"
        }
        func reps(_ values: [Int]) -> String {
            values.map(String.init).joined(separator: " · ")
        }
        func backToRecentBest(_ previousTopKg: Double) -> String? {
            guard s.suggestedWeight > previousTopKg + 0.001 else { return nil }
            return "back to **\(weight(s.suggestedWeight))**, your recent best"
        }
        let target = weight(s.suggestedWeight)

        switch s.reason {
        case .bodyweight:
            return "Hit **\(s.suggestedRepsMax)** reps to progress."
        case .hold(let bestSeconds, let targetSeconds):
            let best = Formatters.holdString(from: bestSeconds)
            let goal = Formatters.holdString(from: targetSeconds)
            if targetSeconds > s.suggestedRepsMax {
                return "Held \(best) last time. Add \(Constants.holdProgressionStepSeconds) seconds and go for **\(goal)**."
            }
            return "Held \(best) last time. Hold **\(goal)** to move up."
        case .increase:
            // More than one step up: the recent-best floor is pulling the
            // lifter back up after a light week.
            return "Back to **\(target)**, your recent best."
        case .holdNearTarget(let previousTopKg, let topReps, _),
             .holdRebuilding(let previousTopKg, let topReps, _):
            if let back = backToRecentBest(previousTopKg) {
                return "\(reps(topReps)) at \(weight(previousTopKg)) last time, so \(back)."
            }
            return "\(reps(topReps)) at \(target). Hit **\(s.suggestedRepsMax)** on your first set to move up."
        case .holdFloorMissed(let previousTopKg, let topReps, let bestReps):
            if let back = backToRecentBest(previousTopKg) {
                return "\(reps(topReps)) at \(weight(previousTopKg)) last time, so \(back)."
            }
            if bestReps >= s.suggestedRepsMax {
                return "Best set hit \(bestReps) at \(target). Keep every set at **\(s.suggestedRepsMin)** or more and you're up."
            }
            return "\(reps(topReps)) at \(target). Hit **\(s.suggestedRepsMax)** and keep every set at \(s.suggestedRepsMin) or more."
        case .stall(let stuckKg, let sessions):
            // A back-off probe, not an alarm; the stuck weight stays in view.
            return "\(sessions) sessions at \(weight(stuckKg)). Try **\(target)** and build back up."
        case .returning(_, let weeksAway):
            return "Back after \(weeksAway) weeks. **\(target)**, your last top weight. Own it again, then move up."
        case .newRepRange(let previousTopKg, let previousReps):
            return "New rep range. \(previousReps) at \(weight(previousTopKg)) last time, so start at **\(target)** for \(s.suggestedRepsMin)-\(s.suggestedRepsMax)."
        case .easyDay(_, let lighter):
            let span = s.suggestedRepsMin == s.suggestedRepsMax ? "\(s.suggestedRepsMax)" : "\(s.suggestedRepsMin)-\(s.suggestedRepsMax)"
            if lighter {
                return "Rough day, so **\(target)** for \(span), about \(Readiness.roughLoadPercent)% light. Clean reps, then go home."
            }
            return "Easy day. **\(target)** for \(span), nothing to prove."
        }
    }

    // MARK: - Group Info Helpers

    func groupIndex(for exerciseLogIndex: Int) -> Int? {
        exerciseGroupMap[exerciseLogIndex]
    }

    /// Log indices in a group, in render order. Bounded to logs that exist:
    /// the view feeds these straight into `session.exerciseLogs[...]`, and a
    /// removal can shrink the session between a map rebuild and the next
    /// layout pass.
    func exerciseLogIndices(forGroupIndex groupIndex: Int) -> [Int] {
        exerciseGroupMap
            .filter { $0.value == groupIndex && $0.key < session.exerciseLogs.count }
            .map(\.key)
            .sorted()
    }

    func isFirstInGroup(_ exerciseLogIndex: Int) -> Bool {
        guard let gi = exerciseGroupMap[exerciseLogIndex] else { return true }
        let indices = exerciseLogIndices(forGroupIndex: gi)
        return indices.first == exerciseLogIndex
    }

    func groupType(for exerciseLogIndex: Int) -> GroupType {
        guard let gi = exerciseGroupMap[exerciseLogIndex],
              gi < templateGroups.count else { return .straight }
        return templateGroups[gi].groupType
    }
}
