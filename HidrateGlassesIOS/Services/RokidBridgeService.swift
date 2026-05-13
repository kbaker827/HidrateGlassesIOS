import Foundation
import CoreBluetooth
import Combine

// MARK: - Caps Binary Serialization
// Rokid's binary Caps format used by the CXR BLE transport:
//   type_byte (1) | length (2-byte big-endian for string/binary, omitted for
//   fixed-size types) | value_bytes
// Types: 0x01=bool, 0x02=int32, 0x03=float32, 0x04=string(UTF-8),
//        0x05=binary, 0x06=nested Caps (4-byte big-endian length prefix)

enum CapsType: UInt8 {
    case bool    = 0x01
    case int32   = 0x02
    case float32 = 0x03
    case string  = 0x04
    case binary  = 0x05
    case nested  = 0x06
}

enum CapsEncoder {
    static func encodeString(_ value: String) -> Data {
        var out = Data()
        out.append(CapsType.string.rawValue)
        let utf8 = Data(value.utf8)
        let len = UInt16(utf8.count)
        out.append(UInt8(len >> 8))
        out.append(UInt8(len & 0xFF))
        out.append(utf8)
        return out
    }

    static func encodeBool(_ value: Bool) -> Data {
        Data([CapsType.bool.rawValue, value ? 0x01 : 0x00])
    }

    static func encodeInt32(_ value: Int32) -> Data {
        var out = Data([CapsType.int32.rawValue])
        out.append(UInt8((value >> 24) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 8)  & 0xFF))
        out.append(UInt8(value         & 0xFF))
        return out
    }

    static func encodeFloat32(_ value: Float) -> Data {
        var out = Data([CapsType.float32.rawValue])
        let bits = value.bitPattern
        out.append(UInt8((bits >> 24) & 0xFF))
        out.append(UInt8((bits >> 16) & 0xFF))
        out.append(UInt8((bits >> 8)  & 0xFF))
        out.append(UInt8(bits         & 0xFF))
        return out
    }

    /// Wraps a payload as a nested Caps container (type 0x06 + 4-byte length).
    static func encodeNested(_ payload: Data) -> Data {
        var out = Data([CapsType.nested.rawValue])
        let len = UInt32(payload.count)
        out.append(UInt8((len >> 24) & 0xFF))
        out.append(UInt8((len >> 16) & 0xFF))
        out.append(UInt8((len >> 8)  & 0xFF))
        out.append(UInt8(len         & 0xFF))
        out.append(payload)
        return out
    }
}

// MARK: - Rokid GATT UUIDs
// The Rokid CXR-M glasses advertise a BLE service and expose two
// characteristics for the JSON command channel.

private enum RokidGATT {
    /// Primary CXR service advertised by the glasses
    static let serviceUUID     = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    /// Write-without-response: outgoing commands (host → glasses)
    static let commandCharUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    /// Notify: incoming events (glasses → host)
    static let notifyCharUUID  = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
}

// MARK: - Rokid Message Channel
// JSON messages sent over the BLE notify/write characteristic:
//   {"channel":"Sys","cmd":"WordTips_SendData","content":"text"}
//   {"channel":"Sys","cmd":"GlobalMsg","type":1,"content":"text","show":true}
//   {"channel":"Sys","cmd":"CustomView_Open","layout":{...}}
//   {"channel":"Sys","cmd":"CustomView_Update","data":{...}}
//   {"channel":"Sys","cmd":"CustomView_Close"}

private struct RokidMessage: Encodable {
    let channel: String
    let cmd: String
    var type: Int?
    var content: String?
    var show: Bool?
    var layout: JSONValue?
    var data: JSONValue?

