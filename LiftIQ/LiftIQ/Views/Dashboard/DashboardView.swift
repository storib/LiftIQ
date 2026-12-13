import SwiftUI

/// Today (Hexbar spec, "Today screen"). Answers three questions in three
/// seconds: what am I doing today, what changed since last time, and where
/// do I tap to start. Top to bottom: greeting, block progress, hero, one
/// coach block, Start with quiet actions, this week, one progress highlight.
/// Stats and recent activity live on the Progress tab.
struct DashboardView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel = DashboardViewModel()
    @State private var workoutExecutionVM: WorkoutExecutionViewModel?
    @State private var healthError: String?
    @State private var showDiscardConfirmation = false
    @State private var weeklyCheckIn = WeeklyCheckInViewModel()
    @State private var adaptRequest: WorkoutAdaptationKind?
    @State private var showingAdjust = false
    /// An adapt option picked in the Adjust sheet; presented once that sheet
    /// is gone, since SwiftUI shows one sheet at a time.
    @State private var pendingAdapt: WorkoutAdaptationKind?
    @State private var showingExercises = false
    /// The weekly check-in's quiet row, when today's change holds the slot.
    @State private var showingCheckIn = false
    /// Accessory swaps offered when a block ends and the lifter keeps going.
    @State private var rotationProposal: ExerciseRotation.Proposal?

    private var unitSystem: UnitSystem {
        dependencies.authService.currentUser?.profile.unitSystem ?? .imperial
    }

    /// The in-progress session, while it isn't already on screen.
    private var activeSession: WorkoutSession? {
        guard workoutExecutionVM == nil else { return nil }
        return dependencies.workoutService.activeSession
    }

    private func startTodayWorkout(_ workout: WorkoutTemplate) {
        guard let userId = dependencies.authService.currentUserId else { return }
        let vm = WorkoutExecutionViewModel(
            template: workout,
            userId: userId,
            planId: dependencies.workoutService.activePlan?.id,
            workoutService: dependencies.workoutService,
            exerciseService: dependencies.exerciseService,
            progressService: dependencies.progressService,
            progressionService: dependencies.progressionService,
            startSource: "dashboard",
            betaEvents: dependencies.betaEvents,
            liveActivity: dependencies.liveActivityController,
            memory: dependencies.memoryService
        )
        // The session carries the adaptation so the beta can see which ones
        // get used; the dashboard drops it once the workout is underway.
        if let adapted = viewModel.adaptedWorkout, adapted.template.id == workout.id {
            vm.applyPreStartAdaptation(adapted)
            viewModel.revertAdaptation()
        }
        workoutExecutionVM = vm
    }

    /// The catalog and rest settings the adapt engines read, for re-applying
    /// a readiness check-in under a replaced adaptation.
    private var adaptContext: WorkoutAdapter.Context {
        let profile = dependencies.authService.currentUser?.profile
        return WorkoutAdapter.Context(
            exercises: Dictionary(dependencies.exerciseService.exercises.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            preferences: profile?.exercisePreferences ?? [:],
            userRestOverride: profile?.defaultRestSeconds,
            defaultRestSeconds: profile?.effectiveDefaultRestSeconds ?? 60
        )
    }

    private func adaptedSummary(_ adapted: AdaptedWorkout) -> String {
        let count = adapted.changes.count
        let changes = "\(count) change\(count == 1 ? "" : "s")"
        if adapted.record.kind != .readiness, let level = adapted.record.readiness?.level, level > .ready {
            // Stacked on a readiness check-in: say so, the load rules still apply.
            let base = adapted.record.kind == .shortOnTime ? "~\(adapted.minutesAfter) min" : "adjusted"
            return "\(level == .rough ? "Rough" : "Easy") day · \(base) · \(changes)"
        }
        switch adapted.record.kind {
        case .shortOnTime: return "Adjusted to ~\(adapted.minutesAfter) min · \(changes)"
        case .equipmentBusy: return "Adjusted for busy equipment · \(changes)"
        case .differentGym: return "Adjusted for a different gym · \(changes)"
        case .readiness:
            return adapted.record.readiness?.level == .rough
                ? "Rough day · lighter, \(changes)"
                : "Easy day · no increases, \(changes)"
        }
    }

    private func prepareWeeklyCheckIn() {
        weeklyCheckIn.prepare(
            userId: dependencies.authService.currentUserId,
            sessions: viewModel.completedSessions,
            plan: dependencies.workoutService.activePlan,
            profile: dependencies.authService.currentUser?.profile,
            unitSystem: unitSystem
        )
    }

    /// Both switch-it-up choices restart the card's clock; only an accepted
    /// AI edit also re-points Up Next, since only it changed the program.
    private func dismissRefresh(_ plan: WorkoutPlan, modified: Bool) async {
        do {
            if modified {
                try await viewModel.applyRefreshedProgram(
                    plan: plan, workoutService: dependencies.workoutService
                )
            } else {
                try await viewModel.keepProgram(
                    plan: plan, workoutService: dependencies.workoutService
                )
            }
        } catch {
            viewModel.repairError = "Couldn't save that: \(error.localizedDescription)"
        }
    }

    private func keepGoing(_ plan: WorkoutPlan) async {
        do {
            try await viewModel.startNextBlock(plan: plan, workoutService: dependencies.workoutService)
        } catch {
            viewModel.repairError = "Couldn't start the next block: \(error.localizedDescription)"
        }
    }

    /// Keep going at a block's end: offer fresh accessories when the lifter's
    /// Program Variety rotates and there's something worth rotating, else
    /// start the next block exactly as before.
    private func keepGoingFromBlockReview(_ plan: WorkoutPlan) async {
        let proposal = await viewModel.rotationProposal(
            plan: plan,
            profile: dependencies.authService.currentUser?.profile,
            exerciseService: dependencies.exerciseService
        )
        guard !proposal.swaps.isEmpty else {
            if proposal.variety != .consistent {
                let reason = dependencies.exerciseService.exercises.isEmpty ? "catalog" : "none_eligible"
                dependencies.betaEvents.log("block_rotation_action", ["action": "skipped", "offered": 0, "reason": reason])
            }
            await keepGoing(plan)
            return
        }
        dependencies.betaEvents.log("block_rotation_action", ["action": "shown", "offered": proposal.swaps.count])
        rotationProposal = proposal
    }

    private func resume(_ session: WorkoutSession) {
        workoutExecutionVM = WorkoutExecutionViewModel(
            existingSession: session,
            workoutService: dependencies.workoutService,
            exerciseService: dependencies.exerciseService,
            progressService: dependencies.progressService,
            progressionService: dependencies.progressionService,
            betaEvents: dependencies.betaEvents,
            liveActivity: dependencies.liveActivityController,
            memory: dependencies.memoryService
        )
    }

    private func finishStale() async {
        guard let userId = dependencies.authService.currentUserId else { return }
        await viewModel.finishStaleSessionAtLastSet(
            workoutService: dependencies.workoutService,
            healthKitService: dependencies.healthKitService,
            userId: userId,
            liveActivity: dependencies.liveActivityController
        )
    }

    private func discardStale() async {
        guard let userId = dependencies.authService.currentUserId else { return }
        await viewModel.discardStaleSession(
            workoutService: dependencies.workoutService,
            healthKitService: dependencies.healthKitService,
            userId: userId,
            liveActivity: dependencies.liveActivityController
        )
    }

    // MARK: Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LiftLayout.sectionGap) {
                VStack(alignment: .leading, spacing: LiftLayout.space24) {
                    greetingLine
                    if activeSession == nil, let progress = viewModel.blockProgress, !progress.isComplete {
                        blockProgressView(progress)
                    }
                }

                if let session = activeSession {
                    activeSessionSection(session)
                } else if let workout = viewModel.effectiveTodayWorkout {
                    VStack(alignment: .leading, spacing: LiftLayout.space24) {
                        hero(workout)
                        coachSlot
                        startSection(workout)
                    }
                } else if dependencies.workoutService.activePlan == nil && !viewModel.isLoading {
                    noProgram
                } else {
                    coachSlot
                }

                thisWeek

                if let highlight = viewModel.progressHighlight {
                    progressHighlight(highlight)
                }
            }
            .padding(.horizontal, LiftLayout.screenMargin)
            .padding(.vertical, LiftLayout.space16)
        }
        .defaultScrollAnchor(designPreviewScrollAnchor)
        .background(Color.liftBackground)
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Today")
        .refreshable {
            await reloadDashboard()
        }
        .confirmationDialog("Discard this workout?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
            Button("Discard Workout", role: .destructive) {
                Task { await discardStale() }
            }
        } message: {
            Text("Its sets and any records they set will be removed.")
        }
        .alert("Apple Health", isPresented: Binding(
            get: { healthError != nil },
            set: { if !$0 { healthError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(healthError ?? "")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { viewModel.repairError != nil },
            set: { if !$0 { viewModel.repairError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.repairError ?? "")
        }
        .sheet(isPresented: $showingAdjust, onDismiss: {
            if let kind = pendingAdapt {
                pendingAdapt = nil
                adaptRequest = kind
            }
        }) {
            adjustSheet
        }
        .sheet(item: $adaptRequest) { kind in
            if let base = viewModel.adaptationBase(for: kind, context: adaptContext),
               let profile = dependencies.authService.currentUser?.profile,
               let userId = dependencies.authService.currentUserId {
                AdaptPreviewSheet(
                    viewModel: AdaptWorkoutViewModel(
                        kind: kind,
                        template: base.template,
                        profile: profile,
                        userId: userId,
                        exerciseService: dependencies.exerciseService,
                        workoutService: dependencies.workoutService,
                        aiService: dependencies.aiService,
                        memory: dependencies.memoryService,
                        betaEvents: dependencies.betaEvents
                    ),
                    buildsOnEarlier: base.stacksOn != nil,
                    onAccept: { adapted in viewModel.acceptAdaptation(adapted, stackedOn: base.stacksOn) }
                )
                .environment(dependencies)
            }
        }
        .sheet(item: $rotationProposal) { proposal in
            RotationPreviewSheet(
                proposal: proposal,
                nextBlockNumber: proposal.plan.effectiveBlockNumber + 1,
                onRotate: { rotated, taken in
                    dependencies.betaEvents.log("block_rotation_action", [
                        "action": "rotated", "offered": proposal.swaps.count, "taken": taken,
                    ])
                    Task { await keepGoing(rotated) }
                },
                onKeep: {
                    dependencies.betaEvents.log("block_rotation_action", ["action": "kept", "offered": proposal.swaps.count])
                    Task { await keepGoing(proposal.plan) }
                },
                onCancel: {
                    dependencies.betaEvents.log("block_rotation_action", ["action": "cancelled", "offered": proposal.swaps.count])
                }
            )
        }
        .fullScreenCover(item: $workoutExecutionVM) { vm in
            WorkoutExecutionView(viewModel: vm)
                .environment(dependencies)
        }
        .task {
            #if DEBUG
            if let seed = DesignPreview.dashboardSeed {
                viewModel = seed
                return
            }
            #endif
            await reloadDashboard()
        }
        .onChange(of: scenePhase) { _, phase in
            // A session that crossed the threshold while the app was in the
            // background must show the repair actions the moment we're back.
            if phase == .active {
                viewModel.refreshStaleness(workoutService: dependencies.workoutService)
            }
        }
        .task(id: dependencies.workoutService.activeSession?.id) {
            // Same for the threshold passing while the dashboard stays on
            // screen: sleep until then, re-evaluate. Cancelled automatically
            // when the active session changes or the view goes away.
            guard let wait = viewModel.secondsUntilStale(workoutService: dependencies.workoutService) else { return }
            try? await Task.sleep(nanoseconds: UInt64((wait + 1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            viewModel.refreshStaleness(workoutService: dependencies.workoutService)
        }
    }

    // MARK: Greeting and block

    private var greetingLine: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .hexStyle(.secondary)
                    .foregroundStyle(Color.liftTextMuted)
                Text(greetingText)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.liftText)
            }
            Spacer(minLength: LiftLayout.space8)
            if viewModel.weekStreak > 0 {
                Label("\(viewModel.weekStreak) wk", systemImage: "flame.fill")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(Color.liftAccent)
                    .accessibilityLabel("\(viewModel.weekStreak) week training streak")
            }
        }
    }

    private var greetingText: String {
        let greeting = TodayPlan.greeting(at: Date())
        guard let name = dependencies.authService.currentUser?.displayName
            .split(separator: " ").first, !name.isEmpty else { return greeting }
        return "\(greeting), \(name)"
    }

    /// "Week 3 of 6 · 2 of 4 this week" over one segment per week.
    private func blockProgressView(_ progress: BlockProgress) -> some View {
        let perWeek = max(1, progress.workoutsPerWeek)
        let doneThisWeek = progress.completedSessions % perWeek
        return VStack(alignment: .leading, spacing: LiftLayout.space8) {
            SectionLabel("Week \(progress.currentWeek) of \(progress.weekCount) · \(doneThisWeek) of \(perWeek) this week")
            HStack(spacing: 4) {
                ForEach(1...max(1, progress.weekCount), id: \.self) { week in
                    Capsule()
                        .fill(segmentColor(week: week, current: progress.currentWeek))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func segmentColor(week: Int, current: Int) -> Color {
        if week < current { return .liftAccent }
        if week == current { return Color.liftAccent.opacity(0.45) }
        return .liftLine
    }

    // MARK: Hero

    private func hero(_ workout: WorkoutTemplate) -> some View {
        let adapted = viewModel.adaptedWorkout.flatMap { $0.template.id == workout.id ? $0 : nil }
        let minutes = adapted?.minutesAfter ?? workout.estimatedDurationMinutes
        return VStack(alignment: .leading, spacing: LiftLayout.space8) {
            SectionLabel("Up next")
            Text(workout.name)
                .hexStyle(.displayXL)
                .foregroundStyle(Color.liftText)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Text(TodayPlan.heroLine(workout, minutes: minutes))
                .hexStyle(.body)
                .foregroundStyle(Color.liftText)
            if !workout.targetMuscleGroups.isEmpty {
                Text(workout.targetMuscleGroups.map(\.displayName).joined(separator: ", "))
                    .hexStyle(.secondary)
                    .foregroundStyle(Color.liftTextMuted)
            }
            if let adapted {
                HStack(spacing: LiftLayout.space12) {
                    Text(adaptedSummary(adapted))
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.liftAccent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Button("Undo") { viewModel.revertAdaptation() }
                        .buttonStyle(.quietAction)
                        .accessibilityLabel("Undo today's adjustment")
                }
            }
        }
    }

    // MARK: Coach slot

    @ViewBuilder
    private var coachSlot: some View {
        let plan = dependencies.workoutService.activePlan
        switch currentCoachSlot {
        case .blockReview:
            if let review = viewModel.blockReview, let plan {
                BlockReviewCard(
                    review: review,
                    plan: plan,
                    onKeepGoing: {
                        dependencies.betaEvents.log("block_review_action", ["action": "keep"])
                        Task { await keepGoingFromBlockReview(plan) }
                    },
                    onPlanModified: { modified in
                        dependencies.betaEvents.log("block_review_action", ["action": "tweak"])
                        Task { await keepGoing(modified) }
                    },
                    onAction: { action in dependencies.betaEvents.log("block_review_action", ["action": action]) }
                )
            }
        case .programRefresh:
            if let refresh = viewModel.programRefresh, let plan {
                ProgramRefreshCard(
                    refresh: refresh,
                    plan: plan,
                    onKeepGoing: {
                        dependencies.betaEvents.log("program_refresh_action", ["action": "keep"])
                        Task { await dismissRefresh(plan, modified: false) }
                    },
                    onPlanModified: { modified in
                        dependencies.betaEvents.log("program_refresh_action", ["action": "tweak"])
                        Task { await dismissRefresh(modified, modified: true) }
                    },
                    onAction: { action in
                        dependencies.betaEvents.log("program_refresh_action", ["action": action])
                    }
                )
            }
        case .coachSuggestion:
            if let suggestion = viewModel.coachSuggestion, let plan,
               let userId = dependencies.authService.currentUserId {
                CoachSuggestionCard(
                    suggestion: suggestion,
                    plan: plan,
                    onPlanModified: { modified in
                        dependencies.betaEvents.log("coach_suggestion_action", ["action": "applied", "lifts": suggestion.lifts.count])
                        viewModel.applyCoachSuggestion(plan: modified, userId: userId, workoutService: dependencies.workoutService)
                    },
                    onDismiss: {
                        dependencies.betaEvents.log("coach_suggestion_action", ["action": "dismiss", "lifts": suggestion.lifts.count])
                        viewModel.dismissCoachSuggestion(userId: userId)
                    },
                    onAction: { action in
                        dependencies.betaEvents.log("coach_suggestion_action", ["action": action, "lifts": suggestion.lifts.count])
                    }
                )
            }
        case .roughDays(let count):
            CoachBlock(
                headline: "\(count) rough days in two weeks.",
                message: "That's a pattern, not a bad day. A lighter week, an earlier night or a shorter program might pay off more than grinding through."
            ) {
                HStack {
                    Button("Got it") {
                        dependencies.betaEvents.log("rough_days_nudge", ["action": "dismiss", "count": count])
                        if let userId = dependencies.authService.currentUserId {
                            viewModel.dismissRoughDays(userId: userId)
                        }
                    }
                    .buttonStyle(.quietAction)
                    Spacer(minLength: 0)
                }
            }
        case .weeklyCheckIn:
            WeeklyCheckInCard(viewModel: weeklyCheckIn)
        case .progressionChange(let change):
            progressionCoach(change)
        case .deload:
            CoachBlock(
                headline: "Deload week.",
                message: "Optional, but smart: keep the weights and cut a set or two. Recovery is training too, just quieter."
            )
        case .none:
            EmptyView()
        }
    }

    private var currentCoachSlot: TodayPlan.CoachSlot {
        viewModel.coachSlot(weeklyCheckInVisible: weeklyCheckIn.state != .hidden)
    }

    /// The default coach line: today's weight increase.
    private func progressionCoach(_ change: PlanSlotSuggestion) -> some View {
        let name = exerciseName(change.planned.exerciseId)
        let newKg = change.suggestion.suggestedWeight
        let newWeight = newKg.asWeight(unit: unitSystem)
        var headline = "\(name) goes up."
        var message: String
        if case .increase(let previousTopKg) = change.suggestion.reason {
            let increment = dependencies.authService.currentUser?.profile.effectiveWeightIncrements
                .increment(for: dependencies.exerciseService.exercises.first { $0.id == change.planned.exerciseId })
                ?? WeightIncrements.standard.increment(for: nil)
            if newKg > previousTopKg + increment + 0.001 {
                // The recent-best floor, not a bump: after a light session the
                // suggestion returns to what the lifter recently handled.
                // A 20 kg "bump" with a joke is the wrong message.
                headline = "Back to \(newWeight) on \(name)."
                message = "Back to **\(newWeight)**, your recent best. Last time at \(previousTopKg.asWeight(unit: unitSystem)) was a light one."
            } else {
                headline = "Up \((newKg - previousTopKg).asWeight(unit: unitSystem)) on \(name)."
                message = CoachVoice.weightUp(
                    exercise: name,
                    earnedWith: "the top of the range at \(previousTopKg.asWeight(unit: unitSystem))",
                    newWeight: newWeight,
                    seed: change.planned.id + newWeight
                )
            }
        } else {
            message = "Today it's **\(newWeight)** on \(name)."
        }
        let others = viewModel.todaysIncreases.count - 1
        if others > 0 {
            message += " \(others) more lift\(others == 1 ? "" : "s") go\(others == 1 ? "es" : "") up too."
        }
        return CoachBlock(headline: headline, message: message)
    }

    private func exerciseName(_ id: String) -> String {
        dependencies.exerciseService.exercises.first { $0.id == id }?.name ?? "This lift"
    }

    // MARK: Start

    private func startSection(_ workout: WorkoutTemplate) -> some View {
        VStack(spacing: LiftLayout.space8) {
            Button("Start workout") { startTodayWorkout(workout) }
                .buttonStyle(.liftFilled)
            QuietActionRow {
                Button("Adjust workout") { showingAdjust = true }
                Button(showingExercises ? "Hide exercises" : "View exercises") {
                    withAnimation(.easeOut(duration: 0.2)) { showingExercises.toggle() }
                }
            }
            if showingExercises {
                exerciseList(workout)
                    .transition(.opacity)
            }
        }
    }

    /// Number, exercise, sets × reps and today's weight. A weight that went
    /// up is in accent with an up arrow.
    private func exerciseList(_ workout: WorkoutTemplate) -> some View {
        let planned = workout.exerciseGroups.flatMap(\.exercises)
        let weights = TodayPlan.suggestedWeights(in: viewModel.todaysSlotSuggestions, dayId: workout.id)
        let increased = Set(viewModel.todaysIncreases.map(\.planned.id))
        // In a deload week todaysIncreases is empty, so nothing is arrowed.
        return VStack(spacing: 0) {
            ForEach(Array(planned.enumerated()), id: \.element.id) { index, item in
                HexListRow(
                    number: "\(index + 1)",
                    title: exerciseName(item.exerciseId),
                    detail: setsAndReps(item),
                    showsHairline: index < planned.count - 1
                ) {
                    if let kg = weights[item.id] {
                        let isUp = increased.contains(item.id)
                        HStack(spacing: 4) {
                            if isUp {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.bold))
                                    .accessibilityLabel("Up today")
                            }
                            Text(kg.asWeight(unit: unitSystem))
                                .hexStyle(.numeralM)
                        }
                        .foregroundStyle(isUp ? Color.liftAccent : Color.liftText)
                    }
                }
            }
        }
        .padding(.top, LiftLayout.space8)
    }

    private func setsAndReps(_ item: PlannedExercise) -> String {
        let reps = item.repsMin == item.repsMax ? "\(item.repsMax)" : "\(item.repsMin)-\(item.repsMax)"
        return "\(item.sets) × \(reps)"
    }

    // MARK: Adjust sheet

    private var adjustSheet: some View {
        let lastMinutes = UserDefaults.standard.object(forKey: AdaptWorkoutViewModel.lastMinutesKey) as? Int ?? 30
        let plan = dependencies.workoutService.activePlan
        return ScrollView {
            HexSheet(title: "Adjust workout") {
                VStack(spacing: 0) {
                    HexSheetRow(title: "I have \(lastMinutes) min", systemImage: "clock",
                                detail: "Trim it to fit, first lift untouched") { pickAdapt(.shortOnTime) }
                    HexSheetRow(title: "Equipment is busy", systemImage: "arrow.triangle.2.circlepath",
                                detail: "Swap in something that works the same muscles") { pickAdapt(.equipmentBusy) }
                    HexSheetRow(title: "Somewhere else", systemImage: "mappin.and.ellipse",
                                detail: "Fit today to another gym's equipment") { pickAdapt(.differentGym) }
                    HexSheetRow(title: "Feeling beat up", systemImage: "battery.25percent",
                                detail: "Three quick questions, then an easier day") { pickAdapt(.readiness) }
                }
                if let plan, plan.workouts.count > 1 {
                    SectionLabel("Change day")
                        .padding(.top, LiftLayout.space8)
                    VStack(spacing: 0) {
                        ForEach(plan.workouts) { template in
                            HexSheetRow(
                                title: template.name,
                                systemImage: template.id == viewModel.todayWorkout?.id ? "checkmark" : nil,
                                detail: "Day \(template.dayNumber)"
                            ) {
                                viewModel.selectWorkout(template)
                                showingAdjust = false
                            }
                        }
                    }
                }
            }
            .padding(.bottom, LiftLayout.space24)
        }
        .presentationDetents([.medium, .large])
        .hexSheet()
    }

    private func pickAdapt(_ kind: WorkoutAdaptationKind) {
        pendingAdapt = kind
        showingAdjust = false
    }

    // MARK: Active session

    /// An in-progress session takes over the hero: IN PROGRESS, Resume, and
    /// for one that ran long, a coach block offering to end it at the last set.
    private func activeSessionSection(_ session: WorkoutSession) -> some View {
        let isStale = viewModel.staleSession?.id == session.id
        return VStack(alignment: .leading, spacing: LiftLayout.space24) {
            VStack(alignment: .leading, spacing: LiftLayout.space8) {
                SectionLabel("In progress", isLive: true)
                Text(session.workoutName)
                    .hexStyle(.displayXL)
                    .foregroundStyle(Color.liftText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                Text(activeSubtitle(session))
                    .hexStyle(.body)
                    .foregroundStyle(Color.liftTextMuted)
            }
            if isStale {
                CoachBlock(
                    headline: "Looks like this ran long.",
                    message: session.lastCompletedSetAt != nil
                        ? "Finish will end it at your last set, so the time on record is the time you actually lifted."
                        : "No sets logged yet. Resume if you're still at it, or discard it."
                )
            }
            VStack(spacing: LiftLayout.space8) {
                // After hours, finishing at the last set is the likely right
                // call (the coach block says so), so it takes the primary.
                if isStale && session.lastCompletedSetAt != nil {
                    Button("Finish at last set") { Task { await finishStale() } }
                        .buttonStyle(.liftFilled)
                } else {
                    Button("Resume workout") { resume(session) }
                        .buttonStyle(.liftFilled)
                }
                QuietActionRow {
                    if isStale && session.lastCompletedSetAt != nil {
                        Button("Resume") { resume(session) }
                    }
                    if isStale {
                        Button("Discard", role: .destructive) { showDiscardConfirmation = true }
                            .buttonStyle(QuietActionButtonStyle(color: .liftDanger))
                    }
                }
                .disabled(viewModel.isRepairing)
            }
        }
    }

    private func activeSubtitle(_ session: WorkoutSession) -> String {
        let elapsed = Formatters.durationString(from: Int(Date().timeIntervalSince(session.startedAt)))
        guard let lastSet = session.lastCompletedSetAt else { return "Started \(elapsed) ago · no sets logged" }
        return "Started \(elapsed) ago · last set \(lastSet.formatted(date: .omitted, time: .shortened))"
    }

    // MARK: No program

    private var noProgram: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space16) {
            SectionLabel("Up next")
            Text("No program yet.")
                .hexStyle(.displayL)
                .foregroundStyle(Color.liftText)
            Text("Pick one from the templates and Today fills itself in.")
                .hexStyle(.bodyL)
                .foregroundStyle(Color.liftTextMuted)
            NavigationLink {
                TemplateBrowserView()
            } label: {
                Text("Browse programs")
            }
            .buttonStyle(.liftFilled)
        }
    }

    // MARK: This week

    private var thisWeek: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space12) {
            HStack {
                SectionLabel("This week")
                Spacer()
                NavigationLink {
                    WorkoutHistoryView()
                } label: {
                    Image(systemName: "calendar")
                        .foregroundStyle(Color.liftTextMuted)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Open workout history")
            }
            HStack(spacing: 0) {
                ForEach(viewModel.weekDays, id: \.self) { day in
                    weekDayButton(day)
                }
            }
            selectedDaySummary
            if weeklyCheckIn.state != .hidden && currentCoachSlot != .weeklyCheckIn {
                Button(showingCheckIn ? "Hide weekly check-in" : "Weekly check-in") {
                    withAnimation(.easeOut(duration: 0.2)) { showingCheckIn.toggle() }
                }
                .buttonStyle(QuietActionButtonStyle(color: .liftAccent))
                if showingCheckIn {
                    WeeklyCheckInCard(viewModel: weeklyCheckIn)
                        .transition(.opacity)
                }
            }
        }
    }

    private func weekDayButton(_ day: Date) -> some View {
        let isSelected = Calendar.current.isDate(day, inSameDayAs: viewModel.selectedDate)
        let hasSession = viewModel.hasSession(on: day, in: dependencies.workoutService.recentSessions)
        let hasExternalActivity = viewModel.hasExternalActivity(on: day)

        return Button {
            viewModel.selectedDate = day
        } label: {
            VStack(spacing: LiftLayout.space8) {
                Text(day, format: .dateTime.weekday(.narrow))
                    .font(.system(.subheadline, weight: isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? Color.liftText : Color.liftTextMuted)
                dayDot(hasSession: hasSession, isToday: day.isToday, hasExternal: hasExternalActivity)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: LiftLayout.controlRadius)
                        .fill(Color.liftSurface)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue([hasSession ? "Workout" : nil, hasExternalActivity ? "Health activity" : nil]
            .compactMap { $0 }
            .joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Filled orange: a workout. Orange ring: today. Muted ring: Apple
    /// Health activity. A short line: nothing logged.
    @ViewBuilder
    private func dayDot(hasSession: Bool, isToday: Bool, hasExternal: Bool) -> some View {
        Group {
            if hasSession {
                Circle().fill(Color.liftAccent)
            } else if isToday {
                Circle().strokeBorder(Color.liftAccent, lineWidth: 1.5)
            } else if hasExternal {
                Circle().strokeBorder(Color.liftTextMuted, lineWidth: 1.5)
            } else {
                Capsule().fill(Color.liftLine).frame(height: 2)
            }
        }
        .frame(width: 8, height: 8)
    }

    @ViewBuilder
    private var selectedDaySummary: some View {
        let sessions = viewModel.sessions(
            on: viewModel.selectedDate,
            from: dependencies.workoutService.recentSessions
        )
        let activities = viewModel.activities(on: viewModel.selectedDate)

        let offersHealth = dependencies.healthKitService.isAvailable
            && !dependencies.healthKitService.isActivityImportEnabled

        VStack(alignment: .leading, spacing: 0) {
            if sessions.isEmpty && activities.isEmpty {
                HStack(spacing: LiftLayout.space8) {
                    Text(viewModel.selectedDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.liftText)
                    Text(viewModel.selectedDate > Date() ? "Nothing here yet" : "Rest day")
                        .hexStyle(.secondary)
                        .foregroundStyle(Color.liftTextMuted)
                        .lineLimit(1)
                    Spacer(minLength: LiftLayout.space8)
                    if offersHealth { healthButton(compact: true) }
                }
                .frame(minHeight: 44)
            } else {
                ForEach(sessions) { session in
                    NavigationLink {
                        SessionDetailView(session: session)
                    } label: {
                        DayWorkoutRow(session: session, unitSystem: unitSystem)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(activities) { activity in
                    ExternalActivityRow(activity: activity, unitSystem: unitSystem)
                }
                if offersHealth { healthButton(compact: false) }
            }
        }
    }

    private func healthButton(compact: Bool) -> some View {
        Button {
            Task { await connectAppleHealth() }
        } label: {
            Label(compact ? "Apple Health" : "Show Apple Health activity", systemImage: "heart.text.square")
                .font(.system(.subheadline, weight: .medium))
                .foregroundStyle(Color.liftTextMuted)
                .lineLimit(1)
                .frame(minHeight: 44)
        }
        .accessibilityLabel("Show Apple Health activity")
    }

    // MARK: Progress highlight

    /// A trend only when `StrengthTrend` is confident; otherwise the best
    /// set lately, a fact (see `ProgressHighlight`).
    @ViewBuilder
    private func progressHighlight(_ highlight: ProgressHighlight) -> some View {
        switch highlight.kind {
        case .progressing(let annualRate):
            VStack(alignment: .leading, spacing: LiftLayout.space8) {
                SectionLabel("Progress")
                HStack(alignment: .bottom, spacing: LiftLayout.space16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(highlight.exerciseName)
                            .hexStyle(.body)
                            .foregroundStyle(Color.liftText)
                        Text(highlight.latestKg.asWeight(unit: unitSystem))
                            .hexStyle(.numeralM)
                            .foregroundStyle(Color.liftText)
                        Text("Estimated max trending up, about +\(Int((annualRate * 100).rounded()))% a year")
                            .font(.system(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.liftAccent)
                    }
                    Spacer(minLength: 0)
                    Sparkline(values: highlight.series)
                        .stroke(Color.liftAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(width: 96, height: 40)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
        case .bestSet(let weightKg, let reps):
            VStack(alignment: .leading, spacing: LiftLayout.space8) {
                SectionLabel(viewModel.blockProgress == nil ? "Best set lately" : "Best set this block")
                Text(highlight.exerciseName)
                    .hexStyle(.body)
                    .foregroundStyle(Color.liftText)
                Text("\(weightKg.asWeight(unit: unitSystem)) × \(reps)")
                    .hexStyle(.numeralM)
                    .foregroundStyle(Color.liftText)
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Loading

    /// Lets the debug design harness screenshot the bottom of the Dashboard.
    private var designPreviewScrollAnchor: UnitPoint? {
        #if DEBUG
        return DesignPreview.isActive && DesignPreview.scrollsToBottom ? .bottom : nil
        #else
        return nil
        #endif
    }

    private func reloadDashboard() async {
        guard let userId = dependencies.authService.currentUserId else { return }
        await viewModel.load(
            workoutService: dependencies.workoutService,
            healthKitService: dependencies.healthKitService,
            userId: userId,
            progressService: dependencies.progressService,
            liveActivity: dependencies.liveActivityController,
            profile: dependencies.authService.currentUser?.profile,
            progressionService: dependencies.progressionService,
            exercises: Dictionary(
                uniqueKeysWithValues: dependencies.exerciseService.exercises.map { ($0.id, $0) }
            )
        )
        prepareWeeklyCheckIn()
    }

    private func connectAppleHealth() async {
        do {
            try await dependencies.healthKitService.enableActivityImport()
            await reloadDashboard()
        } catch {
            healthError = error.localizedDescription
        }
    }
}

/// A small trend line through `values`, scaled to fill its frame.
private struct Sparkline: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, let low = values.min(), let high = values.max() else { return path }
        let span = max(high - low, 0.0001)
        let step = rect.width / CGFloat(values.count - 1)
        for (index, value) in values.enumerated() {
            let point = CGPoint(
                x: rect.minX + CGFloat(index) * step,
                y: rect.maxY - CGFloat((value - low) / span) * rect.height
            )
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

private struct DayWorkoutRow: View {
    let session: WorkoutSession
    let unitSystem: UnitSystem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "dumbbell.fill")
                .foregroundStyle(Color.liftAccent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.workoutName)
                    .font(.subheadline.weight(.semibold))
                Text("Hexbar · \(Formatters.durationString(from: session.durationSeconds))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(UnitConversionService.convertWeight(session.totalVolumeKg, to: unitSystem))) \(UnitConversionService.weightLabel(for: unitSystem))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

private struct ExternalActivityRow: View {
    let activity: ExternalActivity
    let unitSystem: UnitSystem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: activity.kind.systemImage)
                .foregroundStyle(Color.liftSuccess)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.kind.displayName)
                    .font(.subheadline.weight(.semibold))
                Text(detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(activity.startedAt.formatted(date: .omitted, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var detailText: String {
        var parts = [activity.sourceName, Formatters.durationString(from: activity.durationSeconds)]
        if let meters = activity.distanceMeters, meters > 0 {
            if unitSystem == .imperial {
                parts.append(String(format: "%.1f mi", meters / 1_609.344))
            } else {
                parts.append(String(format: "%.1f km", meters / 1_000))
            }
        }
        if let calories = activity.activeEnergyKilocalories, calories > 0 {
            parts.append("\(Int(calories)) cal")
        }
        return parts.joined(separator: " · ")
    }
}

