import Foundation

struct LiftIQUser: Codable, Identifiable, Hashable {
    var id: String
    var email: String
    var displayName: String
    var profile: UserProfile
    var createdAt: Date
    var updatedAt: Date
}

struct UserProfile: Codable, Hashable {
    var experienceLevel: ExperienceLevel
    var goals: [Goal]
    var availableEquipment: [Equipment]
    var trainingDaysPerWeek: Int
    var sessionDurationMinutes: Int
    var injuries: [Injury]
    var bodyWeightKg: Double?
    var heightCm: Double?
    var dateOfBirth: Date?
    var unitSystem: UnitSystem
    var defaultRestSeconds: Int?
    /// Memory: named equipment sets, per-exercise preferences, and loadable
    /// increments. Declared last and optional so existing documents decode
    /// (synthesized Decodable requires optional for absent keys; a defaulted
    /// non-optional would fail on every pre-existing user).
    var gymSetups: [GymSetup]? = nil
    var exercisePreferences: [String: ExercisePreference]? = nil
    var weightIncrementsKg: WeightIncrements? = nil
    /// How often (in weeks) to be asked whether to switch the program up.
    /// Nil or 0 means never — the feature is opt-in, so nothing changes for
    /// anyone who doesn't set it. See `ProgramRefresh`.
    var programRefreshWeeks: Int? = nil
    /// How much new blocks and programs change. Nil means `.balanced`.
    var trainingVariety: TrainingVariety? = nil
}

/// A named set of available equipment. The default setup mirrors
/// `availableEquipment`, which is what plan generation and modification read.
struct GymSetup: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var equipment: [Equipment]
    var isDefault: Bool
}

/// What the lifter has taught the app about one exercise.
struct ExercisePreference: Codable, Hashable {
    var usualAlternativeId: String? = nil
    var avoided: Bool? = nil
    var note: String? = nil
    var lastUsedAt: Date? = nil

    var isAvoided: Bool { avoided ?? false }
    var isEmpty: Bool { usualAlternativeId == nil && !isAvoided && (note ?? "").isEmpty }
}

/// Smallest loadable step per equipment class, in kg.
struct WeightIncrements: Codable, Hashable {
    var barbellKg: Double
    var dumbbellKg: Double
    var machineKg: Double
    /// The unit whose real plates suggestions must land on. Never stored:
    /// `loadable(in:)` stamps it from the lifter's unit system. Metric keeps
    /// the weight that was logged and adds the step to it.
    var unit: UnitSystem = .metric

    private enum CodingKeys: String, CodingKey {
        case barbellKg, dumbbellKg, machineKg
    }

    static let standard = WeightIncrements(
        barbellKg: Constants.barbellIncrement,
        dumbbellKg: Constants.dumbbellIncrement,
        machineKg: Constants.machineIncrement
    )

    func increment(for exercise: Exercise?) -> Double {
        guard let exercise else { return barbellKg }
        if exercise.equipment.contains(.barbell) { return barbellKg }
        if exercise.equipment.contains(.dumbbell) { return dumbbellKg }
        return machineKg
    }

    /// Plate-realistic steps in a display unit: what Profile offers and what
    /// the workout steppers snap to.
    static func displayChoices(for unit: UnitSystem) -> [Double] {
        unit == .metric ? [1, 1.25, 2, 2.5, 5] : [2.5, 5, 10]
    }

    /// A stored kg step as the nearest display-unit choice (2.5 kg reads as
    /// 5 lb, 2.27 kg as 5 lb, 1.25 kg as 1.25 kg).
    static func displayStep(_ kg: Double, unit: UnitSystem) -> Double {
        let value = UnitConversionService.convertWeight(kg, to: unit)
        return displayChoices(for: unit).min { abs($0 - value) < abs($1 - value) } ?? value
    }
}

/// Landing suggestions on weights a gym can load.
///
/// The default steps are kg. Added to a pound lifter's weights as they are
/// (2.5 kg = 5.51 lb) they produce 365.5, then 371, and each accepted value
/// becomes the next baseline. In pounds the steps are therefore true pound
/// steps and every suggestion sits on a multiple of 5 lb (2.5 lb for a lifter
/// who picked that step in Profile), whatever odd weight history holds.
extension WeightIncrements {
    private static let lbPerKg = UnitConversionService.convertWeight(1, to: .imperial)
    /// Absorbs lb → kg → lb rounding error only.
    private static let epsilonLb = 0.002
    /// Below this, whole-pound dumbbells (3, 8, 12 lb) are real weights.
    private static let lightLb = 25.0

