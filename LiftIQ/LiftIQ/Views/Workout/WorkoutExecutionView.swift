import SwiftUI

/// Focused workout mode: one exercise (or superset group) at a time, the
/// next set the biggest thing on screen. Finished exercises collapse to one
/// muted row, upcoming ones stay compact under Up next, and the rest timer
/// floats above the bottom edge. Which exercise is active, which set is
/// current and every coach line come from the view model.
struct WorkoutExecutionView: View {
    @Environment(AppDependencies.self) private var dependencies
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var viewModel: WorkoutExecutionViewModel

    @FocusState private var focusedSetField: SetFieldFocus?
    // Sticky for the session: a user who tucks the timer away wants it to
    // stay out of the way on later rests too.
    @State private var restTimerMinimized = false
    /// Device-local "Log RPE" (off by default); mirrored into the VM.
    @AppStorage(WorkoutPreferences.logRPEKey) private var logRPE = false

    private static let activeAnchor = "active-exercise"

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.liftBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                header
                progressBar

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: LiftLayout.space32) {
                            if viewModel.isResumedStale {
                                CoachBlock(
                                    headline: "Looks like this ran long.",
                                    message: "Finish will end it at your last set, not at the moment you noticed."
                                )
                            }

                            if viewModel.isLoading {
                                ProgressView()
                                    .tint(Color.liftAccent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, LiftLayout.space40)
                            } else {
                                focusedContent
                            }
                        }
                        .padding(.horizontal, LiftLayout.workoutMargin)
                        .padding(.top, LiftLayout.space16)
                        .padding(.bottom, restTimerBottomPadding)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: viewModel.isLoading) { _, isLoading in
                        // Deep link from a program day: open that exercise.
                        guard !isLoading, let target = viewModel.scrollToExerciseLogIndex else { return }
                        if let blockIndex = viewModel.exerciseBlocks.firstIndex(where: { $0.logIndices.contains(target) }) {
                            viewModel.activateBlock(at: blockIndex)
                        }
                        viewModel.scrollToExerciseLogIndex = nil
                    }
                    .onChange(of: viewModel.activeBlockIndex) { _, _ in
                        // A finished exercise collapses and the next one
                        // opens; bring it to the top.
                        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.9)) {
                            proxy.scrollTo(Self.activeAnchor, anchor: .top)
                        }
                    }
                }
            }

            if viewModel.restTimer.isActive {
                RestTimerView(
                    secondsRemaining: viewModel.restTimer.secondsRemaining,
                    totalSeconds: viewModel.restTimer.totalSeconds,
                    nextLabel: restNextLabel,
                    isMinimized: $restTimerMinimized,
                    onSkip: { viewModel.skipRestTimer() },
                    onAdjust: { viewModel.adjustRestTimer(by: $0) }
                )
                .padding(.bottom, LiftLayout.space12)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: viewModel.restTimer.isActive)
        .coachToast(message: $viewModel.coachMessage)
        // Attached once at screen level; attaching inside rows would
        // duplicate the toolbar per row.
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button {
                    if let target = previousFocusTarget {
                        focusedSetField = target
                    }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .disabled(previousFocusTarget == nil)
                .accessibilityLabel("Previous field")

                Button {
                    if let target = nextFocusTarget {
                        focusedSetField = target
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .disabled(nextFocusTarget == nil)
                .accessibilityLabel("Next field")

                Spacer()

                Button("Done") {
                    focusedSetField = nil
                }
            }
        }
        .sheet(isPresented: $viewModel.showingAIModify) {
            if let template = viewModel.workoutForAIModification {
                // Mid-workout edits offer both scopes: "Just this workout"
                // merges into the live session only, while "Entire plan"
                // saves the plan and then merges this session's day so the
                // change also applies to the workout in progress. Neither
                // path loses completed sets.
                AIModifySheet(
                    plan: viewModel.planForAIModification,
                    workout: template,
                    source: .workoutExecution,
                    appliesToLiveSession: true,
                    onApplyWorkout: { modified in
                        Task {
                            await viewModel.applyModifiedWorkout(modified)
                        }
                    },
                    onApplyPlan: { updatedPlan in
                        Task {
                            await viewModel.applyModifiedPlan(updatedPlan)
                        }
                    }
                )
                .environment(dependencies)
            }
        }
        .sheet(isPresented: $viewModel.showingExerciseSwap) {
            if let swapIndex = viewModel.swapTargetExerciseLogIndex,
               viewModel.session.exerciseLogs.indices.contains(swapIndex) {
                let currentExercise = viewModel.exerciseDetails[viewModel.session.exerciseLogs[swapIndex].exerciseId]
                ExerciseSwapSheet(
                    currentExercise: currentExercise,
                    candidates: viewModel.swapCandidates,
                    unitSystem: viewModel.unitSystem,
                    onSelect: { newExercise in
                        Task { await viewModel.swapExercise(newExercise: newExercise) }
                    },
                    onAvoid: { exercise in
                        Task {
                            await viewModel.setAvoided(exerciseId: exercise.id, avoided: true)
                            viewModel.requestSwap(exerciseLogIndex: swapIndex)
                        }
                    }
                )
            }
        }
        .alert("Couldn't Save", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .alert("Abandon Workout?", isPresented: $viewModel.showingAbandonConfirmation) {
            Button("Abandon", role: .destructive) {
                Task {
                    await viewModel.abandonWorkout()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your progress for this session will be lost.")
        }
        .fullScreenCover(isPresented: $viewModel.showingSummary) {
            WorkoutSummaryView(
                session: viewModel.session,
                sessionPRs: viewModel.sessionPRs,
                milestones: viewModel.milestones,
                coaching: viewModel.postWorkoutCoaching,
                celebration: viewModel.celebration,
                unitSystem: viewModel.unitSystem,
                onSaveMoodAndNotes: { mood, notes in
                    Task {
                        await viewModel.saveMoodAndNotes(mood: mood, notes: notes)
                    }
                },
                onDismiss: { dismiss() }
            )
        }
        .task {
            let profile = dependencies.authService.currentUser?.profile
            await viewModel.start(
                userUnitSystem: profile?.unitSystem ?? .metric,
                userDefaultRestSeconds: profile?.effectiveDefaultRestSeconds ?? 60,
                userRestOverride: profile?.defaultRestSeconds,
                weightIncrements: profile?.effectiveWeightIncrements ?? .standard,
                exercisePreferences: profile?.exercisePreferences ?? [:],
                activeEquipment: viewModel.session.activeEquipment(in: profile)
            )
            // Ask before the first rest timer needs it — the prompt landing
            // mid-set (and gating that set's notification) was the old flow.
            await RestTimerController.requestNotificationAuthorizationIfNeeded()
            // After the prompt, so a first-ever workout's reminder isn't
            // dropped by the settings check while permission is undecided.
            viewModel.scheduleSessionReminderIfNeeded()
        }
        .onChange(of: logRPE, initial: true) { _, isOn in
            viewModel.logsRPE = isOn
        }
        .onDisappear {
            viewModel.stopTimers()
        }
        .onChange(of: scenePhase) { _, phase in
            // Timers suspend in the background; re-derive from the wall clock
            // the moment the app is foregrounded again.
            if phase == .active {
                viewModel.refreshTimersFromWallClock()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: LiftLayout.space8) {
            Button {
                focusedSetField = nil
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(.body, weight: .semibold))
                    .foregroundStyle(Color.liftText)
                    .frame(width: LiftLayout.minTouchTarget, height: LiftLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Minimize workout")
            .accessibilityHint("The workout keeps running. Resume it from Today.")

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.session.workoutName)
                    .font(.hexDisplay(22, relativeTo: .headline))
                    .textCase(.uppercase)
                    .foregroundStyle(Color.liftText)
                    .lineLimit(1)
                Text("\(viewModel.elapsedFormatted) · \(viewModel.completedSetsCount) of \(viewModel.totalSetsCount) sets")
                    .hexStyle(.secondary)
                    .monospacedDigit()
                    .foregroundStyle(Color.liftTextMuted)
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: LiftLayout.space8)

            optionsMenu

            Button {
                focusedSetField = nil
                Task { await viewModel.finishWorkout() }
            } label: {
                Text("Finish")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.liftText)
                    .padding(.horizontal, LiftLayout.space16)
                    .frame(minHeight: LiftLayout.minTouchTarget)
                    .background(Capsule().fill(Color.liftSurfaceRaised))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ends the workout and shows the summary")
        }
        .padding(.leading, LiftLayout.workoutMargin - 12)
        .padding(.trailing, LiftLayout.workoutMargin)
        .padding(.vertical, LiftLayout.space8)
    }

    /// Units, Log RPE, Change today's workout, Abandon workout.
    private var optionsMenu: some View {
        Menu {
            Picker("Units", selection: $viewModel.unitSystem) {
                Text("lb").tag(UnitSystem.imperial)
                Text("kg").tag(UnitSystem.metric)
            }
            .pickerStyle(.menu)

            Toggle("Log RPE", isOn: $logRPE)

            if viewModel.workoutForAIModification != nil {
                Button {
                    focusedSetField = nil
                    viewModel.showingAIModify = true
                } label: {
                    Label("Change today's workout", systemImage: "slider.horizontal.3")
                }
            }

            Divider()

            Button(role: .destructive) {
                viewModel.showingAbandonConfirmation = true
            } label: {
                Label("Abandon workout", systemImage: "xmark.circle")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(Color.liftText)
                .frame(width: LiftLayout.minTouchTarget, height: LiftLayout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Workout options")
    }

    /// 3 pt accent bar on the line colour.
    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.liftLine)
                Rectangle()
                    .fill(Color.liftAccent)
                    .frame(width: geometry.size.width * viewModel.progressFraction)
            }
        }
        .frame(height: 3)
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: viewModel.progressFraction)
        .accessibilityElement()
        .accessibilityLabel("Workout progress")
        .accessibilityValue("\(viewModel.completedSetsCount) of \(viewModel.totalSetsCount) sets")
    }

    // MARK: - Focused content

    @ViewBuilder
    private var focusedContent: some View {
        let blocks = viewModel.exerciseBlocks
        let active = viewModel.activeBlockIndex
        let finished = blocks.indices.filter { $0 != active && viewModel.isFinished(blocks[$0]) }
        let upcoming = blocks.indices.filter { $0 != active && !viewModel.isFinished(blocks[$0]) }

        if !finished.isEmpty {
            VStack(spacing: 0) {
                ForEach(finished, id: \.self) { blockIndex in
                    ForEach(blocks[blockIndex].logIndices, id: \.self) { logIndex in
                        Button {
                            activate(blockIndex)
                        } label: {
                            finishedRow(logIndex)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        if let active, blocks.indices.contains(active) {
            activeBlockView(blocks[active])
                .id(Self.activeAnchor)
        } else {
            allDone
                .id(Self.activeAnchor)
        }

        if !upcoming.isEmpty {
            VStack(alignment: .leading, spacing: LiftLayout.space4) {
                SectionLabel("Up next", isLive: true)
                ForEach(upcoming, id: \.self) { blockIndex in
                    Button {
                        activate(blockIndex)
                    } label: {
                        upNextBlock(blocks[blockIndex])
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Makes this the active exercise")
                }
            }
        }
    }

    private func activate(_ blockIndex: Int) {
        focusedSetField = nil
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85)) {
            viewModel.activateBlock(at: blockIndex)
        }
    }

    private func activeBlockView(_ block: WorkoutFocus.Block) -> some View {
        let current = viewModel.currentSetRef
        let members = block.logIndices.filter { viewModel.session.exerciseLogs.indices.contains($0) }
        return VStack(alignment: .leading, spacing: LiftLayout.space32) {
            ForEach(members, id: \.self) { logIndex in
                // In a superset the member whose turn it is gets the panel;
                // a finished block reopened shows its first member in full.
                let isCurrent = current.map { $0.logIndex == logIndex } ?? (logIndex == members.first)
                ExerciseCardView(
                    viewModel: viewModel,
                    exerciseLogIndex: logIndex,
                    isCurrent: isCurrent,
                    focusedField: $focusedSetField
                )
            }
        }
    }

    /// Orange check, name, and what was logged. Tapping reopens it.
    private func finishedRow(_ logIndex: Int) -> some View {
        let name = viewModel.session.exerciseLogs.indices.contains(logIndex)
            ? viewModel.session.exerciseLogs[logIndex].exerciseName : ""
        let summary = viewModel.loggedSummary(forLogIndex: logIndex)
        return VStack(spacing: 0) {
            HStack(spacing: LiftLayout.space12) {
                Image(systemName: "checkmark")
                    .font(.system(.subheadline, weight: .bold))
                    .foregroundStyle(Color.liftAccent)
                Text(name)
                    .hexStyle(.body)
                    .foregroundStyle(Color.liftTextMuted)
                    .lineLimit(1)
                Spacer(minLength: LiftLayout.space8)
                Text(summary)
                    .hexStyle(.secondary)
                    .monospacedDigit()
                    .foregroundStyle(Color.liftTextMuted)
                    .lineLimit(1)
            }
            .frame(minHeight: LiftLayout.minTouchTarget)
            Hairline()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), done, \(summary)")
        .accessibilityHint("Reopens this exercise")
    }

    /// Compact rows; a thin secondary bar ties a superset together.
    private func upNextBlock(_ block: WorkoutFocus.Block) -> some View {
        let members = block.logIndices.filter { viewModel.session.exerciseLogs.indices.contains($0) }
        return HStack(spacing: LiftLayout.space12) {
            if block.isGrouped {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.liftSecondary)
                    .frame(width: 2)
                    .padding(.vertical, LiftLayout.space8)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 0) {
                ForEach(members, id: \.self) { logIndex in
                    HexListRow(
                        number: "\(logIndex + 1)",
                        title: viewModel.session.exerciseLogs[logIndex].exerciseName,
                        detail: viewModel.prescriptionSummary(forLogIndex: logIndex)
                    )
                }
            }
        }
        .contentShape(Rectangle())
    }

    private var allDone: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space16) {
            SectionLabel("All sets logged", isLive: true)
            Text("That's the lot.")
                .hexStyle(.displayL)
                .foregroundStyle(Color.liftText)
            Text("Finish whenever you're ready. Tap an exercise above to add a set.")
                .hexStyle(.body)
                .foregroundStyle(Color.liftTextMuted)
                .fixedSize(horizontal: false, vertical: true)
            Button("Finish workout") {
                Task { await viewModel.finishWorkout() }
            }
            .buttonStyle(.liftFilled)
        }
    }

    // MARK: - Helpers

    private var restTimerBottomPadding: CGFloat {
        guard viewModel.restTimer.isActive else { return LiftLayout.space40 }
        return restTimerMinimized ? 96 : 180
    }

    /// "Next: Set 2 of 3, Bench Press" for the rest bar.
    private var restNextLabel: String? {
        guard let ref = viewModel.currentSetRef,
              viewModel.session.exerciseLogs.indices.contains(ref.logIndex) else { return nil }
        let name = viewModel.session.exerciseLogs[ref.logIndex].exerciseName
        return "Next: \(viewModel.setTitle(exerciseLogIndex: ref.logIndex, setIndex: ref.setIndex)), \(name)"
    }

    // MARK: - Keyboard Focus Navigation

    // Only the current set has fields now: weight, then reps (or seconds).

    private var previousFocusTarget: SetFieldFocus? {
        guard let focused = focusedSetField, focused.field != .weight,
              viewModel.showsWeight(exerciseLogIndex: focused.exerciseLogIndex, setIndex: focused.setIndex)
        else { return nil }
        return SetFieldFocus(exerciseLogIndex: focused.exerciseLogIndex, setIndex: focused.setIndex, field: .weight)
    }

    private var nextFocusTarget: SetFieldFocus? {
        guard let focused = focusedSetField, focused.field == .weight else { return nil }
        return SetFieldFocus(exerciseLogIndex: focused.exerciseLogIndex, setIndex: focused.setIndex, field: .reps)
    }
}

// MARK: - Set Field Focus

/// Identifies a single input field within the workout's set rows so a single
/// `@FocusState` at the screen level can drive the keyboard focus chain.
struct SetFieldFocus: Hashable {
    enum Field: Hashable {
        case weight, reps, rpe
    }

    let exerciseLogIndex: Int
    let setIndex: Int
    let field: Field

    // Navigation is kept as pure helpers over the session's exercise logs so
    // the chain can be exercised in tests without a view hierarchy.

    /// Next field in the chain: weight → reps → rpe (working sets only) →
    /// next set's weight, then the next exercise's first set. `nil` at the end.
    static func next(after current: SetFieldFocus, in exerciseLogs: [ExerciseLog]) -> SetFieldFocus? {
        guard exerciseLogs.indices.contains(current.exerciseLogIndex),
              exerciseLogs[current.exerciseLogIndex].sets.indices.contains(current.setIndex) else { return nil }

        let set = exerciseLogs[current.exerciseLogIndex].sets[current.setIndex]
        switch current.field {
        case .weight:
            return SetFieldFocus(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex, field: .reps)
        case .reps where set.setType == .working:
            // Non-working sets don't render an RPE field, so skip it.
            return SetFieldFocus(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex, field: .rpe)
        case .reps, .rpe:
            return firstField(after: current, in: exerciseLogs)
        }
    }

    /// Mirror of `next(after:in:)`. `nil` at the very first field.
    static func previous(before current: SetFieldFocus, in exerciseLogs: [ExerciseLog]) -> SetFieldFocus? {
        guard exerciseLogs.indices.contains(current.exerciseLogIndex),
              exerciseLogs[current.exerciseLogIndex].sets.indices.contains(current.setIndex) else { return nil }

        switch current.field {
        case .rpe:
            return SetFieldFocus(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex, field: .reps)
        case .reps:
            return SetFieldFocus(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex, field: .weight)
        case .weight:
            return lastField(before: current, in: exerciseLogs)
        }
    }

    /// First field of the following set, rolling over to the next exercise
    /// that has sets.
    private static func firstField(after current: SetFieldFocus, in exerciseLogs: [ExerciseLog]) -> SetFieldFocus? {
        if current.setIndex + 1 < exerciseLogs[current.exerciseLogIndex].sets.count {
            return SetFieldFocus(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex + 1, field: .weight)
        }
        for logIndex in (current.exerciseLogIndex + 1)..<exerciseLogs.count where !exerciseLogs[logIndex].sets.isEmpty {
            return SetFieldFocus(exerciseLogIndex: logIndex, setIndex: 0, field: .weight)
        }
        return nil
    }

    /// Last field of the preceding set, rolling back to the previous exercise
    /// that has sets.
    private static func lastField(before current: SetFieldFocus, in exerciseLogs: [ExerciseLog]) -> SetFieldFocus? {
        if current.setIndex > 0 {
            return lastField(exerciseLogIndex: current.exerciseLogIndex, setIndex: current.setIndex - 1, in: exerciseLogs)
        }
        for logIndex in stride(from: current.exerciseLogIndex - 1, through: 0, by: -1) where !exerciseLogs[logIndex].sets.isEmpty {
            return lastField(exerciseLogIndex: logIndex, setIndex: exerciseLogs[logIndex].sets.count - 1, in: exerciseLogs)
        }
        return nil
    }

    private static func lastField(exerciseLogIndex: Int, setIndex: Int, in exerciseLogs: [ExerciseLog]) -> SetFieldFocus {
        let setType = exerciseLogs[exerciseLogIndex].sets[setIndex].setType
        return SetFieldFocus(
            exerciseLogIndex: exerciseLogIndex,
            setIndex: setIndex,
            field: setType == .working ? .rpe : .reps
        )
    }
}
