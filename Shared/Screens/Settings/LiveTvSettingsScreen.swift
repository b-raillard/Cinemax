import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - Visibility

/// Who sees Réglages → « TV en direct », and what its page holds. Pure.
///
/// The category shows wherever Live TV is available (`LiveTvStore.isAvailable`,
/// which already applies the app's and the server's age caps, R4) and ALSO to
/// a manager whose server has no channel yet — there it holds only the door to
/// the sources (Conflict C3: Administration is a Pro entry, so a free admin on
/// an unconfigured server had no way in). Same rule on both platforms since
/// lot 6: iPhone / iPad open `AdminLiveTvScreen`, Apple TV
/// `LiveTvSourcesTVPage` — the one admin page tvOS has.
enum LiveTvSettingsVisibility {
    /// An administrator whose policy ALSO grants Live TV management — the
    /// server refuses the source calls otherwise. Absent reads as no.
    /// `AdminLiveTvViewModel.canManage` forwards here.
    nonisolated static func canManage(_ policy: UserPolicy?) -> Bool {
        policy?.isAdministrator == true && policy?.enableLiveTvManagement == true
    }

    nonisolated static func showsCategory(available: Bool, canManage: Bool) -> Bool {
        available || canManage
    }

    /// The door to the sources (iOS « Sources et guide » → `AdminLiveTvScreen`,
    /// tvOS → `LiveTvSourcesTVPage`), never Pro-gated.
    nonisolated static func showsSourcesDoor(canManage: Bool) -> Bool {
        canManage
    }

    /// « Configurer » in the « TV » tab's empty state (no Live TV on the
    /// server): a manager, on every platform — Réglages → « TV en direct »
    /// holds the sources door on both.
    nonisolated static func showsConfigure(canManage: Bool) -> Bool {
        canManage
    }
}

/// « Configurer » → Réglages → « TV en direct », then on to the sources with
/// the setup assistant asked for, from anywhere: the Settings sub-pages are
/// cleared, the request set (`pendingLiveTvSetup`, AFTER the clear, which
/// drops it), the category picked — on tvOS the sources list too — then the
/// tab selected (`SeerrArrivalWatcher.openRequests`' pattern;
/// `SettingsNavCoordinator` is the hoisted sub-navigation). iOS pushes the
/// sources from `LiveTvSettingsScreen` on seeing the request; the sources
/// screen takes it once no load runs (`LiveTvSetupArrival.decision`).
/// Apple TV, the assistant adding (`configureReturnsToSetup`): back to it as
/// it is, no request — closing it lost the add's outcome (recette 16/12).
enum LiveTvSettingsRoute {
    @MainActor
    static func open(appState: AppState, settingsNav: SettingsNavCoordinator) {
        #if os(tvOS)
        if settingsNav.configureReturnsToSetup {
            settingsNav.selectedCategory = .liveTV
            appState.pendingDeepLinkTabId = MenuEntry.settingsID
            return
        }
        #endif
        settingsNav.closeSubPages()
        settingsNav.pendingLiveTvSetup = true
        #if os(tvOS)
        settingsNav.liveTvSourcesPage = .list
        #endif
        settingsNav.selectedCategory = .liveTV
        appState.pendingDeepLinkTabId = MenuEntry.settingsID
    }
}

/// What the sources screen does with « Configurer »'s request. Pure.
///
/// The request is TAKEN by the first run that finds it while no load is
/// running and the run was not cancelled — whatever comes of it: the
/// assistant opens only if nothing is configured (`AdminLiveTvViewModel
/// .isEmpty` — a load error is not empty), the account may manage, and the
/// screen is free (tvOS: the page is still `.list`; iOS: no add sheet up).
/// Something configured — iOS « Gérer le guide » of the « Aucun programme »
/// note shares the route — leaves the user on the sources list.
enum LiveTvSetupArrival {
    enum Decision: Equatable {
        /// Not now: nothing pending, a load still running, or a cancelled
        /// run (its page is gone) — the request stays for a later run.
        case leave
        /// Taken; the user stays on the sources list.
        case take
        /// Taken, and the assistant opens.
        case takeAndOpen
    }

    /// What the screen knows when it asks.
    struct Situation: Equatable, Sendable {
        /// `SettingsNavCoordinator.pendingLiveTvSetup`.
        var pending: Bool
        /// No finished read on screen yet, or one running
        /// (`!AdminLiveTvViewModel.isLoaded`).
        var isLoading: Bool
        /// The asking run's task was cancelled.
        var isCancelled: Bool
        var isEmpty: Bool
        var canManage: Bool
        /// tvOS: the page is still `.list`; iOS: no add sheet is up.
        var isFree: Bool
    }

