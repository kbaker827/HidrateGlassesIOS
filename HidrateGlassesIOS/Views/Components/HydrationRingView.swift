import SwiftUI

/// An animated circular progress ring that transitions from red → orange → green
/// based on the percentage of the daily hydration goal completed.
struct HydrationRingView: View {

    let progress: Float       // 0.0 to 1.0
    let lineWidth: CGFloat

    @State private var animatedProgress: CGFloat = 0

    init(progress: Float, lineWidth: CGFloat = 24) {
        self.progress  = progress
        self.lineWidth = lineWidth
    }

    private var progressClamped: CGFloat {
        CGFloat(min(max(progress, 0), 1))
    }

    /// Interpolates ring color: red (0%) → orange (50%) → green (100%)
    private var ringColor: Color {
        switch progressClamped {
        case 0..<0.35:
            return Color(red: 0.92, green: 0.26, blue: 0.21)   // material red
        case 0.35..<0.65:
            return Color(red: 1.0, green: 0.60, blue: 0.0)     // orange
        case 0.65..<0.85:
            return Color(red: 0.30, green: 0.80, blue: 0.24)   // light green
        default:
            return Color(red: 0.18, green: 0.65, blue: 0.32)   // deep green
        }
    }

    private var gradientColors: [Color] {
        [ringColor.opacity(0.7), ringColor]
    }

    var body: some View {
        ZStack {
            // Background track
            Circle()
                .stroke(Color(.systemGray5), lineWidth: lineWidth)

            // Filled arc
            Circle()
                .trim(from: 0, to: animatedProgress)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: gradientColors),
                        center: .center,
                        startAngle: .degrees(-90),
                        endAngle: .degrees(270)
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            // Percentage label
            VStack(spacing: 2) {
                Text(String(format: "%.0f%%", progressClamped * 100))
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundStyle(ringColor)
                    .contentTransition(.numericText())

                Text("of goal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.2)) {
                animatedProgress = progressClamped
            }
        }
        .onChange(of: progress) { _, newValue in
            withAnimation(.easeInOut(duration: 0.8)) {
                animatedProgress = CGFloat(min(max(newValue, 0), 1))
            }
        }
    }
}

#Preview {
    VStack(spacing: 40) {
        HydrationRingView(progress: 0.0)
            .frame(width: 200, height: 200)
        HydrationRingView(progress: 0.55)
            .frame(width: 200, height: 200)
        HydrationRingView(progress: 1.0)
            .frame(width: 200, height: 200)
    }
    .padding()
}
