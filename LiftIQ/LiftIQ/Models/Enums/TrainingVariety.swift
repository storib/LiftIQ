import Foundation

/// How much a new block or program should change between blocks. Raw values
/// match `TrainingVarietySchema` on the server. Stored on `UserProfile`;
/// absent means `.balanced`.
enum TrainingVariety: String, Codable, CaseIterable, Identifiable {
    case consistent
    case balanced
    case highVariety

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .consistent: return "Consistent"
        case .balanced: return "Balanced"
        case .highVariety: return "High Variety"
        }
    }

    /// One line for the settings footer.
    var explanation: String {
        switch self {
        case .consistent:
            return "New blocks keep your exercises and change sets and reps."
        case .balanced:
            return "New blocks keep the main lifts that are working and rotate about one accessory per day."
        case .highVariety:
            return "New blocks keep each day's main lift if it's progressing and rotate most accessories, so most accessories change every block."
        }
    }
}
