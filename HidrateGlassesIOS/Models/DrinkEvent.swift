import Foundation

/// A single recorded drink event from either BLE or the HidrateSpark API.
struct DrinkEvent: Codable, Identifiable, Equatable {
    var id: String
    var timestamp: Date
    var amountOz: Float
    var amountML: Float { amountOz * 29.5735 }
    var source: EventSource

    enum EventSource: String, Codable {
        case ble        // detected locally via CoreBluetooth
        case api        // loaded from the HidrateSpark cloud
        case manual     // added manually by the user
    }

    init(id: String = UUID().uuidString, timestamp: Date, amountOz: Float, source: EventSource) {
        self.id = id
        self.timestamp = timestamp
        self.amountOz = amountOz
        self.source = source
    }
}

extension DrinkEvent {
    /// ISO8601 formatted timestamp string suitable for display.
    var formattedTime: String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: timestamp)
    }

    var formattedDate: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: timestamp)
    }

    var formattedAmount: String {
        String(format: "%.1f oz", amountOz)
    }

    /// Groups an array of events by calendar day, newest first.
    static func groupedByDay(_ events: [DrinkEvent]) -> [(key: Date, value: [DrinkEvent])] {
        let calendar = Calendar.current
        var dict: [Date: [DrinkEvent]] = [:]
        for event in events {
            let day = calendar.startOfDay(for: event.timestamp)
            dict[day, default: []].append(event)
        }
        return dict.sorted { $0.key > $1.key }.map { (key: $0.key, value: $0.value.sorted { $0.timestamp > $1.timestamp }) }
    }
}
