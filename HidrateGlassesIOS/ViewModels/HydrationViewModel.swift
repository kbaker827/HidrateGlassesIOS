import Foundation
import CoreBluetooth
import Combine
import UserNotifications

@MainActor
final class HydrationViewModel: ObservableObject {

    // MARK: - Published State

    @Published var hydrationData: HydrationData = .empty
    @Published var userGoal: UserGoal = .defaultGoal
    @Published var drinkHistory: [DrinkEvent] = []
    @Published var isLoadingAPI: Bool = false
    @Published var syncError: String?
    @Published var useMetric: Bool = false          // oz vs mL toggle
    @Published var notificationsEnabled: Bool = false

    // MARK: - Service References

    let bleManager: BLEManager
    let apiService: HidrateAPIService
    let bridgeService: RokidBridgeService

    // MARK: - Private

    private var cancellables = Set<AnyCancellable>()
    private let defaults = UserDefaults.standard

    // MARK: - Init

    init(bleManager: BLEManager = BLEManager(),
         apiService: HidrateAPIService = HidrateAPIService(),
         bridgeService: RokidBridgeService = RokidBridgeService()) {
        self.bleManager    = bleManager
        self.apiService    = apiService
        self.bridgeService = bridgeService

        loadPreferences()
        wireSubscriptions()
        // Start BLE scanning for Rokid glasses immediately.
        bridgeService.start()
        Task { await loadTodaysData() }
    }

    // MARK: - Computed Helpers

    var displayDailyAmount: String {
        useMetric
            ? String(format: "%.0f mL", hydrationData.dailyML)
            : String(format: "%.1f oz", hydrationData.dailyOz)
    }

    var displayGoal: String {
        useMetric
            ? String(format: "%.0f mL", userGoal.goalML)
            : String(format: "%.1f oz", userGoal.goalOz)
    }

    var progressFraction: Float {
        hydrationData.percentComplete / 100.0
    }

    var lastDrinkFormatted: String {
        guard let date = hydrationData.lastDrinkTime else { return "No drinks yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    var todayEvents: [DrinkEvent] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return drinkHistory
            .filter { calendar.startOfDay(for: $0.timestamp) == today }
            .sorted { $0.timestamp > $1.timestamp }
    }

    var hourlyIntake: [HourlyIntake] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var buckets = [Int: Float]()
        for event in todayEvents {
            let hour = calendar.component(.hour, from: event.timestamp)
            buckets[hour, default: 0] += event.amountOz
        }
        return (0..<24).map { hour in
            HourlyIntake(
                hour: hour,
                date: calendar.date(byAdding: .hour, value: hour, to: today)!,
                amountOz: buckets[hour] ?? 0
            )
        }
    }

    var groupedHistory: [(key: Date, value: [DrinkEvent])] {
        DrinkEvent.groupedByDay(drinkHistory)
    }

    // MARK: - API Actions

    func syncNow() {
        Task { await fullSync() }
    }

    private func fullSync() async {
        guard apiService.isAuthenticated else { return }
        isLoadingAPI = true
        syncError = nil
        defer { isLoadingAPI = false }

        do {
            let goal = try await apiService.fetchCurrentGoal()
            userGoal = goal
            hydrationData.goalOz = goal.goalOz
            saveGoalPreference(goal.goalOz)

            let now = Date()
            let startOfWeek = Calendar.current.date(byAdding: .day, value: -7, to: now)!
            let events = try await apiService.fetchHydrationEvents(start: startOfWeek, end: now)
            mergeEvents(events)

            _ = try await apiService.fetchCurrentUser()
        } catch {
            syncError = error.localizedDescription
        }
    }

    func loadTodaysData() async {
        if apiService.isAuthenticated {
            await fullSync()
        }
    }

    // MARK: - Manual Drink Entry

