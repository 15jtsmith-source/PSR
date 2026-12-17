# PUBLIC SAFETY RADIO (PSR)
**YOUR WORLD. YOUR SIGNALS.**

An iPhone app (Swift / SwiftUI, iOS 17+) for monitoring public-safety audio, emergency alerts and amateur radio repeaters, and for controlling compatible ham radios. Everything it shows comes from real sources. There are no simulated feeds, fake frequencies or placeholder alerts, and when something is unavailable the app says so.

---

## 1. What works and where the data comes from

| Feature | Source | Key / cost | Status |
|---|---|---|---|
| Weather & emergency alerts (tornado, severe t-storm, flash flood, winter, hurricane, evacuation, shelter-in-place, civil danger, law enforcement, child abduction, 911 outage…) | National Weather Service `api.weather.gov` | Free, no key (User-Agent required) | ✅ Live polygons and zone outlines, notifications |
| Repeater directory (~20k listings) | HearHam.com JSON API (free for apps) | Free, no key | ✅ Cached on the phone and refreshed weekly |
| Repeater directory (optional, larger) | RepeaterBook Export API | **Approval required** (per-user token + registered User-Agent), personal use only | ✅ Used when you enter a token in Settings |
| Police / fire / hospital locations | Apple Maps points of interest (MapKit) | Free | ✅ |
| Scanner audio | **Streams you add and are authorized to play**: agency streams, Icecast/SHOUTcast, HLS `.m3u8`, `.pls`/`.m3u`, your own trunk-recorder / rdio-scanner / Icecast server | Free | ✅ Background audio, lock screen, auto-reconnect |
| Broadcastify feeds | Broadcastify | Live Feed Catalog API is **$2,500/month**, and Broadcastify **isn't licensing new scanner-style apps**. The Calls API needs approval for App Store apps | ⚠️ PSR saves links and opens them in Broadcastify; it does not re-stream their audio |
| NOAA Weather Radio | 7 fixed VHF channels (162.400–162.550 MHz) | n/a | ✅ Tunes a connected radio. NWS publishes no official internet audio stream |
| Radio control over Wi-Fi | Hamlib `rigctld` (TCP 4532), ~300 radio models | Needs a computer or Raspberry Pi connected to the radio | ✅ Frequency, mode, shift/offset/tone, S-meter, **PTT** |
| Radio control over Bluetooth LE | Benshi protocol: BTECH UV-PRO / GMRS-PRO, Vero VR-N76 / VR-N7500, RadioOddity GA-5WB | The radio itself | ✅ TX/RX/RSSI status, channel readout, program a repeater into a channel (after you confirm) |

### Not possible on iOS, and what PSR does instead
- **Automatic "nearby police feeds."** The only national catalog is Broadcastify's licensed one. Instead, you build your own library, sorted by distance, and save Broadcastify links that open externally.
- **Classic-Bluetooth serial radios (Kenwood TH-D74/D75 and similar) and USB CAT cables.** iOS only allows these for Apple MFi-certified accessories. Use `rigctld` on a computer instead.
- **Icom LAN protocol (IC-705/9700/7610).** It's proprietary. Run **wfview** with its rigctld server and connect PSR to it.
- **PTT over Bluetooth LE on Benshi radios.** Audio and PTT use Classic Bluetooth, which iOS won't give third-party apps. Use rigctld for PTT.
- **Instant background alerts.** iOS decides when background refresh runs. PSR checks every 2 minutes while it's open and opportunistically in the background. Keep iPhone **Emergency Alerts** on: that's the official real-time path.
- **Encrypted traffic.** PSR never decrypts encrypted radio traffic or bypasses access restrictions.

---

## 2. Installing on your iPhone

Building an iPhone app requires **Xcode on a Mac**. Your linked computer runs Windows, so there are three ways to do it.

### Option A: a Mac with Xcode 16 or newer (simplest)
1. Install Xcode from the Mac App Store and sign in with your Apple ID (Xcode → Settings → Accounts). A free Apple ID works.
2. Open `PSR.xcodeproj`.
3. Edit `Config/Signing.xcconfig` and set `BUNDLE_ID_PREFIX` to something unique, e.g. `com.yourlastname`.
4. Select the **PSR** target → *Signing & Capabilities* → choose your **Team**.
5. Connect your iPhone with a cable and trust the computer. On the iPhone, turn on **Settings → Privacy & Security → Developer Mode** and restart.
6. Choose your iPhone as the run destination and press **▶ Run** (⌘R).
7. If iOS says the developer is untrusted, go to **Settings → General → VPN & Device Management** and trust your Apple ID.

With a free Apple ID the app stops launching after **7 days**; press Run again to renew it. A paid Apple Developer account ($99/year) gives 1-year installs and TestFlight.

