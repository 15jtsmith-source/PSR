import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var rbToken = ""
    @State private var showLocationPicker = false
    @State private var syncing = false

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                // Monitoring
                Section("Monitoring area") {
                    Button { showLocationPicker = true } label: {
                        HStack {
                            Label(model.monitoredName, systemImage: "location.viewfinder")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(PSRTheme.textSecondary)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Search radius: \(Int(settings.value.searchRadiusMiles)) mi")
                        Slider(value: $settings.value.searchRadiusMiles, in: 5...100, step: 5)
                    }
                }

                // Alerts
                Section {
                    Toggle("Alert notifications", isOn: $settings.value.notificationsEnabled)
                        .onChange(of: settings.value.notificationsEnabled) { _, on in
                            if on { Task { await model.alerts.requestNotificationPermission() } }
                        }
                    if settings.value.notificationsEnabled && !model.alerts.notificationsAuthorized {
                        Button("Allow notifications in iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                    Picker("Notify at severity", selection: $settings.value.minimumNotifySeverity) {
                        ForEach([AlertSeverity.minor, .moderate, .severe, .extreme], id: \.self) { Text("\($0.rawValue)+").tag($0) }
                    }
                    NavigationLink("Alert types (\(settings.value.enabledAlertKinds.count) of \(AlertKind.allCases.count))") {
                        AlertKindsView()
                    }
                } header: {
                    Text("Emergency alerts")
                } footer: {
                    Text("Notifications come from National Weather Service alerts for your monitoring area. iOS decides when background checks run, so they can be delayed. Keep iPhone Emergency Alerts on for immediate official warnings.")
                }

                // Radio
                Section {
                    TextField("Your callsign (e.g. KD2ABC)", text: $settings.value.callsign)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    if !settings.value.callsign.isEmpty && !settings.value.hasValidCallsign {
                        Text("That doesn't look like a valid callsign.").font(.caption).foregroundStyle(PSRTheme.warn)
                    }
                    Toggle(isOn: $settings.value.licenseAcknowledged) {
                        Text("I hold a valid amateur radio license for the frequencies I transmit on, and I'm responsible for every transmission.")
                            .font(.footnote)
                    }
                    Stepper("Transmit time limit: \(settings.value.maxTransmitSeconds) s",
                            value: $settings.value.maxTransmitSeconds, in: 15...300, step: 15)
                } header: {
                    Text("Radio & transmit safety")
                } footer: {
                    Text("PSR never transmits on its own. PTT works only while you hold the button, only with a callsign and this acknowledgement, and unkeys automatically at the time limit or when the app leaves the screen.")
                }

                // Audio
                Section("Audio") {
                    Toggle("Automatically reconnect streams", isOn: $settings.value.autoReconnect)
                        .onChange(of: settings.value.autoReconnect) { _, v in model.player.autoReconnect = v }
                }

                // Dashboard
                Section {
                    NavigationLink("Customize Home dashboard") { DashboardEditor() }
                }

                // Data sources
                Section {
                    sourceRow("National Weather Service alerts", status: "Free · no key", ok: true)
                    sourceRow("HearHam repeater directory",
                              status: model.repeaters.directoryCount > 0
                                ? "\(model.repeaters.directoryCount) listings · \(Fmt.relativeString(model.repeaters.lastSync))"
                                : "Not downloaded yet",
                              ok: model.repeaters.directoryCount > 0)
                    Button(syncing ? "Updating…" : "Update repeater directory now") {
                        Task { syncing = true; await model.repeaters.syncDirectory(force: true); syncing = false }
                    }
                    .disabled(syncing)
                    sourceRow("Apple Maps departments (police/fire/hospital)", status: "Free · on-device", ok: true)
                    sourceRow("Scanner audio", status: "\(model.library.feeds.count) authorized streams you added", ok: !model.library.feeds.isEmpty)
                    sourceRow("Broadcastify", status: "Licensed · opens externally", ok: false)
                    TextField("Contact email (sent in User-Agent)", text: $settings.value.contactEmail)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: {
                    Text("Data sources")
                } footer: {
                    Text("NWS asks API users to identify their app with contact info so they can reach you about problems. It's optional.")
                }

                Section {
                    Toggle("Use RepeaterBook", isOn: $settings.value.useRepeaterBook)
                    SecureField("RepeaterBook API token", text: $rbToken)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit { model.settings.repeaterBookToken = rbToken }
                    TextField("Registered User-Agent", text: $settings.value.repeaterBookUserAgent)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Save token to Keychain") { model.settings.repeaterBookToken = rbToken }
                        .disabled(rbToken.isEmpty)
                    Button("Request RepeaterBook API access") {
                        if let url = URL(string: "https://www.repeaterbook.com/wiki/doku.php?id=api") { openURL(url) }
                    }
                } header: {
                    Text("RepeaterBook (optional)")
                } footer: {
                    Text("Since March 2026 RepeaterBook's API requires approval. Apply with your callsign, then enter the per-user token and the exact User-Agent you registered. Personal, non-commercial use only. The token is stored in the iOS Keychain.")
                }

                // About
                Section("About") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PUBLIC SAFETY RADIO").font(.headline.weight(.heavy))
                        Text("YOUR WORLD. YOUR SIGNALS.").font(.caption.weight(.bold)).foregroundStyle(PSRTheme.signal)
                        Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")")
                            .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                    }
                    Text("PSR plays only streams you add and are authorized to hear. It does not decrypt encrypted radio traffic or bypass any access restriction. Monitoring laws vary by state, especially for mobile scanner use; check yours. Not a substitute for official emergency instructions. Call 911 in an emergency.")
                        .font(.caption).foregroundStyle(PSRTheme.textSecondary)
                    Text("Data: National Weather Service; HearHam.com; RepeaterBook.com (when enabled); Apple Maps. Benshi BLE protocol documented by the open-source benlink project.")
                        .font(.caption2).foregroundStyle(PSRTheme.textSecondary)
                }
            }
            .psrScreen()
            .navigationTitle("Settings")
            .sheet(isPresented: $showLocationPicker) { LocationPickerView() }
            .onAppear { rbToken = model.settings.repeaterBookToken }
        }
    }

    private func sourceRow(_ title: String, status: String, ok: Bool) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed").foregroundStyle(ok ? PSRTheme.ok : PSRTheme.textSecondary)
            VStack(alignment: .leading) {
                Text(title)
                Text(status).font(.caption).foregroundStyle(PSRTheme.textSecondary)
            }
        }
    }
}