    nonisolated static func decision(_ situation: Situation) -> Decision {
        guard situation.pending, !situation.isLoading, !situation.isCancelled else { return .leave }
        return opensAssistant(pending: true, isEmpty: situation.isEmpty, canManage: situation.canManage)
            && situation.isFree ? .takeAndOpen : .take
    }

    nonisolated static func opensAssistant(pending: Bool, isEmpty: Bool, canManage: Bool) -> Bool {
        pending && isEmpty && canManage
    }
}

/// « Aucun programme » — the TV page's note and the schedule's
/// empty state (`LiveTvGuidePresence.absent`). A manager is told where a
/// guide is added (Réglages → TV en direct → Sources et guide, from the
/// labels' own keys); anyone else only what it means.
enum LiveTvNoGuideText {
    @MainActor
    static func subtitle(canManage: Bool, loc: LocalizationManager) -> String {
        guard canManage else { return loc.localized("liveTv.noGuide.subtitle") }
        return loc.localized("liveTv.noGuide.subtitle.manager", loc.localized("tab.settings"),
                             loc.localized("settings.liveTv.short"), loc.localized("settings.liveTv.sources"))
    }
}

// MARK: - iOS page

#if os(iOS)
/// Réglages → « TV en direct » (iOS / iPadOS): « Chaînes favorites » while Live
/// TV is available, then « Sources et guide » for a manager. A standalone
/// pushed `View` reading the store and the account itself, so a row appears
/// the moment `isAvailable` flips (root RULE on pushed destinations). In a
/// plain `VStack` — no lazy container, no nested stack: « Chaînes favorites »
/// is an inline `NavigationLink`; « Sources et guide » pushes through ONE
/// state (`showsSources`), which « Configurer »'s pending request drives too
/// (`SettingsNavCoordinator.pendingLiveTvSetup`, taken by the sources screen).
struct LiveTvSettingsScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LiveTvStore.self) private var liveTv
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(SettingsNavCoordinator.self) private var settingsNav

    /// « Sources et guide » is pushed — by the row, or by « Configurer ».
    @State private var showsSources = false

    private var showsDoor: Bool {
        LiveTvSettingsVisibility.showsSourcesDoor(
            canManage: LiveTvSettingsVisibility.canManage(LiveTvStore.currentPolicy(appState)))
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                if liveTv.isAvailable || showsDoor {
                    VStack(spacing: 0) {
                        if liveTv.isAvailable {
                            // Editable stars: this entry is how a user manages
                            // favourites; the list's chip reaches every channel
                            // (the one route on a default iPhone or iPad menu).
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
                            Button {
                                showsSources = true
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
        .navigationDestination(isPresented: $showsSources) {
            AdminLiveTvScreen()
        }
        // « Configurer » lands here (pushed by the route) or finds the page
        // already up: either way it continues to the sources.
        .onAppear { openSourcesIfAsked() }
        .onChange(of: settingsNav.pendingLiveTvSetup) { _, pending in
            if pending { openSourcesIfAsked() }
        }
        // Back from the sources before they took the request (a pop during
        // their first load): dropped, or `onAppear` would push them again.
        .onChange(of: showsSources) { _, shown in
            if !shown, settingsNav.pendingLiveTvSetup { settingsNav.pendingLiveTvSetup = false }
        }
    }

    /// The request goes on to the sources, which take it after their load;
    /// without the door (no longer a manager) it is dropped here.
    private func openSourcesIfAsked() {
        guard settingsNav.pendingLiveTvSetup else { return }
        if showsDoor {
            showsSources = true
        } else {
            settingsNav.pendingLiveTvSetup = false
        }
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
/// `.favourites` (stars editable), which draws the design-system cover chrome
/// itself when given `onDone` — title (following the « Favoris » chip:
/// « Chaînes favorites » / « Toutes les chaînes ») and an accent Done in a
/// `.focusSection()` header, in every state. Its own `NavigationStack`: the
/// list pushes « Programme de la chaîne » from a row's menu, a page that keeps
/// a focus anchor in every state (Settings RULE on screens pushed inside a
/// cover). `onExitCommand` sits on the stack's ROOT content, never on the
/// presentation, so Menu on a pushed schedule pops it (an ancestor handler
/// would swallow the pop). The presenter (`SettingsScreen.liveTvFavouritesSheet`)
/// re-injects the environment.
struct LiveTvFavouritesCover: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LiveChannelListScreen(filter: .favourites, onDone: { dismiss() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(CinemaColor.surface.ignoresSafeArea())
                .onExitCommand { dismiss() }
        }
        .tvCoverColorScheme()
    }
}
#endif