    /// These steps as the lifter's unit loads them.
    func loadable(in unit: UnitSystem) -> WeightIncrements {
        // Metric too: a step picked as 5 lb is stored as 2.27 kg.
        func exact(_ kg: Double) -> Double {
            UnitConversionService.convertToKg(Self.displayStep(kg, unit: unit), from: unit)
        }
        var result = self
        result.barbellKg = exact(barbellKg)
        result.dumbbellKg = exact(dumbbellKg)
        result.machineKg = exact(machineKg)
        result.unit = unit
        return result
    }

    /// Spacing of loadable weights in lb. A 10 lb step still sits on the 5 lb
    /// grid: a 45 lb bar goes 135, 145, 155.
    private func gridLb(for exercise: Exercise?) -> Double {
        min(Self.displayStep(increment(for: exercise), unit: .imperial), 5)
    }

    private static func floorLb(_ lb: Double, grid: Double) -> Double {
        ((lb + epsilonLb) / grid).rounded(.down) * grid
    }

    /// The loadable weight a logged one stands for: itself in kg; in lb the
    /// grid weight at or just under it (371.2 is 370; within a pound of the
    /// next one it is that one).
    func baseline(_ kg: Double, for exercise: Exercise?) -> Double {
        guard unit == .imperial, kg > 0 else { return kg }
        let lb = kg * Self.lbPerKg
        if lb < Self.lightLb, lb >= 1, abs(lb - lb.rounded()) < 0.05 {
            return lb.rounded() / Self.lbPerKg
        }
        let grid = gridLb(for: exercise)
        return max(Self.floorLb(lb + 1, grid: grid), grid) / Self.lbPerKg
    }

    /// One earned step up from a `baseline` weight.
    func stepUp(from kg: Double, for exercise: Exercise?) -> Double {
        let step = increment(for: exercise)
        guard unit == .imperial else { return kg + step }
        let floor = Self.floorLb(kg * Self.lbPerKg, grid: gridLb(for: exercise))
        return floor / Self.lbPerKg + step
    }

    /// The heaviest loadable weight at or under `kg` (0 when there is none).
    func roundedDown(_ kg: Double, for exercise: Exercise?) -> Double {
        guard unit == .imperial else {
            let step = increment(for: exercise)
            return step > 0 ? (kg / step).rounded(.down) * step : kg
        }
        return Self.floorLb(kg * Self.lbPerKg, grid: gridLb(for: exercise)) / Self.lbPerKg
    }

    /// The lightest loadable weight.
    func lightest(for exercise: Exercise?) -> Double {
        unit == .imperial ? gridLb(for: exercise) / Self.lbPerKg : increment(for: exercise)
    }
}

extension UserProfile {
    var effectiveDefaultRestSeconds: Int {
        defaultRestSeconds ?? 60
    }

    /// Saved setups, or one synthesized from `availableEquipment` so every
    /// profile has a gym to swap within.
    var effectiveGymSetups: [GymSetup] {
        if let gymSetups, !gymSetups.isEmpty { return gymSetups }
        return [GymSetup(id: "profile", name: "My Gym", equipment: availableEquipment, isDefault: true)]
    }

    var effectiveGymSetup: GymSetup {
        let setups = effectiveGymSetups
        return setups.first { $0.isDefault } ?? setups[0]
    }

    var effectiveTrainingVariety: TrainingVariety {
        trainingVariety ?? .balanced
    }

    /// The lifter's steps as their unit loads them; what every suggestion uses.
    var effectiveWeightIncrements: WeightIncrements {
        (weightIncrementsKg ?? .standard).loadable(in: unitSystem)
    }

    func preference(for exerciseId: String) -> ExercisePreference? {
        exercisePreferences?[exerciseId]
    }

    var avoidedExerciseIds: Set<String> {
        Set((exercisePreferences ?? [:]).filter { $0.value.isAvoided }.map(\.key))
    }
}

struct Injury: Codable, Hashable, Identifiable {
    var id: String
    var bodyPart: String
    var severity: String
    var notes: String
}