    enum CodingKeys: String, CodingKey {
        case channel, cmd, type, content, show, layout, data
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(channel, forKey: .channel)
        try c.encode(cmd,     forKey: .cmd)
        if let v = type    { try c.encode(v, forKey: .type) }
        if let v = content { try c.encode(v, forKey: .content) }
        if let v = show    { try c.encode(v, forKey: .show) }
        if let v = layout  { try c.encode(v, forKey: .layout) }
        if let v = data    { try c.encode(v, forKey: .data) }
    }
}

// MARK: - JSONValue
// Recursive Encodable wrapper that handles arbitrary [String: Any] / [Any]
// dictionaries built at runtime (e.g. the HUD layout constant).

indirect enum JSONValue: Encodable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(_ any: Any) {
        switch any {
        case let v as String:        self = .string(v)
        case let v as Bool:          self = .bool(v)
        case let v as Int:           self = .int(v)
        case let v as Double:        self = .double(v)
        case let v as Float:         self = .double(Double(v))
        case let v as [Any]:         self = .array(v.map { JSONValue($0) })
        case let v as [String: Any]: self = .object(v.mapValues { JSONValue($0) })
        default:                     self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v):  try c.encode(v)
        case .int(let v):     try c.encode(v)
        case .double(let v):  try c.encode(v)
        case .bool(let v):    try c.encode(v)
        case .array(let v):   try c.encode(v)
        case .object(let v):  try c.encode(v)
        case .null:           try c.encodeNil()
        }
    }
}

// MARK: - Hydration HUD Layout
// Sent as CustomView_Open payload when the glasses first connect.
// Updated incrementally via CustomView_Update.

private let hudLayout: [String: Any] = [
    "type": "column",
    "children": [
        ["type": "text",     "id": "title",    "text": "Hydration",      "size": 18, "bold": true],
        ["type": "progress", "id": "ring",     "value": 0.0,             "color": "#4FC3F7"],
        ["type": "text",     "id": "intake",   "text": "0 / 0 oz",      "size": 24],
        ["type": "text",     "id": "lastDrink","text": "Last drink: --", "size": 14],
        ["type": "text",     "id": "temp",     "text": "Temp: --\u{00B0}F","size": 14]
    ]
]

// MARK: - RokidBridgeService

/// Manages a BLE GATT connection to Rokid CXR-M AR glasses using CoreBluetooth.
///
/// The Rokid CXR SDK is Android-only; on iOS we implement the same CXR BLE
/// GATT protocol directly via CBCentralManager — which is exactly what the
/// Android SDK does under the hood.
///
/// Flow:
///   1. Scan for peripherals named "Rokid*" or advertising the CXR service UUID.
///   2. Connect → discover CXR service → subscribe to notify characteristic.
///   3. Send CustomView_Open with the hydration HUD JSON layout.
///   4. Push CustomView_Update JSON on every hydration data change.
///   5. Send GlobalMsg toast JSON for drink reminders.
///
/// Published properties `isRunning`, `connectedClientCount`, `localIPAddress`,
/// `port`, and `lastError` are preserved so SettingsView / HomeView compile
/// without changes.
@MainActor
final class RokidBridgeService: NSObject, ObservableObject {

    // MARK: - Public Published State

    /// True while scanning or connected.
    @Published var isRunning: Bool = false
    /// Number of connected glasses (0 or 1).
    @Published var connectedClientCount: Int = 0
    /// Not applicable to BLE; retained for UI compatibility.
    @Published var localIPAddress: String = "N/A (BLE)"
    /// Not applicable to BLE; retained for UI compatibility.
    let port: UInt16 = 0
    @Published var lastError: String?
    /// Name reported by the connected glasses peripheral.
    @Published var glassesName: String?
    /// Detailed connection state for richer UI feedback.
    @Published var connectionState: ConnectionState = .idle

    // MARK: - Connection State Enum

    enum ConnectionState: Equatable {
        case idle
        case scanning
        case connecting(name: String)
        case connected(name: String)
        case failed(reason: String)
    }

    // MARK: - Private BLE State

