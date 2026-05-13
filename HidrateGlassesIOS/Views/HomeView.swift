import SwiftUI
import CoreBluetooth

struct HomeView: View {

    @EnvironmentObject var viewModel: HydrationViewModel
    @EnvironmentObject var bleManager: BLEManager
    @EnvironmentObject var bridgeService: RokidBridgeService

    @State private var showBottleScanner = false
    @State private var showSyncAnimation = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {

                    // MARK: Hydration Ring
                    HydrationRingView(progress: viewModel.progressFraction)
                        .frame(width: 240, height: 240)
                        .padding(.top, 12)

                    // MARK: Oz / Goal
                    VStack(spacing: 4) {
                        HStack(alignment: .lastTextBaseline, spacing: 4) {
                            Text(viewModel.displayDailyAmount)
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .foregroundStyle(.primary)
                                .contentTransition(.numericText())
                            Text("/ \(viewModel.displayGoal)")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }

                        Text("Last drink: \(viewModel.lastDrinkFormatted)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    // MARK: Stats Row
                    HStack(spacing: 16) {
                        StatCard(
                            icon: "thermometer.medium",
                            value: String(format: "%.1f°F", viewModel.hydrationData.temperature),
                            label: "Temp",
                            color: .orange
                        )
                        StatCard(
                            icon: "battery.100",
                            value: "\(viewModel.hydrationData.bottleBattery)%",
                            label: "Battery",
                            color: batteryColor(viewModel.hydrationData.bottleBattery)
                        )
                        StatCard(
                            icon: "wifi",
                            value: "\(bridgeService.connectedClientCount)",
                            label: "Rokid",
                            color: bridgeService.connectedClientCount > 0 ? .green : .gray
                        )
                    }
                    .padding(.horizontal)

                    // MARK: BLE Status
                    BLEStatusBanner(
                        state: bleManager.connectionState,
                        showScanner: $showBottleScanner
                    )
                    .padding(.horizontal)

                    // MARK: Today's Drinks (last 3)
                    if !viewModel.todayEvents.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Recent Drinks")
                                .font(.headline)
                                .padding(.horizontal)
                                .padding(.bottom, 8)

                            ForEach(viewModel.todayEvents.prefix(3)) { event in
                                DrinkEventRow(event: event, useMetric: viewModel.useMetric)
                                    .padding(.horizontal)
                                Divider().padding(.leading, 72)
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal)
                    }

                    // MARK: Sync Button
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) { showSyncAnimation = true }
                        viewModel.syncNow()
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            showSyncAnimation = false
                        }
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .rotationEffect(.degrees(showSyncAnimation ? 360 : 0))
                                .animation(showSyncAnimation ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                                           value: showSyncAnimation)
                            Text("Sync Now")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .padding(.horizontal)
                    .disabled(viewModel.isLoadingAPI)

                    if let error = viewModel.syncError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(.horizontal)
                    }

                    Spacer(minLength: 20)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("HidrateGlasses")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    RokidStatusBadge(
                        isRunning: bridgeService.isRunning,
                        clients: bridgeService.connectedClientCount
                    )
                }
            }
            .sheet(isPresented: $showBottleScanner) {
                BottleScannerSheet()
                    .environmentObject(bleManager)
                    .environmentObject(viewModel)
            }
        }
    }

    private func batteryColor(_ percent: Int) -> Color {
        switch percent {
        case 0..<20:  return .red
        case 20..<50: return .orange
        default:      return .green
        }
    }
}

// MARK: - Sub-components

private struct StatCard: View {
    let icon: String
    let value: String
    let label: String
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
            Text(value)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct BLEStatusBanner: View {
    let state: BLEManager.ConnectionState
    @Binding var showScanner: Bool

    private var statusText: String {
        switch state {
        case .disconnected:
            return "No bottle connected"
        case .scanning:
            return "Scanning for bottles..."
        case .connecting:
            return "Connecting..."
        case .connected(let name):
            return "Connected: \(name)"
        case .failed(let reason):
            return "Connection failed: \(reason)"
        }
    }

    private var statusColor: Color {
        switch state {
        case .connected: return .green
        case .scanning, .connecting: return .orange
        case .disconnected, .failed: return .gray
        }
    }

    private var statusIcon: String {
        switch state {
        case .connected: return "checkmark.circle.fill"
        case .scanning:  return "magnifyingglass.circle.fill"
        case .connecting: return "arrow.triangle.2.circlepath.circle.fill"
        case .disconnected, .failed: return "exclamationmark.circle.fill"
        }
    }

    var body: some View {
        HStack {
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)

            Text(statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Spacer()

            if case .disconnected = state {
                Button("Scan") { showScanner = true }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct RokidStatusBadge: View {
    let isRunning: Bool
    let clients: Int

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isRunning ? Color.green : Color.gray)
                .frame(width: 8, height: 8)
            Text(isRunning ? "Rokid \(clients > 0 ? "connected" : "scanning")" : "Rokid off")
                .font(.caption2.weight(.medium))
                .foregroundStyle(isRunning ? .green : .secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(Color(.secondarySystemBackground))
        )
    }
}

// MARK: - Bottle Scanner Sheet

private struct BottleScannerSheet: View {
    @EnvironmentObject var bleManager: BLEManager
    @EnvironmentObject var viewModel: HydrationViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if bleManager.discoveredBottles.isEmpty && bleManager.isScanning {
                    VStack(spacing: 20) {
                        ProgressView()
                            .scaleEffect(1.5)
                        Text("Scanning for HidrateSpark bottles…")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if bleManager.discoveredBottles.isEmpty {
                    ContentUnavailableView(
                        "No Bottles Found",
                        systemImage: "drop.triangle.fill",
                        description: Text("Make sure your bottle is turned on and nearby.")
                    )
                } else {
                    List(bleManager.discoveredBottles, id: \.identifier) { peripheral in
                        Button {
                            bleManager.connect(to: peripheral)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "drop.fill")
                                    .foregroundStyle(.blue)
                                    .frame(width: 36, height: 36)
                                    .background(Color.blue.opacity(0.1))
                                    .clipShape(Circle())
                                Text(peripheral.name ?? "HidrateSpark Bottle")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Select Bottle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        bleManager.stopScanning()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if bleManager.isScanning {
                        ProgressView()
                    } else {
                        Button("Scan") { bleManager.startScanning() }
                    }
                }
            }
            .onAppear { bleManager.startScanning() }
            .onDisappear { bleManager.stopScanning() }
        }
    }
}

#Preview {
    HomeView()
        .environmentObject(HydrationViewModel())
}
