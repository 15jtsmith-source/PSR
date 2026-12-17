import SwiftUI
import UserNotifications

@main
struct PSRApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        appearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(PSRTheme.signal)
                .task {
                    NotificationRouter.shared.onOpenAlert = { id in
                        model.pendingAlertID = id
                        model.selectedTab = .alerts
                    }
                    await model.bootstrap()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                let m = model
                m.alerts.startPolling { [weak m] in m?.monitoredPoint }
                model.location.refresh()
            case .inactive, .background:
                // Safety: never leave a transmitter keyed when the app is not in the foreground.
                Task { await model.radio.appWillResignActive() }
                if phase == .background {
                    model.alerts.stopPolling()
                    AppModel.scheduleBackgroundRefresh()
                }
            @unknown default:
                break
            }
        }
        .backgroundTask(.appRefresh(AppModel.refreshTaskID)) {
            AppModel.scheduleBackgroundRefresh()
            _ = await AlertService.backgroundCheck()
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottom) {
            Group {
                switch model.selectedTab {
                case .home: HomeView()
                case .scanner: ScannerView()
                case .ham: HamRadioView()
                case .map: RadioMapView()
                case .alerts: AlertsView()
                case .favorites: FavoritesView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if model.player.current != nil {
                        MiniPlayerBar()
                            .padding(.horizontal, 10)
                            .padding(.bottom, 6)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    PSRTabBar(selection: $model.selectedTab, alertCount: model.alerts.alerts.count)
                }
            }
        }
        .animation(.spring(duration: 0.35), value: model.player.current?.id)
        .sheet(isPresented: $model.showFullPlayer) {
            PlayerView()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $model.showSearch) {
            UniversalSearchView()
        }
    }
}

/// Seven-item radio-style tab bar.
struct PSRTabBar: View {
    @Binding var selection: AppTab
    var alertCount: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = tab }
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 18, weight: .semibold))
                                .frame(height: 22)
                            if tab == .alerts && alertCount > 0 {
                                Text("\(min(alertCount, 99))")
                                    .font(.system(size: 9, weight: .heavy))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(PSRTheme.danger))
                                    .foregroundStyle(.white)
                                    .offset(x: 10, y: -6)
                            }
                        }
                        Text(tab.title)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundStyle(selection == tab ? PSRTheme.signalBright : PSRTheme.textSecondary.opacity(0.8))
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(selection == tab ? PSRTheme.signal.opacity(0.14) : .clear)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(
            PSRTheme.background.opacity(0.96)
                .overlay(Rectangle().fill(PSRTheme.stroke).frame(height: 0.5), alignment: .top)
                .ignoresSafeArea(edges: .bottom)
        )
    }
}