    func addManualDrink(oz: Float) {
        let event = DrinkEvent(
            timestamp: Date(),
            amountOz: oz,
            source: .manual
        )
        drinkHistory.append(event)
        drinkHistory.sort { $0.timestamp > $1.timestamp }
        hydrationData.rebuildFromEvents()
        hydrationData.drinkEvents = drinkHistory
        pushGlassesUpdate()
        scheduleRemindersIfNeeded()
    }

    // MARK: - Goal Setting

    func updateGoal(_ oz: Float) {
        userGoal = UserGoal(goalOz: oz, source: .local)
        hydrationData.goalOz = oz
        saveGoalPreference(oz)
        pushGlassesUpdate()
    }

    // MARK: - Notifications

    func requestNotificationPermission() {
        Task {
            let center = UNUserNotificationCenter.current()
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                notificationsEnabled = granted
                defaults.set(granted, forKey: "notificationsEnabled")
                if granted { scheduleRemindersIfNeeded() }
            } catch {
                notificationsEnabled = false
            }
        }
    }

    private func scheduleRemindersIfNeeded() {
        guard notificationsEnabled else { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["hydration.reminder"])

        guard hydrationData.percentComplete < 100 else { return }

        let content = UNMutableNotificationContent()
        content.title = "Time to hydrate!"
        content.body = "You've had \(displayDailyAmount) of your \(displayGoal) goal today."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 7200, repeats: true)
        let request = UNNotificationRequest(
            identifier: "hydration.reminder",
            content: content,
            trigger: trigger
        )
        center.add(request)

        // Mirror the reminder as a toast on the Rokid glasses HUD
        let toastText = "Drink up! \(displayDailyAmount) / \(displayGoal)"
        bridgeService.sendToast(toastText)
    }

    // MARK: - BLE Bottle Integration

    func startBLEScan() {
        bleManager.startScanning()
    }

    func stopBLEScan() {
        bleManager.stopScanning()
    }

    func connectToBottle(_ peripheral: CBPeripheral) {
        bleManager.connect(to: peripheral)
    }

    func disconnectBottle() {
        bleManager.disconnect()
    }

    func requestBLESync() {
        bleManager.requestSync()
    }

    // MARK: - Private Helpers

    private func wireSubscriptions() {
        // Forward BLE bottle readings to the HUD
        bleManager.readingSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] reading in
                guard let self else { return }
                self.hydrationData.applyBLEReading(
                    oz: reading.hydrationOz,
                    temperature: reading.temperatureF,
                    battery: reading.batteryPercent,
                    drinkTime: reading.lastDrinkTime
                )
                self.pushGlassesUpdate()
                self.scheduleRemindersIfNeeded()
            }
            .store(in: &cancellables)

        $useMetric
            .dropFirst()
            .sink { [weak self] value in
                self?.defaults.set(value, forKey: "useMetric")
            }
            .store(in: &cancellables)
    }

    private func mergeEvents(_ incoming: [DrinkEvent]) {
        var existingIDs = Set(drinkHistory.map { $0.id })
        for event in incoming where !existingIDs.contains(event.id) {
            drinkHistory.append(event)
            existingIDs.insert(event.id)
        }
        drinkHistory.sort { $0.timestamp > $1.timestamp }
        hydrationData.drinkEvents = drinkHistory
        hydrationData.rebuildFromEvents()
    }

    /// Push the current hydration snapshot to the Rokid glasses HUD.
    private func pushGlassesUpdate() {
        bridgeService.broadcastHydrationData(hydrationData)
    }

    private func loadPreferences() {
        if let savedGoal = defaults.object(forKey: "goalOz") as? Float {
            userGoal = UserGoal(goalOz: savedGoal, source: .local)
            hydrationData.goalOz = savedGoal
        }
        useMetric            = defaults.bool(forKey: "useMetric")
        notificationsEnabled = defaults.bool(forKey: "notificationsEnabled")
    }

    private func saveGoalPreference(_ oz: Float) {
        defaults.set(oz, forKey: "goalOz")
    }
}

// MARK: - Supporting Types

struct HourlyIntake: Identifiable {
    let id = UUID()
    let hour: Int
    let date: Date
    let amountOz: Float
}