struct AlertKindsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        List {
            ForEach(AlertKind.allCases) { kind in
                Toggle(isOn: Binding(
                    get: { settings.value.enabledAlertKinds.contains(kind) },
                    set: { on in
                        if on { if !settings.value.enabledAlertKinds.contains(kind) { settings.value.enabledAlertKinds.append(kind) } }
                        else { settings.value.enabledAlertKinds.removeAll { $0 == kind } }
                    })) {
                    Label(kind.title, systemImage: kind.systemImage)
                }
            }
        }
        .psrScreen()
        .navigationTitle("Alert Types")
    }
}

struct DashboardEditor: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        List {
            Section {
                ForEach(settings.value.dashboardSections) { s in
                    Label(s.title, systemImage: "line.3.horizontal")
                }
                .onMove { settings.value.dashboardSections.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { settings.value.dashboardSections.remove(atOffsets: $0) }
            } header: {
                Text("Shown (drag to reorder)")
            }
            let hidden = DashboardSection.allCases.filter { !settings.value.dashboardSections.contains($0) }
            if !hidden.isEmpty {
                Section("Hidden") {
                    ForEach(hidden) { s in
                        Button { settings.value.dashboardSections.append(s) } label: {
                            Label(s.title, systemImage: "plus.circle")
                        }
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .psrScreen()
        .navigationTitle("Dashboard")
    }
}
