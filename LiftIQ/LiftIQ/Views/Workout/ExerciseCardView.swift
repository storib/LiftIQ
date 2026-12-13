import SwiftUI

/// The active exercise in workout mode: "Exercise 2 of 6" label and today's
/// change, the name in Display L, one coach line about last time, the set
/// table and — when this exercise owns the current set — the current-set
/// panel with Swap / Form & video / Note, then a "More" row (add or remove
/// a set, remove the exercise).
///
/// Inside a superset every member renders here; the one whose turn it is
/// is `isCurrent` and gets the panel, its partner shows compact.
struct ExerciseCardView: View {
    @Bindable var viewModel: WorkoutExecutionViewModel
    let exerciseLogIndex: Int
    let isCurrent: Bool
    var focusedField: FocusState<SetFieldFocus?>.Binding

    @State private var showingGuidance = false
    @State private var showingNote = false
    @State private var showingRemoveConfirmation = false

    /// Nil when the index no longer addresses a log — a removal shrinks
    /// `exerciseLogs` while SwiftUI may still render the outgoing row, and a
    /// resumed session can outlive part of the template it was built from.
    /// Reading it as an optional keeps that a blank row instead of a trap.
    private var exerciseLog: ExerciseLog? {
        let logs = viewModel.session.exerciseLogs
        return logs.indices.contains(exerciseLogIndex) ? logs[exerciseLogIndex] : nil
    }

    private var exerciseDetail: Exercise? {
        exerciseLog.flatMap { viewModel.exerciseDetails[$0.exerciseId] }
    }

    /// How this exercise is measured — drives the columns, which number the
    /// panel shows, and whether Complete needs a weight.
    private var trackingMode: TrackingMode {
        exerciseDetail?.effectiveTrackingMode ?? .weightAndReps
    }

    var body: some View {
        if let exerciseLog {
            content(exerciseLog)
        }
    }

