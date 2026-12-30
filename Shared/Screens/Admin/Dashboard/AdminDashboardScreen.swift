#if os(iOS)
import SwiftUI
import CinemaxKit
import JellyfinAPI

/// Admin Dashboard — mirrors Jellyfin web's "Tableau de bord": a snapshot of
/// live server state (active playback sessions + server info). Task summary
/// lands in P2 alongside the Scheduled Tasks screen.
struct AdminDashboardScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @State private var viewModel = AdminDashboardViewModel()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// The largest iPhones on their side are of regular WIDTH too: they keep
    /// their full width, like every iPhone.
    private var isTablet: Bool { horizontalSizeClass == .regular && verticalSizeClass == .regular }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                sessionsCard
                serverInfoCard
            }
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.top, CinemaSpacing.spacing4)
            .padding(.bottom, CinemaSpacing.spacing8)
            .frame(maxWidth: isTablet ? SettingsLayoutPolicy.contentMaxWidth : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(CinemaColor.surface.ignoresSafeArea())
        .navigationTitle(loc.localized("admin.dashboard.title"))
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await viewModel.load(using: appState.apiClient) }
        .task { await viewModel.load(using: appState.apiClient) }
    }

    // MARK: - Sessions

    private var sessionsCard: some View {
        AdminSectionGroup(loc.localized("admin.dashboard.activeSessions")) {
            if viewModel.isLoading && viewModel.activeSessions.isEmpty {
                LoadingStateView(isPage: false)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CinemaSpacing.spacing6)
            } else if viewModel.activeSessions.isEmpty {
                Text(loc.localized("admin.dashboard.noActiveSessions"))
                    .font(CinemaFont.body)
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(CinemaSpacing.spacing4)
            } else {
                ForEach(Array(viewModel.activeSessions.enumerated()), id: \.element.safeId) { index, session in
                    sessionRow(session)
                    if index < viewModel.activeSessions.count - 1 {
                        iOSSettingsDivider
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sessionRow(_ session: SessionInfoDto) -> some View {
        iOSSettingsRow {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                iOSRowIcon(
                    systemName: session.nowPlayingItem != nil ? "play.circle.fill" : "person.circle",
                    color: session.nowPlayingItem != nil ? themeManager.accent : CinemaColor.onSurfaceVariant
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(session.userName ?? session.deviceName ?? loc.localized("admin.dashboard.unknownUser"))
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurface)

                    if let item = session.nowPlayingItem {
                        Text(item.name ?? "")
                            .font(CinemaFont.label(.medium))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    HStack(spacing: CinemaSpacing.spacing2) {
                        if let device = session.deviceName {
                            Text(device)
                                .font(CinemaFont.label(.small))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                        }
                        if let client = session.client {
                            Text(String(format: loc.localized("admin.dashboard.sessionClient"), client))
                                .font(CinemaFont.label(.small))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                        }
                    }
                }

                Spacer()
            }
        }
    }

    // MARK: - Server Info

    private var serverInfoCard: some View {
        AdminSectionGroup(loc.localized("admin.dashboard.serverInfo")) {
            if viewModel.isLoading && viewModel.systemInfo == nil {
                LoadingStateView(isPage: false)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CinemaSpacing.spacing6)
            } else if let info = viewModel.systemInfo {
                infoRow(loc.localized("admin.dashboard.serverName"), value: info.serverName ?? "—")
                iOSSettingsDivider
                infoRow(loc.localized("admin.dashboard.serverVersion"), value: info.version ?? "—")
                // RULE — no OS / architecture rows. Jellyfin 12.0 marks
                // `OperatingSystem`, `OperatingSystemDisplayName` and
                // `SystemArchitecture` `[Obsolete("This is no longer set")]` and
                // serialises them as `""`, `""` and a hardcoded `"X64"` — so on a
                // modern server the OS row rendered BLANK (an empty string is
                // non-nil, so the `?? "—"` placeholder never fired) and the
                // architecture row confidently reported x86 on an ARM box. A row
                // that lies is worse than a row that is absent.
                if let localAddress = info.localAddress {
                    iOSSettingsDivider
                    infoRow(loc.localized("admin.dashboard.localAddress"), value: localAddress)
                }
                if info.hasPendingRestart == true {
                    iOSSettingsDivider
                    restartPendingRow
                }
            } else {
                Text(loc.localized("admin.dashboard.serverInfoUnavailable"))
                    .font(CinemaFont.body)
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(CinemaSpacing.spacing4)
            }
        }
    }

    @ViewBuilder
    /// Label and value side by side; when the value does not fit beside the
    /// label (a LAN address on an iPhone: « http://192.1....215.2:8096 »,
    /// recette 2026-11-17) it goes UNDER the label, whole, instead of being
    /// cut in the middle.
    private func infoRow(_ label: String, value: String) -> some View {
        let labelText = Text(label)
            .font(CinemaFont.label(.large))
            .foregroundStyle(CinemaColor.onSurface)
        let valueText = Text(value)
            .font(CinemaFont.label(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
        return iOSSettingsRow {
            ViewThatFits(in: .horizontal) {
                HStack {
                    labelText
                    Spacer()
                    valueText.lineLimit(1)
                }
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    labelText
                    valueText
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var restartPendingRow: some View {
        iOSSettingsRow {
            HStack {
                iOSRowIcon(systemName: "arrow.triangle.2.circlepath", color: .orange)
                Text(loc.localized("admin.dashboard.restartPending"))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(.orange)
                Spacer()
            }
        }
    }
}

// SessionInfoDto's own `id` is `String?`, but SwiftUI's `ForEach` needs a
// non-optional identifier — fall back to device id / generated uuid to keep
// the list stable across reloads when `id` happens to be nil.
private extension SessionInfoDto {
    var safeId: String {
        id ?? deviceID ?? UUID().uuidString
    }
}
#endif
