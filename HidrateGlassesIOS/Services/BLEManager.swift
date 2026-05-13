import Foundation
import CoreBluetooth
import Combine

// MARK: - UUIDs

private let hidrateServiceUUID        = CBUUID(string: "1BC5FFA0-0200-62AB-E411-F254E005DBD3")
private let hydrationCharUUID         = CBUUID(string: "1BC5FFA1-0200-62AB-E411-F254E005DBD3")
private let temperatureCharUUID       = CBUUID(string: "1BC5FFA2-0200-62AB-E411-F254E005DBD3")
private let batteryCharUUID           = CBUUID(string: "1BC5FFA3-0200-62AB-E411-F254E005DBD3")
private let lastDrinkCharUUID         = CBUUID(string: "1BC5FFA4-0200-62AB-E411-F254E005DBD3")

// MARK: - BLE Reading

struct BLEReading {
    var hydrationOz: Float
    var temperatureF: Float
    var batteryPercent: Int
    var lastDrinkTime: Date?
}

// MARK: - BLE Manager

@MainActor
final class BLEManager: NSObject, ObservableObject {

    // MARK: Published State
    @Published var discoveredBottles: [CBPeripheral] = []
    @Published var connectedBottle: CBPeripheral?
    @Published var latestReading: BLEReading?
    @Published var isScanning: Bool = false
    @Published var connectionState: ConnectionState = .disconnected
    @Published var lastError: String?

    enum ConnectionState: Equatable {
        case disconnected
        case scanning
        case connecting
        case connected(peripheralName: String)
        case failed(reason: String)
    }

    // MARK: Subjects (for downstream consumption)
    let readingSubject = PassthroughSubject<BLEReading, Never>()

    // MARK: Private
    private var centralManager: CBCentralManager!
    private var activePeripheral: CBPeripheral?
    private var pendingReading = PendingReading()

    private struct PendingReading {
        var hydrationOz: Float?
        var temperatureF: Float?
        var batteryPercent: Int?
        var lastDrinkTime: Date?
    }

    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: .main,
                                          options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    // MARK: - Public API

    func startScanning() {
        guard centralManager.state == .poweredOn else {
            lastError = "Bluetooth is not powered on."
            return
        }
        discoveredBottles.removeAll()
        isScanning = true
        connectionState = .scanning
        centralManager.scanForPeripherals(withServices: [hidrateServiceUUID],
                                          options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScanning() {
        centralManager.stopScan()
        isScanning = false
        if case .scanning = connectionState {
            connectionState = .disconnected
        }
    }

    func connect(to peripheral: CBPeripheral) {
        stopScanning()
        connectionState = .connecting
        activePeripheral = peripheral
        centralManager.connect(peripheral, options: nil)
    }

    func disconnect() {
        guard let peripheral = activePeripheral else { return }
        centralManager.cancelPeripheralConnection(peripheral)
    }

    /// Requests an immediate read of all characteristics.
    func requestSync() {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected else { return }
        peripheral.services?.forEach { service in
            service.characteristics?.forEach { char in
                peripheral.readValue(for: char)
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                lastError = nil
            case .poweredOff:
                connectionState = .disconnected
                lastError = "Bluetooth is powered off. Please enable Bluetooth."
            case .unauthorized:
                lastError = "Bluetooth access denied. Check Settings → Privacy → Bluetooth."
            case .unsupported:
                lastError = "This device does not support Bluetooth LE."
            case .resetting, .unknown:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        Task { @MainActor in
            guard !discoveredBottles.contains(where: { $0.identifier == peripheral.identifier }) else { return }
            discoveredBottles.append(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            connectedBottle = peripheral
            activePeripheral = peripheral
            connectionState = .connected(peripheralName: peripheral.name ?? "HidrateSpark Bottle")
            peripheral.delegate = self
            peripheral.discoverServices([hidrateServiceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            connectionState = .failed(reason: error?.localizedDescription ?? "Unknown error")
            lastError = error?.localizedDescription
            activePeripheral = nil
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            connectedBottle = nil
            activePeripheral = nil
            connectionState = .disconnected
            if let error = error {
                lastError = "Disconnected: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard error == nil, let services = peripheral.services else {
                lastError = error?.localizedDescription
                return
            }
            for service in services where service.uuid == hidrateServiceUUID {
                peripheral.discoverCharacteristics(
                    [hydrationCharUUID, temperatureCharUUID, batteryCharUUID, lastDrinkCharUUID],
                    for: service
                )
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor in
            guard error == nil, let characteristics = service.characteristics else {
                lastError = error?.localizedDescription
                return
            }
            for char in characteristics {
                // Read initial values
                peripheral.readValue(for: char)
                // Subscribe to notifications where available
                if char.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: char)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            guard error == nil, let data = characteristic.value else { return }
            parseCharacteristic(uuid: characteristic.uuid, data: data)
        }
    }

    // MARK: Private Parsing

    private func parseCharacteristic(uuid: CBUUID, data: Data) {
        switch uuid {
        case hydrationCharUUID:
            // 4-byte little-endian float representing oz since last sync
            if data.count >= 4 {
                let oz: Float = data.withUnsafeBytes { $0.load(as: Float.self) }
                pendingReading.hydrationOz = oz
            }

        case temperatureCharUUID:
            // 4-byte little-endian float representing Fahrenheit
            if data.count >= 4 {
                let tempF: Float = data.withUnsafeBytes { $0.load(as: Float.self) }
                pendingReading.temperatureF = tempF
            }

        case batteryCharUUID:
            // 1-byte unsigned integer 0-100
            if let byte = data.first {
                pendingReading.batteryPercent = Int(byte)
            }

        case lastDrinkCharUUID:
            // 8-byte Unix timestamp (seconds since epoch) as UInt64 little-endian
            if data.count >= 8 {
                let ts: UInt64 = data.withUnsafeBytes { $0.load(as: UInt64.self) }
                pendingReading.lastDrinkTime = Date(timeIntervalSince1970: TimeInterval(ts))
            }

        default:
            break
        }

        // Emit a reading whenever we have at least hydration + battery
        if let oz = pendingReading.hydrationOz,
           let battery = pendingReading.batteryPercent {
            let reading = BLEReading(
                hydrationOz: oz,
                temperatureF: pendingReading.temperatureF ?? 72.0,
                batteryPercent: battery,
                lastDrinkTime: pendingReading.lastDrinkTime
            )
            latestReading = reading
            readingSubject.send(reading)
        }
    }
}
