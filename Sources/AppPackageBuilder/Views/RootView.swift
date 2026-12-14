import SwiftUI

struct RootView: View {
    @State private var selection: SidebarSection = .newPackage
    /// Changing the theme rebuilds the visible screen so every colour updates.
    /// Long-running job state lives in the view models held on this view, so a
    /// rebuild does not interrupt them.
    @AppStorage("appTheme") private var themeRaw = ThemeChoice.aurora.rawValue
    @State private var pendingTemplate: PackageTemplate?
    @State private var showingAgentConnection = false
    // Held here so the Intune sign-in survives sidebar navigation.
    @StateObject private var intuneViewModel = IntuneViewModel()
    // Same for every module that runs a long job: state lives here, not in the
    // screen, so switching sidebar items never orphans a running build.
    @StateObject private var winTunerViewModel = WinTunerConfigurationViewModel()
    @StateObject private var localInstallerViewModel = LocalInstallerViewModel()
    @StateObject private var newPackageViewModel = NewPackageViewModel(settings: SettingsStore())
    @StateObject private var windowsSearch: UnifiedWinGetCatalogViewModel
    @StateObject private var windowsService: WindowsAutoPackageService

    init() {
        let client = WindowsAgentConnectionStore().makeClient()
        _windowsSearch = StateObject(wrappedValue: UnifiedWinGetCatalogViewModel(client: client, additionalProviders: [WingetRunDiscoveryProvider(), WinstallDiscoveryProvider()]))
        _windowsService = StateObject(wrappedValue: WindowsAutoPackageService(client: client))
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
        } detail: {
            detailView
                .navigationSplitViewColumnWidth(min: 700, ideal: 1000)
        }
        .id(themeRaw)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { LinkedInToolbarButton() }
        }
        // Captured here, not inside `NewPackageView`, because "Use in New
        // Package" is clicked from the Templates tab — `NewPackageView`
        // doesn't exist in the hierarchy yet to receive the notification at
        // that moment. RootView is always mounted, so it can both switch the
        // sidebar selection and hand the template to the freshly created view.
        .onReceive(NotificationCenter.default.publisher(for: .applyTemplate)) { notification in
            guard let template = notification.object as? PackageTemplate else { return }
            pendingTemplate = template
            selection = .newPackage
        }
        // Same cross-view navigation precedent as `.applyTemplate` above, used
        // by `AgentDisconnectedBanner` (posted from any Windows Packaging
        // screen) since there is no sidebar entry dedicated to the connection
        // screen — it is reached as a sheet from wherever the agent is needed.
        .onReceive(NotificationCenter.default.publisher(for: .showAgentConnection)) { _ in
            showingAgentConnection = true
        }
        .onChange(of: runningJobs) { _, names in ActiveJobs.names = names }
        .sheet(isPresented: $showingAgentConnection) {
            AgentConnectionView()
                .frame(minWidth: 520, minHeight: 480)
        }
    }

    private var runningJobs: [String] {
        var names: [String] = []
        if winTunerViewModel.isRunning { names.append("WinGet Packager") }
        if localInstallerViewModel.phase == .packaging { names.append("Local Installer Packager") }
        if newPackageViewModel.isBuildRunning { names.append("macOS package build") }
        if windowsService.state == .running { names.append("Windows package build") }
        return names
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection {
        case .overview: OverviewView()
        // A binding, not a plain value: `NewPackageView` clears it from
        // `.onAppear` (a legitimate lifecycle hook) once applied, rather than
        // this body mutating `@State` inline during view evaluation.
        case .newPackage: NewPackageView(viewModel: newPackageViewModel, pendingTemplate: $pendingTemplate)
        case .buildHistory: BuildHistoryView()
        case .templates: TemplatesView()
        case .signing: SigningView()
        case .managedSettings: ManagedSettingsView()
        case .settings: SettingsView()
        case .winGetCatalog: WindowsAutoPackageView(search: windowsSearch, service: windowsService)
        case .newWindowsPackage: WindowsPackageCatalogView()
        case .windowsBuildJobs: WindowsBuildJobsView()
        case .windowsPackageCatalog: WindowsPackageCatalogView()
        case .winTunerPackager: WinTunerPackagerRootView(configurationViewModel: winTunerViewModel)
        case .localInstaller: LocalInstallerPackagerView(vm: localInstallerViewModel)
        case .intune:
            AccessGateView(title: "Intune", onCancel: { selection = .overview }) {
                IntuneView(viewModel: intuneViewModel)
            }
        case .mdmAILogReader: MDMAILogReaderView()
        }
    }
}
