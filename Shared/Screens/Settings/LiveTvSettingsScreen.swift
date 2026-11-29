import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - Visibility

/// Who sees Réglages → « TV en direct », and what its page holds. Pure.
///
/// The category shows wherever Live TV is available (`LiveTvStore.isAvailable`,
/// which already applies the app's and the server's age caps, R4) and ALSO to
/// a manager on iPhone / iPad whose server has no channel yet — there it holds
/// only the door to « Sources et guide » (Conflict C3: Administration is a Pro
/// entry, so a free admin on an unconfigured server had no way in). tvOS has no
/// admin screens: a manager reads a line saying where sources are set up.
enum LiveTvSettingsVisibility {
    /// An administrator whose policy ALSO grants Live TV management — the
    /// server refuses the source calls otherwise. Absent reads as no.
    /// `AdminLiveTvViewModel.canManage` forwards here.
    nonisolated static func canManage(_ policy: UserPolicy?) -> Bool {
        policy?.isAdministrator == true && policy?.enableLiveTvManagement == true
    }

    nonisolated static func showsCategory(available: Bool, canManage: Bool, isTVOS: Bool) -> Bool {
        available || (canManage && !isTVOS)
    }

    /// « Sources et guide » → `AdminLiveTvScreen` (iOS only, never Pro-gated).
    nonisolated static func showsSourcesDoor(canManage: Bool, isTVOS: Bool) -> Bool {
        canManage && !isTVOS
    }

    /// tvOS: the read-only line `settings.liveTv.sources.tvNote`.
    nonisolated static func showsSourcesNote(canManage: Bool, isTVOS: Bool) -> Bool {
        canManage && isTVOS
    }
}

// MARK: - iOS page

#if os(iOS)
/// Réglages → « TV en direct » (iOS / iPadOS): « Chaînes favorites » while Live
/// TV is available, then « Sources et guide » for a manager. A standalone
/// pushed `View` reading the store and the account itself, so a row appears
/// the moment `isAvailable` flips (root RULE on pushed destinations). Its two
/// destinations are inline `NavigationLink`s in a plain `VStack` — no lazy
/// container, no nested stack.
struct LiveTvSettingsScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LiveTvStore.self) private var liveTv
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager

    private var showsDoor: Bool {
        LiveTvSettingsVisibility.showsSourcesDoor(
            canManage: LiveTvSettingsVisibility.canManage(appState.currentUser?.policy), isTVOS: false)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                if liveTv.isAvailable || showsDoor {
                    VStack(spacing: 0) {
                        if liveTv.isAvailable {
                            // Editable stars: this entry is how a user manages
                            // favourites; the list's chip reaches every channel
                            // (the one route on a default iPhone menu).
                            NavigationLink {
                                LiveChannelListScreen(filter: .favourites)
                            } label: {
                                row(icon: "star", label: loc.localized("settings.liveTv.favourites"))
                            }
                            .buttonStyle(.plain)
                        }
                        if liveTv.isAvailable && showsDoor {
                            iOSSettingsDivider
                        }
                        if showsDoor {
                            // No `ProFeatureAccess`, no badge: the sources are
                            // not a Pro feature (Conflict C3).
                            NavigationLink {
                                AdminLiveTvScreen()
                            } label: {
                                row(icon: "antenna.radiowaves.left.and.right",
                                    label: loc.localized("settings.liveTv.sources"))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .glassPanel(cornerRadius: CinemaRadius.extraLarge)
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.bottom, CinemaSpacing.spacing8)
        }
        .background(CinemaColor.surface.ignoresSafeArea())
        .navigationTitle(loc.localized("settings.liveTv"))
        .navigationBarTitleDisplayMode(.large)
    }

    /// `iOSSettingsRow` INSIDE the link's label (DesignSystem RULE), so the
    /// whole row answers. The label wraps at the largest text sizes, where
    /// the icon badge steps aside.
    private func row(icon: String, label: String) -> some View {
        iOSSettingsRow {
            HStack {
                iOSRowIcon(systemName: icon, color: themeManager.accent)
                Text(label)
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: CinemaSpacing.spacing2)
                Image(systemName: "chevron.right")
                    .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                    .foregroundStyle(CinemaColor.outlineVariant)
                    .accessibilityHidden(true)
            }
        }
    }
}
#endif

// MARK: - tvOS cover

#if os(tvOS)
/// TV en direct → « Chaînes favorites » on tvOS: `LiveChannelListScreen` on
/// `.favourites` (stars editable) under the design-system cover chrome — an
/// accent Done in a `.focusSection()` (the list draws its own title, so the
/// header carries none), which is also the focusable every state of the list
/// needs. Its own `NavigationStack`: the list pushes
/// « Programme de la chaîne » from a row's menu. `onExitCommand` sits on the
/// stack's ROOT content, never on the presentation, so Menu on a pushed
/// schedule pops it (an ancestor handler would swallow the pop). The presenter
/// (`SettingsScreen.liveTvFavouritesSheet`) re-injects the environment.
struct LiveTvFavouritesCover: View {
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LiveChannelListScreen(filter: .favourites)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // An inset, not a row above: the list's seasonal backdrop
                // ignores the safe area, so it runs under the header too.
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .background(CinemaColor.surface.ignoresSafeArea())
                .onExitCommand { dismiss() }
        }
    }

    /// Done alone: the list carries its own title in its scroll view.
    private var header: some View {
        HStack(alignment: .center) {
            Spacer(minLength: CinemaSpacing.spacing6)
            CinemaButton(title: loc.localized("action.done"), style: .accent) {
                dismiss()
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        .focusSection()
    }
}
#endif
