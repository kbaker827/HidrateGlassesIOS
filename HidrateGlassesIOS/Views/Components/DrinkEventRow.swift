import SwiftUI

struct DrinkEventRow: View {

    let event: DrinkEvent
    let useMetric: Bool

    private var amountText: String {
        if useMetric {
            return String(format: "%.0f mL", event.amountML)
        }
        return String(format: "%.1f oz", event.amountOz)
    }

    private var sourceIcon: String {
        switch event.source {
        case .ble:    return "bluetooth"
        case .api:    return "cloud.fill"
        case .manual: return "hand.tap.fill"
        }
    }

    private var sourceColor: Color {
        switch event.source {
        case .ble:    return .blue
        case .api:    return .purple
        case .manual: return .gray
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            // Drop icon
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: "drop.fill")
                    .foregroundStyle(.blue)
                    .font(.system(size: 20))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(amountText)
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(event.formattedTime)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Source badge
            Image(systemName: sourceIcon)
                .font(.caption)
                .foregroundStyle(sourceColor)
                .padding(6)
                .background(sourceColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    List {
        DrinkEventRow(
            event: DrinkEvent(timestamp: Date(), amountOz: 8.0, source: .ble),
            useMetric: false
        )
        DrinkEventRow(
            event: DrinkEvent(timestamp: Date().addingTimeInterval(-3600), amountOz: 12.5, source: .api),
            useMetric: false
        )
        DrinkEventRow(
            event: DrinkEvent(timestamp: Date().addingTimeInterval(-7200), amountOz: 6.0, source: .manual),
            useMetric: true
        )
    }
}
