import SwiftUI

// MARK: - Set table row

/// One row of the set table: label, weight, reps (or seconds), status ring.
/// Done rows are muted with a filled check, the current row is accent,
/// future rows are dimmed and show the target. Values arrive formatted —
/// the card works out what each state shows.
struct SetRowView: View {
    enum RowState {
        case done
        case current
        case upcoming
    }

    let setType: SetType
    let setNumber: Int
    /// Nil hides the weight column (bodyweight/band work with no load).
    let weightText: String?
    let valueText: String
    let state: RowState
    let isPersonalRecord: Bool
    /// "reps" or "seconds", for VoiceOver.
    let valueUnit: String
    let onSelect: () -> Void
    let onToggleComplete: () -> Void
    let onSetTypeChange: (SetType) -> Void

    var body: some View {
        HStack(spacing: LiftLayout.space12) {
            Menu {
                ForEach(SetType.allCases) { type in
                    Button {
                        onSetTypeChange(type)
                    } label: {
                        if type == setType {
                            Label(type.displayName, systemImage: "checkmark")
                        } else {
                            Text(type.displayName)
                        }
                    }
                }
            } label: {
                Text(label)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 56, alignment: .leading)
                    .frame(minHeight: LiftLayout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(accessibilityName), set type")
            .accessibilityHint("Changes whether this is a warm-up, working, drop or failure set")

            if let weightText {
                Text(weightText)
                    .hexStyle(.numeralM)
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(valueText)
                .hexStyle(.numeralM)
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onToggleComplete) {
                Image(systemName: ringIcon)
                    .font(.title3)
                    .foregroundStyle(ringColor)
                    .frame(width: LiftLayout.minTouchTarget, height: LiftLayout.minTouchTarget, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state == .done ? "Mark \(accessibilityName) incomplete" : "Complete \(accessibilityName)")
            .accessibilityValue(accessibilityValue)
        }
        .frame(minHeight: LiftLayout.minTouchTarget)
        .contentShape(Rectangle())
        .onTapGesture {
            if state == .upcoming { onSelect() }
        }
        .opacity(state == .upcoming ? 0.55 : 1)
        .animation(.easeOut(duration: 0.3), value: state)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Log this set next") {
            if state == .upcoming { onSelect() }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var label: String {
        switch setType {
        case .warmUp: return "W\(setNumber)"
        case .dropSet: return "Drop"
        case .failureSet: return "Failure"
        case .working: return "\(setNumber)"
        }
    }

    private var accessibilityName: String {
        switch setType {
        case .warmUp: return "warm-up \(setNumber)"
        case .dropSet: return "drop set"
        case .failureSet: return "failure set"
        case .working: return "set \(setNumber)"
        }
    }

    private var accessibilityValue: String {
        let figures = [weightText, "\(valueText) \(valueUnit)"].compactMap { $0 }.joined(separator: ", ")
        switch state {
        case .done: return isPersonalRecord ? "Completed, personal record, \(figures)" : "Completed, \(figures)"
        case .current: return "Up now, \(figures)"
        case .upcoming: return "Target \(figures)"
        }
    }

    private var labelColor: Color {
        switch state {
        case .current: return Color.accentColor
        case .done, .upcoming: return Color.liftTextMuted
        }
    }

    private var valueColor: Color {
        switch state {
        case .current: return Color.accentColor
        case .done, .upcoming: return Color.liftTextMuted
        }
    }

    private var ringIcon: String {
        guard state == .done else { return "circle" }
        return isPersonalRecord ? "star.circle.fill" : "checkmark.circle.fill"
    }

    private var ringColor: Color {
        switch state {
        case .done, .current: return Color.accentColor
        case .upcoming: return Color.liftLine
        }
    }
}

// MARK: - Current-set panel

/// The next set, made the biggest thing on screen: title and hint, weight
/// and reps (or seconds) in Numeral XL with round steppers, the optional RPE
/// row, Complete set, then the quiet actions passed in.
///
/// Suggested numbers are the ghost layer (`ghostInput`) in accent; once the
/// lifter types or steps, the value is theirs (`setInputs`) and turns to
/// text. Complete set adopts whatever is shown, exactly like ✓ always has.
struct CurrentSetPanel<Actions: View>: View {
    @Bindable var viewModel: WorkoutExecutionViewModel
    let exerciseLogIndex: Int
    let setIndex: Int
    let trackingMode: TrackingMode
    var focusedField: FocusState<SetFieldFocus?>.Binding
    @ViewBuilder var actions: Actions

    private var setLog: SetLog? {
        let logs = viewModel.session.exerciseLogs
        guard logs.indices.contains(exerciseLogIndex),
              logs[exerciseLogIndex].sets.indices.contains(setIndex) else { return nil }
        return logs[exerciseLogIndex].sets[setIndex]
    }

    var body: some View {
        if let setLog {
            panel(setLog)
        }
    }

    private func panel(_ setLog: SetLog) -> some View {
        let ghost = viewModel.ghostInput(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        let hint = viewModel.setHint(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        let showsWeight = viewModel.showsWeight(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
        let unitLabel = UnitConversionService.weightLabel(for: viewModel.unitSystem)

        return VStack(alignment: .leading, spacing: LiftLayout.space24) {
            VStack(alignment: .leading, spacing: LiftLayout.space4) {
                Text(viewModel.setTitle(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex))
                    .font(.system(.body, weight: .bold))
                    .foregroundStyle(Color.liftText)
                Text(hint)
                    .hexStyle(.secondary)
                    .foregroundStyle(hint == "Edited" ? Color.liftText : Color.liftTextMuted)
            }

            HStack(alignment: .top, spacing: LiftLayout.space16) {
                if showsWeight {
                    numberColumn(
                        field: .weight,
                        text: $viewModel.setInputs[setId: setLog.id].weight,
                        ghost: ghost.weight,
                        unit: trackingMode.requiresWeight ? unitLabel : "\(unitLabel) added",
                        keyboard: .decimalPad,
                        name: trackingMode.requiresWeight ? "Weight" : "Added weight",
                        step: { viewModel.stepWeight(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, direction: $0) }
                    )
                }
                if trackingMode.tracksTime {
                    numberColumn(
                        field: .reps,
                        text: $viewModel.setInputs[setId: setLog.id].duration,
                        ghost: ghost.duration,
                        unit: "seconds",
                        keyboard: .numberPad,
                        name: "Seconds held",
                        step: { viewModel.stepDuration(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, direction: $0) }
                    )
                } else {
                    numberColumn(
                        field: .reps,
                        text: $viewModel.setInputs[setId: setLog.id].reps,
                        ghost: ghost.reps,
                        unit: "reps",
                        keyboard: .numberPad,
                        name: "Reps",
                        step: { viewModel.stepReps(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, direction: $0) }
                    )
                }
            }

            if !showsWeight {
                // Bodyweight and band work: no weight column until the
                // lifter adds load (dip belt, vest).
                Button("+ Add load") {
                    Haptics.selection()
                    viewModel.stepWeight(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, direction: 1)
                }
                .buttonStyle(.quietAction)
                .frame(maxWidth: .infinity)
                .accessibilityHint("Adds weight on top of bodyweight")
            }

            if viewModel.logsRPE {
                rpeRow(setLog)
            }

            VStack(spacing: LiftLayout.space8) {
                Button(trackingMode.tracksTime ? "Complete hold" : "Complete set") {
                    focusedField.wrappedValue = nil
                    Task {
                        await viewModel.completeSet(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                    }
                }
                .buttonStyle(.liftFilled)
                .accessibilityHint("Logs the numbers shown")

                actions
            }
        }
        .padding(LiftLayout.blockPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.liftSurface)
        .clipShape(RoundedRectangle(cornerRadius: LiftLayout.panelRadius))
    }

    // MARK: Numbers

    private func numberColumn(
        field: SetFieldFocus.Field,
        text: Binding<String>,
        ghost: String,
        unit: String,
        keyboard: UIKeyboardType,
        name: String,
        step: @escaping (Int) -> Void
    ) -> some View {
        let target = SetFieldFocus(exerciseLogIndex: exerciseLogIndex, setIndex: setIndex, field: field)
        let isEmpty = text.wrappedValue.isEmpty
        return VStack(spacing: LiftLayout.space8) {
            ZStack {
                if isEmpty {
                    // The coach's suggestion: accent means "tap Complete to
                    // accept it".
                    Text(ghost.isEmpty ? "\u{2013}" : ghost)
                        .hexStyle(.numeralXL)
                        .foregroundStyle(ghost.isEmpty ? Color.liftTextMuted : Color.accentColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .contentTransition(.numericText())
                        .accessibilityHidden(true)
                }
                TextField("", text: text)
                    .keyboardType(keyboard)
                    .hexStyle(.numeralXL)
                    .foregroundStyle(Color.liftText)
                    .multilineTextAlignment(.center)
                    .focused(focusedField, equals: target)
                    .accessibilityLabel(name)
                    .accessibilityValue(isEmpty ? (ghost.isEmpty ? "Empty" : "\(ghost), suggested") : text.wrappedValue)
            }
            .frame(maxWidth: .infinity, minHeight: 84)
            .contentShape(Rectangle())
            .onTapGesture { focusedField.wrappedValue = target }

            Text(unit)
                .hexStyle(.secondary)
                .foregroundStyle(Color.liftTextMuted)

            HStack(spacing: LiftLayout.space12) {
                stepperButton(systemImage: "minus", label: "Less \(name.lowercased())") { step(-1) }
                stepperButton(systemImage: "plus", label: "More \(name.lowercased())") { step(1) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func stepperButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Image(systemName: systemImage)
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(Color.liftText)
                .frame(width: LiftLayout.minTouchTarget, height: LiftLayout.minTouchTarget)
                .overlay(Circle().strokeBorder(Color.liftLine, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: RPE

    private func rpeRow(_ setLog: SetLog) -> some View {
        let current = Double(viewModel.setInputs[setLog.id]?.rpe ?? "").map { Int($0.rounded()) }
        return VStack(alignment: .leading, spacing: LiftLayout.space8) {
            Text("RPE, optional")
                .hexStyle(.label)
                .foregroundStyle(Color.liftTextMuted)
            HStack(spacing: LiftLayout.space8) {
                ForEach(WorkoutPreferences.rpeOptions, id: \.self) { value in
                    let selected = current == value
                    Button {
                        Haptics.selection()
                        viewModel.setRPE(value, exerciseLogIndex: exerciseLogIndex, setIndex: setIndex)
                    } label: {
                        Text("\(value)")
                            .hexStyle(.numeralM)
                            .foregroundStyle(selected ? Color.liftBackground : Color.liftText)
                            .frame(width: LiftLayout.minTouchTarget, height: LiftLayout.minTouchTarget)
                            .background(Circle().fill(selected ? Color.liftSecondary : Color.clear))
                            .overlay(Circle().strokeBorder(selected ? Color.clear : Color.liftLine, lineWidth: 1))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("RPE \(value)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
