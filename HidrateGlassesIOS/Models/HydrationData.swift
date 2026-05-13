import Foundation

/// Aggregate hydration state for the current day, combining BLE + API data.
struct HydrationData: Codable, Equatable {
    var dailyOz: Float
    var goalOz: Float
    var lastDrinkTime: Date?
    var bottleBattery: Int        // 0-100
    var temperature: Float        // Fahrenheit
    var drinkEvents: [DrinkEvent]

    var percentComplete: Float {
        guard goalOz > 0 else { return 0 }
        return min((dailyOz / goalOz) * 100, 100)
    }

    var dailyML: Float {
        return dailyOz * 29.5735
    }

    var goalML: Float {
        return goalOz * 29.5735
    }

    static let empty = HydrationData(
        dailyOz: 0,
        goalOz: 64,
        lastDrinkTime: nil,
        bottleBattery: 0,
        temperature: 72,
        drinkEvents: []
    )

    /// Merges a new BLE reading into the aggregate.
    mutating func applyBLEReading(oz: Float, temperature: Float, battery: Int, drinkTime: Date?) {
        self.dailyOz = oz
        self.temperature = temperature
        self.bottleBattery = battery
        if let t = drinkTime {
            self.lastDrinkTime = t
        }
    }

    /// Rebuilds the day total from the canonical event list.
    mutating func rebuildFromEvents() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayEvents = drinkEvents.filter { calendar.startOfDay(for: $0.timestamp) == today }
        dailyOz = todayEvents.reduce(0) { $0 + $1.amountOz }
        lastDrinkTime = todayEvents.sorted { $0.timestamp > $1.timestamp }.first?.timestamp
    }
}
