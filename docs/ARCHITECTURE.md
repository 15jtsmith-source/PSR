# PSR architecture

## Layers
```
SwiftUI Features (Home, Scanner, Player, Ham, Map, Alerts, Favorites, Settings, Search)
        │  @Environment(AppModel.self)
AppModel  ── dependency container: owns every service, wires settings/geocoding closures
        │
Services (@MainActor @Observable)                Radio (@MainActor @Observable + actors)
  AudioPlayerService  AVPlayer, reconnect         RadioController   unified state, PTT safety
  AlertService        NWS client, notifications     ├─ RigctldClient (actor, Network.framework TCP)
  RepeaterService     HearHamDirectory (actor)      │    └─ RigctlProtocol (pure parser)
                      RepeaterBookClient            └─ BenshiBLEManager (CoreBluetooth)
  LocationService     CoreLocation + geocoding           └─ BenshiProtocol (pure bit codec)
  FacilityService     MapKit POI
        │
Core: Models · Theme · JSONStore · KeychainStore · HTTPClient · SettingsStore · LibraryStore
```

## Concurrency
- UI-facing services are `@MainActor @Observable`. SwiftUI re-renders from Observation tracking.
- I/O-heavy or stateful protocol work runs in actors (`HearHamDirectory`, `RigctldClient`).
- Protocol codecs (`RigctlStreamParser`, `BenshiMessage`/`BitReader`/`BitWriter`) are pure value types with unit tests.

## Persistence
- Settings: `UserDefaults` (JSON, tolerant decoding so new keys never wipe old settings).
- Library (feeds, favorites, channel lists, saved places, recents): JSON files in Application Support.
- Credentials (RepeaterBook token): iOS Keychain (`AfterFirstUnlockThisDeviceOnly`).
- Repeater directory: the raw HearHam JSON is cached and refreshed weekly. The cached copy is still used if a refresh fails.

## Reliability behaviors
- **Audio:** stall watchdog (15 s), exponential-backoff reconnect (1→30 s, 10 tries), reconnect when the network returns (NWPathMonitor), interruption handling, live-edge rejoin on resume.
- **Alerts:** 2-minute foreground polling, `BGAppRefreshTask` in the background, dedupe of notified IDs, zone-geometry resolution for alerts issued without polygons.
- **rigctld:** serialized commands, per-command timeout, late-reply discard by echoed command name, explicit close handling.
- **PTT:** gated by connection type, callsign and license acknowledgment. Hard time limit, unkey on background/disconnect, retried unkey, activity log.

## Extending

### Add a scanner audio provider
Feeds are plain `AudioFeed` values with a `streamURL`. A provider with an API (for example, a licensed catalog you obtain) only needs to produce `[AudioFeed]`. Add a service similar to `RepeaterService` that returns feeds for a `GeoPoint`, and merge its results into `ScannerView.filtered` / `HomeView.nearbyFeeds()`. Keep API keys in `KeychainStore`.

### Add a repeater source
Write a client that maps records to `Repeater` (see `RepeaterBookClient.repeater(from:)`), give it a `RepeaterSource` case with attribution, and call it from `RepeaterService.search` / `loadNearby`. `dedupe` merges duplicate listings across sources.

### Add a radio link
Implement the transport (TCP, BLE, etc.), add a `RadioController.Link` case, and map its state into the controller's unified properties (`frequencyHz`, `isTransmitting`, `signal`…). Route PTT only through `pttDown()`/`pttUp()` so the safety gates always apply.

### Add an alert source
Map the source's records to `EmergencyAlert` (CAP fields), then merge them in `AlertService.refresh`. `AlertKind.classify(event:)` categorizes by CAP event name.

## Rejected data sources (and why)
- **Broadcastify Live Feed Catalog**: $2,500/month, not licensed for new scanner-style apps, and re-streaming is prohibited.
- **Broadcastify Calls API**: needs approval for App Store apps, and the developer docs are only available to approved developers.
- **FEMA IPAWS (OpenFEMA archive)**: published with a 24-hour delay, so it isn't usable for live alerts. The live IPAWS feed requires a FEMA agreement.
- **OpenRepeater API**: 30 requests per key per day, and its license terms are unclear.
