import SwiftUI

struct ManagedSettingsView: View {
    @StateObject private var viewModel = ManagedSettingsViewModel()
    @State private var showFleetBaseline = false
    @Namespace private var tabNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if showFleetBaseline {
                FleetBaselineView(onOpenApp: { url in
                    showFleetBaseline = false
                    Task { await viewModel.inspect(appPath: url) }
                })
            } else if viewModel.appSignature == nil {
                AppNotSelectedPlaceholder(onChoose: viewModel.chooseApplication)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let error = viewModel.inspectionError {
                    Text(error).font(.caption).foregroundStyle(.red).padding()
                }
            } else {
                tabBar
                Divider()
                ScrollView {
                    tabContent
                        .padding(20)
                        .id(viewModel.selectedTab)
                        .transition(.opacity.combined(with: .offset(y: 10)))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: viewModel.selectedTab)
            }
        }
        .background(AppBackground())
        .navigationTitle("Managed Settings")
    }

    private var header: some View {
        HStack(alignment: .top) {
            ScreenHeader(
                title: "Managed Settings",
                subtitle: "Generate PPPC, Notifications, App Update, Extension, Login Item, and Custom Preference profiles from a real application's signature."
            )
            Spacer(minLength: 12)
            Button(showFleetBaseline ? "Back to App" : "Fleet Baseline") { showFleetBaseline.toggle() }
                .buttonStyle(.interactive)
            if let app = viewModel.appSignature {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(app.appName).font(.headline)
                    Text(app.bundleIdentifier ?? "no bundle ID").font(.caption).foregroundStyle(.secondary)
                }
                Button("Change…", action: viewModel.chooseApplication)
                    .buttonStyle(.interactive)
            }
        }
        .padding(20)
    }

    /// Eleven tabs do not fit in one row at the minimum window width, and a
    /// hidden horizontal scroll bar made the newer ones (Compliance, AI
    /// Assistant, Drift & Updates, Review & Export) impossible to discover.
    /// They wrap onto as many rows as needed instead.
    private var tabBar: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(ManagedSettingsTab.allCases) { tab in
                let selected = viewModel.selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                        viewModel.selectedTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                                if selected {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(AppTheme.accentGradient)
                                        .shadow(color: AppTheme.accent.opacity(0.4), radius: 7, y: 3)
                                        .matchedGeometryEffect(id: "tabHighlight", in: tabNamespace)
                                }
                            }
                        }
                }
                .buttonStyle(.interactivePlain)
                .tiltOnHover(maxDegrees: 6)
            }
        }
        .padding(10)
        .glassPanel(cornerRadius: 16)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch viewModel.selectedTab {
        case .privacy: ManagedSettingsPrivacyTab(viewModel: viewModel)
        case .notifications: ManagedSettingsNotificationsTab(viewModel: viewModel)
        case .appUpdates: ManagedSettingsAppUpdatesTab(viewModel: viewModel)
        case .systemExtensions: ManagedSettingsExtensionsTab(viewModel: viewModel, kind: .system)
        case .networkExtensions: ManagedSettingsExtensionsTab(viewModel: viewModel, kind: .network)
        case .backgroundItems: ManagedSettingsBackgroundItemsTab(viewModel: viewModel)
        case .customPreferences: ManagedSettingsCustomPreferencesTab(viewModel: viewModel)
        case .compliance: ManagedSettingsComplianceTab(viewModel: viewModel)
        case .assistant: ManagedSettingsAITab(viewModel: viewModel)
        case .drift: ManagedSettingsDriftTab(viewModel: viewModel)
        case .review: ManagedSettingsReviewExportTab(viewModel: viewModel)
        }
    }
}
