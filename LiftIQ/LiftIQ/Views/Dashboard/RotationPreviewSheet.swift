import SwiftUI

/// Shown from the block review's Keep going when the lifter's Program
/// Variety rotates accessories. Lists each proposed swap with its reason;
/// every swap can be switched off. Nothing changes until Rotate and start.
struct RotationPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let proposal: ExerciseRotation.Proposal
    let nextBlockNumber: Int
    let onRotate: (WorkoutPlan, Int) -> Void
    let onKeep: () -> Void
    let onCancel: () -> Void

    @State private var selected: Set<String>

    init(
        proposal: ExerciseRotation.Proposal,
        nextBlockNumber: Int,
        onRotate: @escaping (WorkoutPlan, Int) -> Void,
        onKeep: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.proposal = proposal
        self.nextBlockNumber = nextBlockNumber
        self.onRotate = onRotate
        self.onKeep = onKeep
        self.onCancel = onCancel
        _selected = State(initialValue: Set(proposal.swaps.map(\.slotId)))
    }

    private struct DaySwaps: Identifiable {
        let id: String
        let name: String
        let swaps: [ExerciseRotation.Swap]
    }

    /// Days in plan order, each with its swaps.
    private var days: [DaySwaps] {
        var order: [String] = []
        var byDay: [String: [ExerciseRotation.Swap]] = [:]
        for swap in proposal.swaps {
            if byDay[swap.dayId] == nil { order.append(swap.dayId) }
            byDay[swap.dayId, default: []].append(swap)
        }
        return order.compactMap { id in
            guard let swaps = byDay[id], let first = swaps.first else { return nil }
            return DaySwaps(id: id, name: first.dayName, swaps: swaps)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Fresh accessories")
                            .hexStyle(.displayM)
                        Text("Your main lifts stay as they are, weights and all. Swapped lifts keep the same sets, reps and rest, and start their own numbers.")
                            .font(.subheadline)
                            .foregroundStyle(Color.liftTextMuted)
                    }
                    .padding(.vertical, 4)
                }

                ForEach(days) { day in
                    Section(day.name) {
                        ForEach(day.swaps) { swap in
                            row(swap)
                        }
                    }
                }

                Section {
                    Button {
                        let plan = proposal.rotatedPlan(including: selected)
                        onRotate(plan, selected.count)
                        dismiss()
                    } label: {
                        Text(selected.isEmpty ? "Pick at least one swap" : "Rotate and start block \(nextBlockNumber)")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(selected.isEmpty)

                    Button {
                        onKeep()
                        dismiss()
                    } label: {
                        Text("Keep everything").frame(maxWidth: .infinity)
                    }
                    .foregroundStyle(Color.liftTextMuted)
                } footer: {
                    Text("Change how much rotates in Profile → Workout Settings → Program Variety.")
                }
            }
            .hexListBackground()
            .navigationTitle("Block \(nextBlockNumber)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                        dismiss()
                    }
                }
            }
        }
    }

    private func row(_ swap: ExerciseRotation.Swap) -> some View {
        let isOn = selected.contains(swap.slotId)
        return Button {
            if isOn { selected.remove(swap.slotId) } else { selected.insert(swap.slotId) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.liftAccent : Color.liftTextMuted)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(swap.fromName)
                        .font(.subheadline)
                        .foregroundStyle(Color.liftTextMuted)
                        .strikethrough(isOn, color: Color.liftTextMuted)
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption)
                            .foregroundStyle(isOn ? Color.liftAccent : Color.liftTextMuted)
                        Text(swap.toName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isOn ? Color.liftText : Color.liftTextMuted)
                    }
                    Text(swap.reason)
                        .font(.caption)
                        .foregroundStyle(Color.liftTextMuted)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(swap.fromName) to \(swap.toName). \(swap.reason)")
        .accessibilityValue(isOn ? "Selected" : "Not selected")
        .accessibilityAddTraits(.isButton)
    }
}
