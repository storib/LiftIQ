import Foundation

struct ProgressRecord: Codable, Identifiable, Hashable {
    var id: String
    var userId: String
    var exerciseId: String
    var date: Date
    var estimated1RM: Double
    var bestSetWeight: Double
    var bestSetReps: Int
    var totalVolume: Double
    var totalSets: Int
    /// The session the server built this record from (record ids are
    /// `sessionId_exerciseId`). Optional-and-last; lets the client keep
    /// readiness-adjusted sessions out of strength trends.
    var sessionId: String? = nil
}
