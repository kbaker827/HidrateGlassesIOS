# HidrateGlasses iOS

[![Buy Me a Coffee](https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png)](https://buymeacoffee.com/goofoo)

An iOS companion app that bridges HidrateSpark smart water bottles to Rokid AR glasses, showing real-time hydration data in your field of view.

## Architecture Overview

```
HidrateSpark Bottle  ──BLE──►  iOS App  ──BLE GATT──►  Rokid CXR-M Glasses
                                  │
                                  │ OAuth2/REST
                                  ▼
                          HidrateSpark Cloud API
```

- **BLEManager** scans for and connects to HidrateSpark bottles using CoreBluetooth.
- **HidrateAPIService** authenticates via OAuth2 PKCE and syncs historical hydration events and daily goals.
- **RokidBridgeService** connects directly to Rokid CXR-M glasses over **Bluetooth LE GATT** (CoreBluetooth) and pushes live hydration data to a custom HUD view on the glasses display.

---

## Requirements

- Xcode 15.2+ (Swift 5.9+)
- iOS 17.0+ deployment target
- A HidrateSpark smart water bottle (HidrateSpark PRO, STEEL, or TAP)
- A HidrateSpark developer account (to obtain OAuth2 client credentials)
- Rokid CXR-M AR glasses with BLE pairing mode available

---

## Setup

### 1. Clone the repository

```bash
git clone https://github.com/yourname/HidrateGlassesIOS.git
cd HidrateGlassesIOS
```

### 2. Open in Xcode

Open `HidrateGlassesIOS.xcodeproj` (or the `.xcworkspace` if using SPM/CocoaPods) in Xcode 15+.

### 3. Configure HidrateSpark OAuth2 credentials

The app uses the HidrateSpark OAuth2 PKCE flow. You need a `client_id` registered with HidrateSpark.

Edit `HidrateGlassesIOS/Services/HidrateAPIService.swift` and set:

```swift
private let clientID = "YOUR_HIDRATE_CLIENT_ID"
private let redirectURI = "hidratepro://oauth/callback"
```

Register the URL scheme `hidratepro` in your app's Info.plist under `CFBundleURLTypes`.

### 4. Configure Rokid developer credentials

A `ROKID_CLIENT_SECRET` is required to authenticate with Rokid's developer platform for access to CXR features. Obtain yours from the Rokid developer portal at **ar.rokid.com**.

Add it to your build environment or a local config file (do not commit secrets):

```swift
// In RokidBridgeService.swift or a separate Secrets.swift (gitignored):
private let rokidClientSecret = "YOUR_ROKID_CLIENT_SECRET"
```

### 5. Sign & Capabilities

In Xcode > Signing & Capabilities:
- Select your development team.
- Enable **Background Modes** → check **Uses Bluetooth LE accessories** and **Acts as Bluetooth LE accessory**.
- Ensure the `NSBluetoothAlwaysUsageDescription` and `NSBluetoothPeripheralUsageDescription` keys are set in Info.plist.

---

## Pairing Rokid Glasses

The Rokid CXR-M SDK is **Android-only**. On iOS, this app implements the same CXR BLE GATT protocol directly via CoreBluetooth — which is exactly what the Android SDK does under the hood. No third-party SDK is required.

### How pairing works

1. Put your Rokid CXR-M glasses into **BLE pairing mode** (hold the power button until the pairing indicator appears — see your glasses manual).
2. Launch HidrateGlasses iOS. The app requests Bluetooth permission on first launch.
3. In **Settings → Rokid AR Glasses (BLE)**, tap **Start Scan**.
   - The app scans for BLE peripherals whose name starts with `"Rokid"` or that advertise the CXR GATT service UUID (`6E400001-B5A3-F393-E0A9-E50E24DCCA9E`).
4. Once discovered, the app connects automatically and subscribes to the notify characteristic.
5. The hydration HUD opens on the glasses display immediately after GATT service discovery.
6. If the glasses disconnect, the app retries the scan automatically.

### GATT details

| Role | UUID |
|---|---|
| CXR Primary Service | `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` |
| Command (write w/o response) | `6E400002-B5A3-F393-E0A9-E50E24DCCA9E` |
| Events (notify) | `6E400003-B5A3-F393-E0A9-E50E24DCCA9E` |

---

## HidrateSpark Bottle Pairing

1. Open the HidrateSpark app first and pair your bottle to your HidrateSpark account.
2. On the Home screen, tap **Scan** to discover your bottle.
3. Tap the bottle name to connect. The status badge turns green.
4. The app reads:
   - **Hydration characteristic** (oz consumed since last sync)
   - **Temperature** (Fahrenheit)
   - **Battery** percentage
   - **Last drink timestamp**

HidrateSpark BLE Service UUID: `1BC5FFA0-0200-62AB-E411-F254E005DBD3`

---

## Rokid Glasses HUD

### Message channel format (JSON over BLE notify characteristic)

All messages sent to the glasses follow this JSON structure:

```json
{ "channel": "Sys", "cmd": "<command>", ...fields }
```

| Command | Description |
|---|---|
| `CustomView_Open` | Opens a custom layout on the glasses display |
| `CustomView_Update` | Incrementally updates named elements in the layout |
| `CustomView_Close` | Closes the custom view |
| `GlobalMsg` | Shows a toast notification overlay |
| `WordTips_SendData` | Sends a simple text overlay |

### Hydration HUD layout

Sent as `CustomView_Open` when the glasses first connect:

```json
{
  "type": "column",
  "children": [
    { "type": "text",     "id": "title",     "text": "Hydration",      "size": 18, "bold": true },
    { "type": "progress", "id": "ring",      "value": 0.0,             "color": "#4FC3F7" },
    { "type": "text",     "id": "intake",    "text": "0 / 0 oz",      "size": 24 },
    { "type": "text",     "id": "lastDrink", "text": "Last drink: --", "size": 14 },
    { "type": "text",     "id": "temp",      "text": "Temp: --°F",    "size": 14 }
  ]
}
```

On every hydration update, a `CustomView_Update` message patches the named elements:

```json
{
  "channel": "Sys",
  "cmd": "CustomView_Update",
  "data": {
    "ring":      { "value": 0.66 },
    "intake":    { "text": "42.5 / 64 oz" },
    "lastDrink": { "text": "Last: 12 min ago" },
    "temp":      { "text": "Temp: 72.3°F" }
  }
}
```

Drink reminders are delivered as `GlobalMsg` toasts:

```json
{ "channel": "Sys", "cmd": "GlobalMsg", "type": 1, "content": "Drink up! 42.5 / 64 oz", "show": true }
```

---

## HidrateSpark API

| Endpoint | Description |
|---|---|
| `POST /oauth/token` | Exchange auth code for access token |
| `GET /user/me` | Fetch user profile |
| `GET /hydration_events?start=&end=` | List drink events in ISO8601 range |
| `GET /goals/current` | Fetch today's daily goal |

Tokens are stored securely in the iOS Keychain via `KeychainService`. They refresh automatically on expiry.

---

## Notification Reminders

Enable **Hydration Reminders** in Settings. The app schedules local `UNUserNotificationCenter` alerts when you are behind your hourly hydration pace. The same reminder message is mirrored as a `GlobalMsg` toast to the Rokid glasses.

---

## Project Structure

```
HidrateGlassesIOS/
├── App/
│   ├── HidrateGlassesApp.swift      Entry point, app lifecycle
│   └── ContentView.swift            Tab container
├── Models/
│   ├── HydrationData.swift          Aggregate daily hydration state
│   ├── DrinkEvent.swift             A single drink record
│   └── UserGoal.swift               Daily goal from API or local setting
├── Services/
│   ├── BLEManager.swift             CoreBluetooth: HidrateSpark bottle scanning & GATT
│   ├── HidrateAPIService.swift      REST + OAuth2 PKCE
│   └── RokidBridgeService.swift     CoreBluetooth: Rokid CXR-M BLE GATT integration
├── ViewModels/
│   └── HydrationViewModel.swift     Combines all services, drives UI
└── Views/
    ├── HomeView.swift               Main dashboard
    ├── HistoryView.swift            Drink history + Charts
    ├── SettingsView.swift           Preferences & account
    └── Components/
        ├── HydrationRingView.swift  Animated progress ring
        └── DrinkEventRow.swift      Single history row
```

---

## License

MIT License. See LICENSE file.