    private var central: CBCentralManager!
    private var glassesPeripheral: CBPeripheral?
    private var commandChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var hudOpen: Bool = false
    private var pendingPayload: HydrationData?

    // MARK: - Init

    override init() {
        super.init()
        // Create CBCentralManager on the main queue so delegate callbacks
        // arrive on the main actor without additional dispatch.
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Public API

    /// Begin scanning for Rokid glasses.
    /// Mirrors the old WebSocket `start()` call so existing call-sites compile.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        guard central.state == .poweredOn else {
            // centralManagerDidUpdateState will call beginScan() once BT is ready.
            return
        }
        beginScan()
    }

    /// Stop scanning / disconnect glasses.
    /// Mirrors the old WebSocket `stop()` call.
    func stop() {
        central.stopScan()
        if let p = glassesPeripheral {
            central.cancelPeripheralConnection(p)
        }
        resetState()
    }

    /// Send a full hydration snapshot to the glasses HUD.
    /// Call this whenever hydration data changes.
    func sendHydrationUpdate(_ data: HydrationData) {
        pendingPayload = data
        guard case .connected = connectionState else { return }
        if hudOpen {
            pushHUDUpdate(data)
        } else {
            openHUD()
        }
    }

    /// Backwards-compatible wrapper — matches the signature used in HydrationViewModel.
    func broadcastHydrationData(_ data: HydrationData) {
        sendHydrationUpdate(data)
    }

    /// Send a toast notification to the glasses via GlobalMsg.
    func sendToast(_ message: String) {
        sendJSON(RokidMessage(
            channel: "Sys",
            cmd: "GlobalMsg",
            type: 1,
            content: message,
            show: true
        ))
    }

    // MARK: - Private: Scanning

    private func beginScan() {
        hudOpen = false
        connectionState = .scanning
        lastError = nil
        central.scanForPeripherals(
            withServices: [RokidGATT.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    private func resetState() {
        glassesPeripheral    = nil
        commandChar          = nil
        notifyChar           = nil
        hudOpen              = false
        pendingPayload       = nil
        glassesName          = nil
        isRunning            = false
        connectedClientCount = 0
        connectionState      = .idle
    }

    // MARK: - Private: HUD Lifecycle

    private func openHUD() {
        let msg = RokidMessage(
            channel: "Sys",
            cmd: "CustomView_Open",
            layout: JSONValue(hudLayout)
        )
        sendJSON(msg)
        hudOpen = true
        if let payload = pendingPayload {
            pushHUDUpdate(payload)
        }
    }

    private func pushHUDUpdate(_ data: HydrationData) {
        let pct = data.percentComplete / 100.0
        let intakeText = String(format: "%.1f / %.0f oz", data.dailyOz, data.goalOz)

        let lastDrinkText: String
        if let date = data.lastDrinkTime {
            let fmt = RelativeDateTimeFormatter()
            fmt.unitsStyle = .abbreviated
            lastDrinkText = "Last: \(fmt.localizedString(for: date, relativeTo: Date()))"
        } else {
            lastDrinkText = "Last drink: --"
        }

        let tempText = String(format: "Temp: %.1f\u{00B0}F", data.temperature)

        let updateDict: [String: Any] = [
            "ring":      ["value": pct],
            "intake":    ["text": intakeText],
            "lastDrink": ["text": lastDrinkText],
            "temp":      ["text": tempText]
        ]

        sendJSON(RokidMessage(
            channel: "Sys",
            cmd: "CustomView_Update",
            data: JSONValue(updateDict)
        ))
    }

    // MARK: - Private: JSON over BLE

    private func sendJSON(_ message: RokidMessage) {
        guard let char = commandChar,
              let peripheral = glassesPeripheral,
              peripheral.state == .connected else { return }

        guard let jsonData = try? JSONEncoder().encode(message) else { return }

        // BLE MTU is typically 185–517 bytes on modern iOS/hardware.
        // Chunk the payload so nothing is silently truncated.
        let mtu = peripheral.maximumWriteValueLength(for: .withoutResponse)
        guard mtu > 0 else { return }

        var offset = 0
        while offset < jsonData.count {
            let end = min(offset + mtu, jsonData.count)
            peripheral.writeValue(jsonData[offset..<end], for: char, type: .withoutResponse)
            offset = end
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension RokidBridgeService: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                if self.isRunning { self.beginScan() }
            case .poweredOff:
                self.lastError = "Bluetooth is off. Enable it to connect to Rokid glasses."
                self.resetState()
            case .unauthorized:
                self.lastError = "Bluetooth permission denied. Allow it in Settings > Privacy."
                self.resetState()
            case .unsupported:
                self.lastError = "Bluetooth LE is not supported on this device."
                self.resetState()
            default:
                break
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name ?? ""
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let isRokid = name.hasPrefix("Rokid") || advertisedServices.contains(RokidGATT.serviceUUID)
        guard isRokid else { return }

        Task { @MainActor in
            self.central.stopScan()
            self.glassesPeripheral = peripheral
            peripheral.delegate = self
            let displayName = name.isEmpty ? "Rokid Glasses" : name
            self.connectionState = .connecting(name: displayName)
            self.central.connect(peripheral, options: nil)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        Task { @MainActor in
            let name = peripheral.name ?? "Rokid Glasses"
            self.glassesName          = name
            self.connectionState      = .connected(name: name)
            self.connectedClientCount = 1
            self.lastError            = nil
            peripheral.discoverServices([RokidGATT.serviceUUID])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            let reason = error?.localizedDescription ?? "Unknown error"
            self.connectionState      = .failed(reason: reason)
            self.lastError            = "Failed to connect to Rokid glasses: \(reason)"
            self.connectedClientCount = 0
            // Retry scan automatically after a short delay
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.isRunning { self.beginScan() }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.hudOpen              = false
            self.commandChar          = nil
            self.notifyChar           = nil
            self.connectedClientCount = 0
            self.glassesName          = nil
            self.connectionState      = .idle
            if let error {
                self.lastError = "Rokid disconnected: \(error.localizedDescription)"
            }
            // Auto-reconnect if the service is still running
            if self.isRunning {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self.beginScan()
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension RokidBridgeService: CBPeripheralDelegate {

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        if let error {
            Task { @MainActor in
                self.lastError = "GATT service discovery failed: \(error.localizedDescription)"
            }
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == RokidGATT.serviceUUID }) else {
            return
        }
        peripheral.discoverCharacteristics(
            [RokidGATT.commandCharUUID, RokidGATT.notifyCharUUID],
            for: service
        )
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            Task { @MainActor in
                self.lastError = "GATT characteristic discovery failed: \(error.localizedDescription)"
            }
            return
        }

        var foundCommand = false
        for char in service.characteristics ?? [] {
            switch char.uuid {
            case RokidGATT.commandCharUUID:
                Task { @MainActor in self.commandChar = char }
                foundCommand = true
            case RokidGATT.notifyCharUUID:
                peripheral.setNotifyValue(true, for: char)
                Task { @MainActor in self.notifyChar = char }
            default:
                break
            }
        }

        if foundCommand {
            Task { @MainActor in self.openHUD() }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        // Handle incoming events from the glasses (ACKs, button presses, etc.)
        guard error == nil,
              characteristic.uuid == RokidGATT.notifyCharUUID,
              let data = characteristic.value,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

        // Parse glass-initiated messages; extend here as needed.
        let cmd = json["cmd"] as? String ?? ""
        Task { @MainActor in
            switch cmd {
            case "CustomView_Closed":
                // Glasses closed the view — reopen on next update
                self.hudOpen = false
            default:
                break
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            Task { @MainActor in
                self.lastError = "BLE write failed: \(error.localizedDescription)"
            }
        }
    }
}