### Option B: Windows only (cloud build + Sideloadly)
1. Create a **private** GitHub repository and upload this folder.
2. The included workflow (`.github/workflows/build.yml`) runs on GitHub's macOS runners. It **runs the unit tests** and builds `PSR-unsigned.ipa`. Download it from the run's *Artifacts*.
3. Install **Sideloadly** on Windows, plus iTunes and iCloud from Apple's website (not the Microsoft Store versions).
4. Connect the iPhone, drag in the `.ipa`, enter your Apple ID, and click Start. Then enable Developer Mode and trust the profile as in Option A.
5. Re-sign every 7 days with a free Apple ID.

### Option C: rent a cloud Mac
Services such as MacinCloud give you a remote Mac with Xcode. Then follow Option A.

### Running the tests
In Xcode press ⌘U, or use the CI workflow. The tests cover the rigctld parser (using responses captured from a real `rigctld` 4.5.5), Benshi BLE message encoding and decoding, HearHam/RepeaterBook/NWS decoding, tone parsing, query classification and the PTT safety gate.

---

## 3. First-run setup
1. **Allow Location** (or pick a ZIP/city under *Monitoring*). This drives alerts, repeaters, departments and the map.
2. **Allow Notifications** for alert notifications.
3. **Scanner → +**: add a stream URL you're authorized to play. Use *Test Stream* to check it.
4. **Settings → Radio**: enter your **callsign** and confirm your license. PTT stays locked until you do both.
5. Optional: **Settings → RepeaterBook**: enable it and paste your approved token and registered User-Agent.

### Connecting a radio with rigctld (Wi-Fi)
On a PC, Mac or Raspberry Pi connected to the radio's CAT/USB port:
```
rigctld -m <model#> -r <serial port> -s <baud> -t 4532
# list model numbers:   rigctl -l
# example (IC-7300):    rigctld -m 3073 -r COM3 -s 115200 -t 4532
```
On Windows, install Hamlib from https://github.com/Hamlib/Hamlib/releases. Allow TCP 4532 through the firewall. In PSR go to **Ham → Radio**, enter the computer's IP address and tap Connect. For PTT audio, the radio uses its own microphone or the sound interface on that computer; PSR keys the transmitter only.

### Connecting a Benshi radio (Bluetooth LE)
Close the manufacturer's app, go to **Ham → Radio → Scan for Bluetooth radios**, and pick your radio.

---

## 4. Transmit safety
- PSR transmits only while you **press and hold** the PTT button, and never automatically.
- PTT requires a valid callsign plus your license acknowledgment.
- It unkeys automatically at the transmit time limit (default 120 s), when the app leaves the foreground, and when the connection drops. Unkey is retried and logged.
- "Tune to repeater" and "Program channel" never transmit.

---

## 5. Project layout
```
PSR.xcodeproj               Xcode 16 project (folders sync automatically; add files without editing the project)
Config/                     Info.plist additions (background audio/fetch, ATS), Signing.xcconfig
PSR/App                     App entry, root tab bar, AppModel (dependency container), notifications
PSR/Core                    Models, theme, JSON storage, Keychain, HTTP client, settings & library stores
PSR/Services                Audio player, location/geocoding, NWS alerts, repeaters (HearHam/RepeaterBook), facilities
PSR/Radio                   rigctld protocol + TCP client, Benshi BLE protocol + CoreBluetooth manager, RadioController (PTT safety)
PSR/Features/*              SwiftUI screens: Home, Scanner, Player, Ham, Map, Alerts, Favorites, Settings, Search
PSRTests                    Unit tests
.github/workflows/build.yml macOS CI: tests + unsigned IPA
docs/ARCHITECTURE.md        Architecture & extension guide
```

## 6. Verification status
This project was written in a Linux environment with no Swift compiler, so here is what was and wasn't checked:
- ✅ Every Swift file was syntax-parsed.
- ✅ The rigctld parser was written against real `rigctld` 4.5.5 output.
- ✅ The Benshi bit layouts were checked against benlink's source, with an independently computed test vector.
- ✅ The HearHam, RepeaterBook and NWS field names were checked against their documentation or live data.
- ⚠️ The project has **not yet been compiled or run on a device**. The first Xcode build (or the CI workflow) is the real compile check. If Xcode reports any errors, paste them back and I'll fix them.
- ⚠️ BLE support follows the documented protocol but hasn't been tried against physical radios.

## 7. Legal
Monitoring laws vary by state, particularly for scanner use in vehicles. Transmitting requires an appropriate license. Not a substitute for official emergency instructions; call 911 in an emergency. Repeater data: HearHam.com; "Data courtesy of RepeaterBook.com" when enabled. Benshi protocol details come from the open-source benlink project (Apache-2.0).
