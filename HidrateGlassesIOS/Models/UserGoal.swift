import Foundation

/// The user's daily hydration goal, sourced from the HidrateSpark API or local override.
struct UserGoal: Codable, Equatable {
    var goalOz: Float
    var goalML: Float { goalOz * 29.5735 }
    var source: GoalSource
    var updatedAt: Date

    enum GoalSource: String, Codable {
        case api        // from HidrateSpark cloud
        case local      // set manually in Settings
    }

    static let defaultGoal = UserGoal(
        goalOz: 64,
        source: .local,
        updatedAt: Date()
    )

    init(goalOz: Float, source: GoalSource, updatedAt: Date = Date()) {
        self.goalOz = goalOz
        self.source = source
        self.updatedAt = updatedAt
    }
}

/// Convenience for converting between oz and mL.
extension Float {
    var ozToML: Float { self * 29.5735 }
    var mlToOz: Float { self / 29.5735 }
}
