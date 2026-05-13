import SwiftUI
import AuthenticationServices

struct SettingsView: View {

    @EnvironmentObject var viewModel: HydrationViewModel
    @EnvironmentObject var apiService: HidrateAPIService
    @EnvironmentObject var bridgeService: RokidBridgeService

    @State private var localGoalOz: Float = 64
    @State private var showLoginSheet = false
    @State private var loginError: String?

    // Published in-memory goal slider value
    private let minGoal: Float = 32
    private let maxGoal: Float = 200

    var body: some View {
        NavigationStack {
            Form {

                // MARK: Daily Goal
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Daily Goal", systemImage: "target")
                            Spacer()
                            Text(viewModel.useMetric
                                 ? String(format: "%.0f mL", localGoalOz.ozToML)
                                 : String(format: "%.0f oz", localGoalOz))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Slider(value: $localGoalOz, in: minGoal...maxGoal, step: 4) {
                            Text("Goal")
                        } minimumValueLabel: {
                            Text(viewModel.useMetric ? "1 L" : "32 oz")
                                .font(.caption2)
                        } maximumValueLabel: {
                            Text(viewModel.useMetric ? "5.7 L" : "200 oz")
                                .font(.caption2)
                        }
                        .tint(.blue)
                        .onChange(of: localGoalOz) { _, newVal in
                            viewModel.updateGoal(newVal)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Hydration Goal")
                }

                // MARK: Units
                Section {
                    Toggle(isOn: $viewModel.useMetric) {
                        Label("Use Metric (mL)", systemImage: "scalemass.fill")
                    }
                } header: {
                    Text("Units")
                }

                // MARK: Notifications
                Section {
                    Toggle(isOn: Binding(
                        get: { viewModel.notificationsEnabled },
                        set: { newVal in
                            if newVal {
                                viewModel.requestNotificationPermission()
                            } else {
                                viewModel.notificationsEnabled = false
                            }
                        }
                    )) {
                        Label("Hydration Reminders", systemImage: "bell.fill")
                    }
                    if viewModel.notificationsEnabled {
                        Text("You'll receive a reminder every 2 hours if you are behind on your goal.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Notifications")
                }

                // MARK: HidrateSpark Account
                Section {
                    if apiService.isAuthenticated {
                        HStack {
                            Label("Account", systemImage: "person.crop.circle.fill")
                            Spacer()
                            VStack(alignment: .trailing) {
                                if let user = apiService.currentUser {
                                    Text(user.name)
                                        .font(.subheadline)
                                    Text(user.email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Signed in")
                                        .font(.subheadline)
                                        .foregroundStyle(.green)
                                }
                            }
                        }

                        if let syncDate = apiService.lastSyncDate {
                            HStack {
                                Label("Last Synced", systemImage: "clock.fill")
                                Spacer()
                                Text(syncDate, style: .relative)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button(role: .destructive) {
                            apiService.logout()
                        } label: {
                            Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(.red)
                        }
                    } else {
                        Button {
                            showLoginSheet = true
                        } label: {
                            Label("Sign In to HidrateSpark", systemImage: "person.badge.plus")
                        }

                        if let error = loginError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("HidrateSpark Account")
                }

                // MARK: Rokid Bridge
                Section {
                    // BLE scanning / connection status
                    HStack {
                        Label("Status", systemImage: "dot.radiowaves.left.and.right")
                        Spacer()
                        Text(rokidStatusText(bridgeService.connectionState))
                            .foregroundStyle(rokidStatusColor(bridgeService.connectionState))
                            .font(.subheadline)
                    }

                    if let name = bridgeService.glassesName {
                        HStack {
                            Label("Glasses", systemImage: "glasses")
                            Spacer()
                            Text(name)
                                .foregroundStyle(.secondary)
                                .font(.subheadline)
                        }
                    }

                    HStack {
                        Label("Connected", systemImage: "glasses")
                        Spacer()
                        Text(bridgeService.connectedClientCount > 0 ? "Yes" : "No")
                            .foregroundStyle(bridgeService.connectedClientCount > 0 ? .green : .secondary)
                            .font(.subheadline)
                    }

                    if let bridgeError = bridgeService.lastError {
                        Label(bridgeError, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 12) {
                        Button {
                            bridgeService.start()
                        } label: {
                            Label("Start Scan", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(bridgeService.isRunning)

                        Button {
                            bridgeService.stop()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!bridgeService.isRunning)
                    }
                    .padding(.vertical, 4)

                } header: {
                    Text("Rokid AR Glasses (BLE)")
                } footer: {
                    Text("The app connects directly to Rokid CXR-M glasses via Bluetooth LE. Put your glasses in pairing mode, then tap Start Scan.")
                }

                // MARK: About
                Section {
                    HStack {
                        Label("Version", systemImage: "info.circle")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("About")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                localGoalOz = viewModel.userGoal.goalOz
            }
            .sheet(isPresented: $showLoginSheet) {
                OAuthLoginSheet(onComplete: { error in
                    showLoginSheet = false
                    loginError = error
                    if error == nil {
                        Task { await viewModel.loadTodaysData() }
                    }
                })
                .environmentObject(apiService)
            }
        }
    }
}

// MARK: - Rokid Status Helpers

private func rokidStatusText(_ state: RokidBridgeService.ConnectionState) -> String {
    switch state {
    case .idle:                    return "Idle"
    case .scanning:                return "Scanning…"
    case .connecting(let name):    return "Connecting to \(name)…"
    case .connected(let name):     return "Connected: \(name)"
    case .failed(let reason):      return "Failed: \(reason)"
    }
}

private func rokidStatusColor(_ state: RokidBridgeService.ConnectionState) -> Color {
    switch state {
    case .connected:               return .green
    case .scanning, .connecting:   return .orange
    case .idle, .failed:           return .secondary
    }
}

// MARK: - OAuth Login Sheet

private struct OAuthLoginSheet: View {
    @EnvironmentObject var apiService: HidrateAPIService
    @Environment(\.dismiss) private var dismiss

    let onComplete: (String?) -> Void

    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()

                Image(systemName: "drop.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .foregroundStyle(Color.blue.gradient)

                VStack(spacing: 8) {
                    Text("Sign in to HidrateSpark")
                        .font(.title2.weight(.bold))
                    Text("Connect your account to sync drink history, goals, and bottle data.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                if isLoading {
                    ProgressView("Signing in…")
                } else {
                    Button {
                        startLogin()
                    } label: {
                        Label("Sign In with HidrateSpark", systemImage: "safari.fill")
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color.blue)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .padding(.horizontal)
                }

                Spacer()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    @MainActor
    private func startLogin() {
        isLoading = true
        Task {
            do {
                // Find the key window to use as presentation anchor
                guard let windowScene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                      let window = windowScene.windows.first(where: { $0.isKeyWindow }) else {
                    onComplete("Could not find presentation window.")
                    return
                }
                try await apiService.login(presentationAnchor: window)
                onComplete(nil)
            } catch APIError.oauthCancelled {
                isLoading = false
                // User cancelled — just close
            } catch {
                onComplete(error.localizedDescription)
            }
        }
    }
}

#Preview {
    SettingsView()
        .environmentObject(HydrationViewModel())
        .environmentObject(HidrateAPIService())
        .environmentObject(RokidBridgeService())
}
