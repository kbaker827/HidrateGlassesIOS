import SwiftUI
import Charts

struct HistoryView: View {

    @EnvironmentObject var viewModel: HydrationViewModel
    @State private var selectedHour: HourlyIntake?

    var body: some View {
        NavigationStack {
            List {
                // MARK: Hourly Bar Chart Section
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Today's Intake by Hour")
                            .font(.headline)

                        Chart(viewModel.hourlyIntake) { bucket in
                            BarMark(
                                x: .value("Hour", bucket.date, unit: .hour),
                                y: .value("Oz", viewModel.useMetric ? Double(bucket.amountOz.ozToML) : Double(bucket.amountOz))
                            )
                            .foregroundStyle(
                                bucket.amountOz > 0 ? Color.blue.gradient : Color.gray.opacity(0.2).gradient
                            )
                            .cornerRadius(4)

                            if let selected = selectedHour, selected.id == bucket.id {
                                RuleMark(x: .value("Selected", bucket.date, unit: .hour))
                                    .foregroundStyle(Color.blue.opacity(0.3))
                                    .annotation(position: .top) {
                                        VStack(spacing: 2) {
                                            Text(hourLabel(bucket.hour))
                                                .font(.caption2.weight(.bold))
                                            Text(viewModel.useMetric
                                                 ? String(format: "%.0f mL", bucket.amountOz.ozToML)
                                                 : String(format: "%.1f oz", bucket.amountOz))
                                                .font(.caption2)
                                        }
                                        .padding(6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(Color(.secondarySystemBackground))
                                                .shadow(radius: 2)
                                        )
                                    }
                            }
                        }
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .hour, count: 4)) { value in
                                if let date = value.as(Date.self) {
                                    AxisValueLabel {
                                        Text(hourAxisLabel(date))
                                            .font(.caption2)
                                    }
                                }
                                AxisGridLine()
                            }
                        }
                        .chartYAxis {
                            AxisMarks { value in
                                AxisValueLabel {
                                    if let v = value.as(Double.self) {
                                        Text(viewModel.useMetric ? "\(Int(v))mL" : "\(Int(v))oz")
                                            .font(.caption2)
                                    }
                                }
                                AxisGridLine()
                            }
                        }
                        .chartOverlay { proxy in
                            GeometryReader { geo in
                                Rectangle()
                                    .fill(.clear)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                guard let plotFrame = proxy.plotFrame else { return }
                                                let x = value.location.x - geo[plotFrame].origin.x
                                                if let date: Date = proxy.value(atX: x) {
                                                    let calendar = Calendar.current
                                                    let hour = calendar.component(.hour, from: date)
                                                    selectedHour = viewModel.hourlyIntake.first { $0.hour == hour }
                                                }
                                            }
                                            .onEnded { _ in
                                                withAnimation(.easeOut(duration: 0.3)) {
                                                    selectedHour = nil
                                                }
                                            }
                                    )
                            }
                        }
                        .frame(height: 180)
                        .animation(.easeInOut, value: viewModel.hourlyIntake.map { $0.amountOz })
                    }
                    .padding(.vertical, 8)
                }

                // MARK: Day-grouped drink history
                if viewModel.groupedHistory.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No Drink History",
                            systemImage: "drop.triangle",
                            description: Text("Sync with the HidrateSpark API or connect your bottle to load history.")
                        )
                        .padding()
                    }
                } else {
                    ForEach(viewModel.groupedHistory, id: \.key) { group in
                        Section {
                            ForEach(group.value) { event in
                                DrinkEventRow(event: event, useMetric: viewModel.useMetric)
                            }
                        } header: {
                            HStack {
                                Text(sectionHeader(for: group.key))
                                    .font(.subheadline.weight(.semibold))
                                    .textCase(nil)
                                Spacer()
                                let total = group.value.reduce(0) { $0 + $1.amountOz }
                                Text(viewModel.useMetric
                                     ? String(format: "%.0f mL total", total.ozToML)
                                     : String(format: "%.1f oz total", total))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        viewModel.syncNow()
                    } label: {
                        if viewModel.isLoadingAPI {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private func hourLabel(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        let suffix = hour < 12 ? "AM" : "PM"
        return "\(h) \(suffix)"
    }

    private func hourAxisLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "ha"
        return formatter.string(from: date)
    }
}

#Preview {
    HistoryView()
        .environmentObject(HydrationViewModel())
}