    private func content(_ log: ExerciseLog) -> some View {
        let current = viewModel.currentSetRef
        let ownsCurrentSet = current?.logIndex == exerciseLogIndex

        return VStack(alignment: .leading, spacing: LiftLayout.space16) {
            header(log)
            setTable(log, currentSetIndex: ownsCurrentSet ? current?.setIndex : nil)

            if isCurrent {
                if ownsCurrentSet, let setIndex = current?.setIndex {
                    CurrentSetPanel(
                        viewModel: viewModel,
                        exerciseLogIndex: exerciseLogIndex,
                        setIndex: setIndex,
                        trackingMode: trackingMode,
                        focusedField: focusedField
                    ) {
                        quietActions
                    }
                } else {
                    quietActions
                }
                moreRow(log)
            }
        }
        .sheet(isPresented: $showingGuidance) {
            if let exerciseDetail {
                ScrollView {
                    ExerciseGuidanceView(
                        exercise: exerciseDetail,
                        note: viewModel.exercisePreferences[exerciseDetail.id]?.note,
                        onSaveNote: { note in
                            Task { await viewModel.setNote(exerciseId: exerciseDetail.id, note: note) }
                        },
                        isAvoided: viewModel.exercisePreferences[exerciseDetail.id]?.isAvoided ?? false,
                        onToggleAvoid: { avoided in
                            Task { await viewModel.setAvoided(exerciseId: exerciseDetail.id, avoided: avoided) }
                        }
                    )
                    .padding(LiftLayout.workoutMargin)
                    .padding(.top, LiftLayout.space16)
                }
                .hexSheet()
            }
        }
        .sheet(isPresented: $showingNote) {
            ExerciseNoteSheet(
                exerciseName: log.exerciseName,
                initialNote: viewModel.exercisePreferences[log.exerciseId]?.note ?? "",
                onSave: { note in
                    Task { await viewModel.setNote(exerciseId: log.exerciseId, note: note) }
                }
            )
        }
        .confirmationDialog(
            "Remove \(log.exerciseName)?",
            isPresented: $showingRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Just for today", role: .destructive) {
                Task {
                    await viewModel.removeExercise(exerciseLogIndex: exerciseLogIndex, scope: .session)
                }
            }
            if viewModel.canRemoveFromPlan(exerciseLogIndex: exerciseLogIndex) {
                Button("Remove from my plan", role: .destructive) {
                    Task {
                        await viewModel.removeExercise(exerciseLogIndex: exerciseLogIndex, scope: .plan)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removeMessage)
        }
    }

    // MARK: - Header

    private func header(_ log: ExerciseLog) -> some View {
        VStack(alignment: .leading, spacing: LiftLayout.space8) {
            HStack(alignment: .firstTextBaseline, spacing: LiftLayout.space8) {
                SectionLabel(viewModel.positionLabel(forLogIndex: exerciseLogIndex))
                Spacer(minLength: LiftLayout.space8)
                if let change = viewModel.todayChangeLabel(forLogIndex: exerciseLogIndex) {
                    Label(change, systemImage: "arrow.up")
                        .font(.system(.footnote, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
            }

            Text(log.exerciseName)
                .hexStyle(isCurrent ? .displayL : .displayM)
                .foregroundStyle(isCurrent ? Color.liftText : Color.liftTextMuted)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if isCurrent, let line = viewModel.coachLine(forLogIndex: exerciseLogIndex) {
                CoachText(line)
            }

            if let note = viewModel.exercisePreferences[log.exerciseId]?.note, !note.isEmpty {
                Label(note, systemImage: "note.text")
                    .hexStyle(.secondary)
                    .foregroundStyle(Color.liftTextMuted)
                    .lineLimit(2)
                    .accessibilityLabel("Your note: \(note)")
            }
        }
    }

    // MARK: - Set table

    private func setTable(_ log: ExerciseLog, currentSetIndex: Int?) -> some View {
        let showsWeightColumn = trackingMode.requiresWeight || log.sets.contains { set in
            set.weightKg > 0 || !(viewModel.setInputs[set.id]?.weight ?? "").isEmpty
        }
        return VStack(spacing: 0) {
            HStack(spacing: LiftLayout.space12) {
                Text("Set")
                    .frame(width: 56, alignment: .leading)
                if showsWeightColumn {
                    Text(UnitConversionService.weightLabel(for: viewModel.unitSystem))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(trackingMode.tracksTime ? "Seconds" : "Reps")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
                    .frame(width: LiftLayout.minTouchTarget)
            }
            .hexStyle(.label)
            .foregroundStyle(Color.liftTextMuted)
            .accessibilityHidden(true)
            .padding(.bottom, LiftLayout.space4)

            ForEach(Array(log.sets.enumerated()), id: \.element.id) { setIndex, setLog in
                let state = rowState(setLog, setIndex: setIndex, currentSetIndex: currentSetIndex)
                SetRowView(
                    setType: setLog.setType,
                    setNumber: setLog.setNumber,
                    weightText: showsWeightColumn ? weightText(setLog, setIndex: setIndex, state: state) : nil,
                    valueText: valueText(setLog, setIndex: setIndex, state: state),
                    state: state,
                    isPersonalRecord: setLog.isPersonalRecord,
                    valueUnit: trackingMode.tracksTime ? "seconds" : "reps",
                    onSelect: {
                        viewModel.selectSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                    },
                    onToggleComplete: {
                        Task {
                            if state == .done {
                                await viewModel.uncompleteSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                            } else {
                                await viewModel.completeSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                            }
                        }
                    },
                    onSetTypeChange: { newType in
                        viewModel.updateSetType(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, newType: newType)
                    }
                )
                Hairline()
            }
        }
    }

    private func rowState(_ setLog: SetLog, setIndex: Int, currentSetIndex: Int?) -> SetRowView.RowState {
        if viewModel.completedSetIds.contains(setLog.id) { return .done }
        return setIndex == currentSetIndex ? .current : .upcoming
    }

    /// Done rows show what was logged; open rows what the field holds,
    /// typed first, then the suggestion.
    private func weightText(_ setLog: SetLog, setIndex: Int, state: SetRowView.RowState) -> String {
        let display: Double
        if state == .done {
            display = UnitConversionService.convertWeight(setLog.weightKg, to: viewModel.unitSystem)
        } else {
            let typed = viewModel.setInputs[setLog.id]?.weight ?? ""
            let shown = typed.isEmpty
                ? viewModel.ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex).weight
                : typed
            display = Double(shown) ?? 0
        }
        if display > 0 { return display.formatted(decimals: 1) }
        // Unloaded movements: "BW" for bodyweight, a dash for band work.
        if !trackingMode.requiresWeight, exerciseDetail?.isBodyweight == true { return "BW" }
        return "\u{2014}"
    }

    private func valueText(_ setLog: SetLog, setIndex: Int, state: SetRowView.RowState) -> String {
        if state == .done {
            return trackingMode.tracksTime ? Formatters.holdString(from: setLog.heldSeconds) : "\(setLog.reps)"
        }
        let typed = viewModel.setInputs[setLog.id] ?? SetInput()
        let ghost = viewModel.ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        let shown = trackingMode.tracksTime
            ? (typed.duration.isEmpty ? ghost.duration : typed.duration)
            : (typed.reps.isEmpty ? ghost.reps : typed.reps)
        // Future working sets show the target range rather than one number.
        if state == .upcoming, setLog.setType == .working,
           let range = viewModel.prescribedRange(forExerciseId: exerciseLog?.exerciseId ?? ""),
           typed.reps.isEmpty, typed.duration.isEmpty {
            let span = range.min == range.max ? "\(range.min)" : "\(range.min)\u{2013}\(range.max)"
            return trackingMode.tracksTime ? "\(span)s" : span
        }
        if shown.isEmpty { return "\u{2014}" }
        return trackingMode.tracksTime ? "\(shown)s" : shown
    }

    // MARK: - Actions

    private var quietActions: some View {
        QuietActionRow {
            Button("Swap") {
                viewModel.requestSwap(exerciseLogIndex: exerciseLogIndex)
            }
            .accessibilityLabel("Swap exercise")
            Button("Form & video") {
                showingGuidance = true
            }
            .disabled(exerciseDetail == nil)
            Button("Note") {
                showingNote = true
            }
            .accessibilityLabel("Exercise note")
        }
    }

    private func moreRow(_ log: ExerciseLog) -> some View {
        Menu {
            Button {
                viewModel.addSet(exerciseLogIndex: exerciseLogIndex)
            } label: {
                Label("Add a set", systemImage: "plus")
            }
            if log.sets.count > 1 {
                Button {
                    Task {
                        await viewModel.removeSet(exerciseLogIndex: exerciseLogIndex, setIndex: log.sets.count - 1)
                    }
                } label: {
                    Label("Remove last set", systemImage: "minus")
                }
            }
            if viewModel.session.exerciseLogs.count > 1 {
                Button(role: .destructive) {
                    showingRemoveConfirmation = true
                } label: {
                    Label("Remove exercise", systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: LiftLayout.space4) {
                Text("More")
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(Color.liftTextMuted)
            .frame(maxWidth: .infinity, minHeight: LiftLayout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("More options for \(log.exerciseName)")
    }

    /// Spells out both halves of the choice: what today loses either way,
    /// and that the plan keeps prescribing this exercise unless the
    /// permanent option is taken.
    private var removeMessage: String {
        var lines: [String] = []
        if completedSetCount > 0 {
            lines.append(
                "This deletes \(completedSetCount) completed set"
                + "\(completedSetCount == 1 ? "" : "s") and any PRs they earned."
            )
        }
        if viewModel.canRemoveFromPlan(exerciseLogIndex: exerciseLogIndex) {
            lines.append("\"Just for today\" leaves your saved plan alone; \"Remove from my plan\" also drops it from this workout day for good.")
        } else {
            lines.append("Removes this exercise from the current workout.")
        }
        return lines.joined(separator: " ")
    }

    private var completedSetCount: Int {
        exerciseLog?.sets.count { viewModel.completedSetIds.contains($0.id) } ?? 0
    }
}

// MARK: - Note sheet

/// "My notes" for an exercise: seat height, grip, cues. Saved to the
/// profile through the view model's memory seam.
private struct ExerciseNoteSheet: View {
    let exerciseName: String
    let initialNote: String
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HexSheet(title: "Note") {
            Text(exerciseName)
                .hexStyle(.secondary)
                .foregroundStyle(Color.liftTextMuted)
            TextField("Seat height, grip, cues", text: $draft, axis: .vertical)
                .lineLimit(3...6)
                .focused($isFocused)
                .padding(LiftLayout.space12)
                .background(Color.liftSurface)
                .clipShape(RoundedRectangle(cornerRadius: LiftLayout.controlRadius))
            Button("Save note") {
                let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                onSave(trimmed.isEmpty ? nil : trimmed)
                dismiss()
            }
            .buttonStyle(.liftFilled)
            if !initialNote.isEmpty {
                Button(role: .destructive) {
                    onSave(nil)
                    dismiss()
                } label: {
                    Text("Clear note")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.liftDanger)
                        .frame(maxWidth: .infinity, minHeight: LiftLayout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .onAppear {
            draft = initialNote
            isFocused = true
        }
        .presentationDetents([.medium, .large])
        .hexSheet()
    }
}
