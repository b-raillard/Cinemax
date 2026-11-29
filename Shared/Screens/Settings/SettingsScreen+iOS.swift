import SwiftUI
import CinemaxKit

// MARK: - iOS Layout

#if os(iOS)
extension SettingsScreen {

    /// Renders directly into whatever `NavigationStack` wraps this screen
    /// (provided by `MainTabView`'s `Tab` block, or by `MoreTabScreen`'s push
    /// path). A *second* nested `NavigationStack` here would silently swallow
    /// the `.navigationDestination(item:)` of `selectedInterfaceSub` when the
    /// screen is reached through the More tab — SwiftUI gets confused about
    /// which stack owns the push when there are 3+ nested stacks.
    var iOSLayout: some View {
        // `@Bindable` is the iOS 17+ way to project bindings off an
        // `@Observable` reference type — replaces the previous `$`-projection
        // on `@State` (now hoisted to `settingsNav` so the depth survives
        // a `SettingsScreen` remount triggered by tvOS tab reorder).
        @Bindable var nav = settingsNav
        return ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                iOSHeader
                iOSNavigationList
                iOSRateAppButton
                iOSDeviceInfo
                iOSLicensesFooter
            }
        }
        .background(CinemaColor.surfaceContainerLowest)
        .task { await probeQuickConnect() }
        .onAppear { rateAppURL = AppUpdateChecker.rateAppURL() }
        .navigationDestination(item: $nav.selectedCategory) { category in
            settingsDetailView(for: category)
        }
        .navigationDestination(item: $nav.selectedInterfaceSub) { sub in
            iOSInterfaceSubDetailView(for: sub)
        }
    }

    // MARK: iOS Header

    /// A landscape iPhone (compact height) gets a smaller logo and less air
    /// above it: at full size the header took ~300 of the 466 pt of an iPhone
    /// Duo closed in landscape, and the first category sat at two-thirds of
    /// the screen.
    private var isShortHeader: Bool { verticalSizeClass == .compact }

    var iOSHeader: some View {
        VStack(spacing: CinemaSpacing.spacing3) {
            // Logo with ambient glow
            ZStack {
                // Glow
                Circle()
                    .fill(themeManager.accent.opacity(0.2))
                    .frame(width: isShortHeader ? 96 : 160, height: isShortHeader ? 96 : 160)
                    .blur(radius: 40)

                Image("AppLogo")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: isShortHeader ? 64 : 112, height: isShortHeader ? 64 : 112)
                    .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.extraLarge))
                    .shadow(color: themeManager.accent.opacity(0.4), radius: 15)
                    // « Votre niveau » (design D): ring + medal on the logo.
                    .proTierLogo(headerTierLook, cornerRadius: CinemaRadius.extraLarge, medalSize: isShortHeader ? 22 : 34)
                    .accessibilityHidden(true)
            }

            VStack(spacing: CinemaSpacing.spacing1) {
                Text(loc.localized("settings.systemSettings"))
                    .font(.system(size: CinemaScale.pt(28), weight: .heavy, design: .default))
                    .foregroundStyle(CinemaColor.onSurface)
                    .tracking(-0.5)

                // …and in words, the door to « Votre niveau » (the Pro page).
                if let look = headerTierLook {
                    ProTierChip(tier: look.tier) { selectedCategory = .pro }
                        .padding(.vertical, CinemaSpacing.spacing1)
                }

                Text(loc.localized("settings.version", appVersion))
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .tracking(0.5)
            }
        }
        // Top padding is small: the (empty) navigation bar above already
        // gives the logo its air since the avatar moved into it.
        .padding(.top, isShortHeader ? 0 : CinemaSpacing.spacing2)
        .padding(.bottom, isShortHeader ? CinemaSpacing.spacing4 : CinemaSpacing.spacing6)
        .frame(maxWidth: .infinity)
    }

    // MARK: iOS Navigation List

    var iOSNavigationList: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            ForEach(SettingsCategory.visibleCases(isAdmin: appState.isAdministrator, isTVOS: false,
                                                  showsDebug: showsDebugCategory,
                                                  showsRequests: showsRequestsCategory,
                                                  showsLiveTV: showsLiveTVCategory)) { category in
                iOSCategoryButton(category)
            }
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
    }

    @ViewBuilder
    func iOSCategoryButton(_ category: SettingsCategory) -> some View {
        let isFirst = category == .appearance
        // A Pro category (Administration) a free user still sees, badged:
        // the tap opens the Pro sheet instead of the page.
        let isLocked = category.proFeature.map { proAccess?.allows($0) == false } ?? false

        Button {
            if let feature = category.proFeature, proAccess?.admit(feature) == false { return }
            selectedCategory = category
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                // Icon circle
                ZStack {
                    Circle()
                        .fill(isFirst ? themeManager.accent.opacity(0.18) : CinemaColor.surfaceContainerHighest)
                        .frame(width: 40, height: 40)

                    Image(systemName: category.icon)
                        .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                        .foregroundStyle(isFirst ? themeManager.onAccentContainer : themeManager.accent)
                }

                // Label
                Text(category.localizedName(loc))
                    .font(CinemaFont.dynamicSystem(18, weight: .semibold, relativeTo: .headline))
                    .tracking(-0.3)
                    // One line that shrinks: at the largest text sizes a long
                    // word (« Administration ») wrapped mid-word. Half size at
                    // the largest still reads bigger than the default size.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(isFirst ? themeManager.onAccentContainer : CinemaColor.onSurface)

                Spacer()

                if isLocked {
                    ProBadge()
                } else {
                    if category == .requests, let pending = pendingBadgeLabel {
                        SettingsCountBadge(label: pending)
                    }
                    // Chevron
                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                        .foregroundStyle(isFirst ? themeManager.onAccentContainer.opacity(0.85) : CinemaColor.onSurfaceVariant.opacity(0.6))
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .background {
                if isFirst {
                    RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                        .fill(themeManager.accentContainer)
                } else {
                    RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                                .fill(CinemaColor.surfaceContainerHigh.opacity(0.6))
                        )
                }
            }
            .shadow(color: isFirst ? themeManager.accentContainer.opacity(0.3) : .clear, radius: 20, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityValue(category == .requests ? pendingBadgeValue : "")
        .accessibilityHint(isLocked ? loc.localized("pro.locked.hint") : "")
    }

    // MARK: iOS Rate App

    /// « Noter JellyGlass » — its own block under the category pills, on
    /// `glassPanel` (which yields to Reduce Transparency / Increase Contrast), with the reason spelled out under
    /// the label. Opens the App Store's « write a review » sheet; the
    /// automatic request after a few films stays `ReviewPromptTracker`'s.
    /// Absent while `rateAppURL` is `nil`: see `AppUpdateChecker.rateAppURL`.
    @ViewBuilder
    var iOSRateAppButton: some View {
        if let url = rateAppURL {
            Button {
                UIApplication.shared.open(url)
            } label: {
                HStack(spacing: CinemaSpacing.spacing3) {
                    ZStack {
                        Circle()
                            .fill(CinemaColor.surfaceContainerHighest)
                            .frame(width: 40, height: 40)
                        Image(systemName: "star.fill")
                            .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                            .foregroundStyle(themeManager.accent)
                    }
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(loc.localized("settings.rateApp"))
                            .font(CinemaFont.dynamicSystem(18, weight: .semibold, relativeTo: .headline))
                            .tracking(-0.3)
                            // « Noter JellyGlass » broke mid-word too (« JellyGlas / s »).
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .foregroundStyle(CinemaColor.onSurface)
                        Text(loc.localized("settings.rateApp.subtitle"))
                            .font(CinemaFont.dynamicLabel(.medium))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant.opacity(0.6))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, CinemaSpacing.spacing4)
                .padding(.vertical, CinemaSpacing.spacing3)
                .glassPanel(cornerRadius: CinemaRadius.extraLarge)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.top, CinemaSpacing.spacing5)
        }
    }

    // MARK: iOS Device Info

    var iOSDeviceInfo: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            Rectangle()
                .fill(CinemaColor.surfaceContainerHighest)
                .frame(width: 48, height: 3)
                .clipShape(Capsule())

            Text(loc.localized("settings.authenticatedDevice").uppercased())
                .font(.system(size: CinemaScale.pt(10), weight: .bold))
                .tracking(2)
                .foregroundStyle(CinemaColor.onSurfaceVariant)

            Text(deviceName)
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurface)
        }
        .opacity(0.4)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing3)
    }

    /// Pied de page « À propos » du landing : lien discret vers les licences
    /// open source, sous le bloc appareil/version. Reste un `@State` de
    /// `SettingsScreen` (`showLicenses`) — la `.sheet` est déjà attachée au
    /// `body` partagé.
    var iOSLicensesFooter: some View {
        Button {
            showLicenses = true
        } label: {
            Text(loc.localized("settings.licenses"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
        .buttonStyle(.plain)
        .padding(.bottom, CinemaSpacing.spacing8)
    }

    // MARK: - iOS Detail Views

    @ViewBuilder
    func settingsDetailView(for category: SettingsCategory) -> some View {
        // Admin landings manage their own scrolling + background so pushed
        // sub-screens aren't fighting the wrapping ScrollView. The remaining
        // static-form categories keep the original wrapper.
        switch category {
        case .pro:
            ProScreen()
        case .administration:
            AdminLandingScreen()
        case .requests:
            // Owns its scroll view, title and bar button: the pull-to-refresh
            // and « Actualiser » live with the lists they re-read.
            // A standalone view: a pushed destination only redraws on
            // `@Observable` changes it reads itself (root RULE).
            RequestsSettingsScreen()
        case .liveTV:
            // Standalone: its rows follow `LiveTvStore.isAvailable` and the
            // account's policy, which a pushed destination only redraws on
            // when it reads them itself (root RULE).
            LiveTvSettingsScreen()
        default:
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                    switch category {
                    case .appearance:
                        IOSAppearanceDetailView()
                    case .account:
                        iOSAccountDetail
                    case .server:
                        iOSServerDetail
                    case .interface:
                        iOSInterfaceDetail
                    case .playback:
                        iOSPlaybackDetail
                    case .debug:
                        iOSDebugDetail
                    case .pro, .administration, .requests, .liveTV:
                        EmptyView() // handled above
                    }
                }
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.bottom, CinemaSpacing.spacing8)
            }
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(category.localizedName(loc))
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: Account Detail (iOS)

    var iOSAccountDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            profileHeader

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                iOSSettingsSectionHeader(loc.localized("settings.account"))

                VStack(spacing: 0) {
                    navigationRow(icon: "person.crop.circle", label: loc.localized("profile.title")) {
                        showProfile = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "heart", label: loc.localized("home.favorites")) {
                        showFavoritesScreen = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "clock.arrow.circlepath", label: loc.localized("settings.watchedHistory")) {
                        showWatchedHistory = true
                    }

                    iOSSettingsDivider

                    navigationRow(icon: "lock.shield", label: loc.localized("settings.privacySecurity")) {
                        showPrivacySecurity = true
                    }

                    iOSSettingsDivider

                    if quickConnectEnabled {
                        navigationRow(icon: "qrcode.viewfinder", label: loc.localized("settings.quickConnect")) {
                            showQuickConnectAuthorize = true
                        }

                        iOSSettingsDivider
                    }

                    navigationRow(icon: "person.2.circle", label: loc.localized("settings.switchAccount")) {
                        showUserSwitch = true
                    }

                    iOSSettingsDivider

                    Button {
                        showLogOutAlert = true
                    } label: {
                        iOSSettingsRow {
                            HStack {
                                iOSRowIcon(systemName: "rectangle.portrait.and.arrow.right", color: CinemaColor.error)

                                Text(loc.localized("action.logOut"))
                                    .font(CinemaFont.dynamicLabel(.large))
                                    .foregroundStyle(CinemaColor.error)

                                Spacer()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                .glassPanel(cornerRadius: CinemaRadius.extraLarge)
            }
        }
        .alert(loc.localized("action.logOut"), isPresented: $showLogOutAlert) {
            Button(loc.localized("action.logOut"), role: .destructive) {
                // Revokes this device's session server-side, keeps the (now
                // tokenless) registry entry, and hops to another registered
                // server when one still holds a valid session — `performLogout`
                // toasts that hop, which is otherwise unexplained.
                Task { await performLogout() }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("settings.logOutConfirm"))
        }
    }

    // MARK: Server Detail (iOS)

    var iOSServerDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                iOSSettingsSectionHeader(loc.localized("settings.infrastructure"))

                IOSActiveServerCard { liveBadge }
            }

            // Servers (multi-server list)
            VStack(spacing: 0) {
                navigationRow(icon: "server.rack", label: loc.localized("settings.servers")) {
                    showServers = true
                }
                navigationRow(icon: "sparkles", label: loc.localized("settings.discoverApp")) {
                    showOnboarding = true
                }
                navigationRow(icon: "wand.and.stars", label: loc.localized("settings.whatsNew")) {
                    showWhatsNew = true
                }
            }
            .glassPanel(cornerRadius: CinemaRadius.extraLarge)

            // Refresh Catalogue
            VStack(spacing: 0) {
                Button { refreshCatalogue() } label: {
                    iOSSettingsRow {
                        HStack(alignment: .center, spacing: CinemaSpacing.spacing3) {
                            iOSRowIcon(systemName: "arrow.triangle.2.circlepath", color: themeManager.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(loc.localized("settings.refreshCatalogue"))
                                    .font(CinemaFont.dynamicLabel(.large))
                                    .foregroundStyle(CinemaColor.onSurface)
                                Text(loc.localized("settings.refreshCatalogue.subtitle"))
                                    .font(CinemaFont.dynamicLabel(.medium))
                                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .glassPanel(cornerRadius: CinemaRadius.extraLarge)
        }
    }

    // MARK: Interface Detail (iOS) — Hub of sub-pages
    //
    // Renders Interface sub-pages as standalone pill buttons mirroring the
    // Settings landing chrome (accent-filled hero on the first row, glass
    // material on the others). Keeps the visual identity consistent between
    // the two hubs and makes the accent-color theme front-and-center.

    var iOSInterfaceDetail: some View {
        VStack(spacing: CinemaSpacing.spacing2) {
            ForEach(InterfaceSubcategory.allCases) { sub in
                iOSInterfaceSubButton(sub)
            }
        }
    }

    @ViewBuilder
    func iOSInterfaceSubButton(_ sub: InterfaceSubcategory) -> some View {
        let isFirst = sub == InterfaceSubcategory.allCases.first

        Button {
            selectedInterfaceSub = sub
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                // Icon circle — accent-filled on the hero, neutral material on the rest
                ZStack {
                    Circle()
                        .fill(isFirst ? themeManager.accent.opacity(0.18) : CinemaColor.surfaceContainerHighest)
                        .frame(width: 40, height: 40)
                    Image(systemName: sub.icon)
                        .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                        .foregroundStyle(isFirst ? themeManager.onAccentContainer : themeManager.accent)
                }

                Text(sub.localizedName(loc))
                    .font(CinemaFont.dynamicSystem(18, weight: .semibold, relativeTo: .headline))
                    .tracking(-0.3)
                    // Same one-line rule as the landing pills above.
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(isFirst ? themeManager.onAccentContainer : CinemaColor.onSurface)

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    .foregroundStyle(isFirst ? themeManager.onAccentContainer.opacity(0.85) : CinemaColor.onSurfaceVariant.opacity(0.6))
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .background {
                if isFirst {
                    RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                        .fill(themeManager.accentContainer)
                } else {
                    RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                                .fill(CinemaColor.surfaceContainerHigh.opacity(0.6))
                        )
                }
            }
            .shadow(color: isFirst ? themeManager.accentContainer.opacity(0.3) : .clear, radius: 20, y: 4)
        }
        .buttonStyle(.plain)
    }

    // MARK: - iOS Interface Sub-Detail Views

    @ViewBuilder
    func iOSInterfaceSubDetailView(for sub: InterfaceSubcategory) -> some View {
        // Menu has its own root chrome (background + title); the other
        // sub-pages share the standard ScrollView + glassPanel wrapper.
        if sub == .menu {
            MenuSettingsScreen()
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                    switch sub {
                    case .menu:       EmptyView() // handled above
                    case .homePage:   iOSHomePageSection
                    case .library:    iOSLibrarySection
                    case .detailPage: iOSDetailPageSection
                    }
                }
                .padding(.horizontal, CinemaSpacing.spacing3)
                .padding(.bottom, CinemaSpacing.spacing8)
            }
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(sub.localizedName(loc))
            .navigationBarTitleDisplayMode(.large)
        }
    }

    var iOSHomePageSection: some View {
        VStack(spacing: 0) {
            iOSToggleRowsJoined(homePageToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)

            // "Genre rows" is a section toggle; when on, drill into a native
            // multi-select to choose which genres surface as rows on Home.
            if showGenreRows {
                iOSSettingsDivider
                NavigationLink {
                    IOSHomeGenrePickerView()
                } label: {
                    iOSSettingsRow {
                        HStack {
                            iOSRowIcon(systemName: "theatermasks", color: themeManager.accent)
                            Text(loc.localized("settings.homePage.genreRows.choose"))
                                .font(CinemaFont.dynamicLabel(.large))
                                .foregroundStyle(CinemaColor.onSurface)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: CinemaScale.pt(13), weight: .semibold))
                                .foregroundStyle(CinemaColor.onSurfaceVariant)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
    }

    var iOSLibrarySection: some View {
        VStack(spacing: 0) {
            iOSSettingsRow {
                // Label on its own line, the two-option control full-width
                // below it — side-by-side gets squeezed to "Par…/Tout…" once
                // the label + buttons can't share one row (e.g. FR @ 100%).
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                    HStack {
                        iOSRowIcon(systemName: "square.grid.2x2", color: themeManager.accent)
                        Text(loc.localized("settings.libraryLayout"))
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(CinemaColor.onSurface)
                        Spacer()
                    }
                    libraryLayoutPicker
                }
            }
        }
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
    }

    /// Full-width two-option control. "By genre" = browse (hero + genre rows);
    /// "Show all" = flat grid. Each button takes half the row so the full FR
    /// labels ("Par genre" / "Tout afficher") fit without truncation.
    var libraryLayoutPicker: some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            libraryLayoutButton(.browse, label: loc.localized("settings.libraryLayout.browse"))
            libraryLayoutButton(.grid, label: loc.localized("settings.libraryLayout.grid"))
        }
    }

    func libraryLayoutButton(_ option: LibraryBrowseLayout, label: String) -> some View {
        let isSelected = (LibraryBrowseLayout(rawValue: libraryBrowseLayout) ?? .browse) == option
        return Button {
            libraryBrowseLayout = option.rawValue
        } label: {
            Text(label)
                .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                .foregroundStyle(isSelected ? themeManager.onAccent : CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: CinemaRadius.medium)
                        .fill(isSelected ? themeManager.accent : CinemaColor.surfaceContainerHigh)
                )
        }
        .buttonStyle(.plain)
    }

    var iOSDetailPageSection: some View {
        VStack(spacing: 0) {
            iOSToggleRowsJoined(detailPageToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
        }
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
    }

    /// Page Lecture top-level : réglages du player (la section Débogage est
    /// devenue la catégorie Debug, 2026-10-22).
    var iOSPlaybackDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(spacing: 0) {
                iOSToggleRowsJoined(playbackToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
                iOSSettingsDivider
                iOSSleepTimerRow
            }
            .glassPanel(cornerRadius: CinemaRadius.extraLarge)
            PlaybackLanguageSection()
        }
    }

    /// Page Debug (dernière catégorie) : les outils QA qui fermaient la page
    /// Lecture, inchangés. Visible hors App Store — voir
    /// `SettingsCategory.showsDebug` et `Settings/CLAUDE.md`.
    var iOSDebugDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                VStack(spacing: 0) {
                    iOSToggleRowsJoined(debugToggleRows, accent: themeManager.accent, animated: motionEffects, loc: loc)
                    iOSSettingsDivider
                    EntitlementDebugRows()
                    iOSSettingsDivider
                    DiagnosticsExportRows()
                    iOSSettingsDivider
                    iOSLiveChannelsTrialRow
                }
                .glassPanel(cornerRadius: CinemaRadius.extraLarge)

                Text(loc.localized("settings.debug.diagnostics.footer"))
                    .font(CinemaFont.dynamicLabel(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.horizontal, CinemaSpacing.spacing2)
            }
        }
    }

    /// « Chaînes (essai) »: pushes the live TV channel list — the same
    /// `NavigationLink` row as Interface → Accueil's « Choisir les genres »
    /// (`iOSHomePageSection`), the Debug page's only row that pushes a screen.
    var iOSLiveChannelsTrialRow: some View {
        NavigationLink {
            LiveChannelsTrialScreen()
        } label: {
            iOSSettingsRow {
                HStack {
                    iOSRowIcon(systemName: "tv", color: .orange)
                    Text(loc.localized("settings.debug.liveChannels"))
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(13), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - iOS Reusable Components

    var profileHeader: some View {
        // One keychain read for the whole header. `username` is not a stored
        // value — every access is a `SecItemCopyMatching` round-trip to
        // securityd plus a `JSONDecoder` init and decode — and this header
        // paid it twice per body pass: once for the label, once more inside
        // `profileAvatar`. Read it once here and thread it down.
        let name = username
        return HStack(spacing: CinemaSpacing.spacing4) {
            profileAvatar(name: name)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(name)
                    .font(CinemaFont.headline(.small))
                    .foregroundStyle(CinemaColor.onSurface)

                Text(loc.localized("settings.premiumMember"))
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }

            Spacer()
        }
        .padding(CinemaSpacing.spacing4)
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
    }

    /// Account avatar. Renders the Jellyfin primary image for the signed-in
    /// user when available, with an accent gradient + initial underneath as
    /// the fallback (covers "no image set" and offline cases uniformly).
    /// Takes the display name as a parameter rather than re-reading `username`:
    /// its only caller (`profileHeader`) already resolved it, and that property
    /// hits the keychain on every access.
    @ViewBuilder
    func profileAvatar(name: String) -> some View {
        // `appState.currentUser` is hydrated by `refreshCurrentUser()` via
        // `getUserByID` for every account — unlike `getUsers()` which is
        // admin-only and 401s for regular users (the avatar silently never
        // rendered for them when this fetched its own copy).
        UserAvatar(
            userId: appState.currentUserId,
            name: name,
            primaryImageTag: appState.currentUser?.primaryImageTag,
            size: 56
        )
    }

    var liveBadge: some View {
        serverStatusBadge(label: loc.localized("settings.live"), fontSize: 13)
    }

    @ViewBuilder
    func navigationRow(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            iOSSettingsRow {
                HStack {
                    iOSRowIcon(systemName: icon, color: CinemaColor.onSurfaceVariant)

                    Text(label)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                        .foregroundStyle(CinemaColor.outlineVariant)
                }
            }
        }
        .buttonStyle(.plain)
    }
    // MARK: - Sleep Timer Row (iOS)

    /// Menu-based picker for the default sleep timer duration. Label matches the selected
    /// option's localized name ("Off", "30 minutes", etc.).
    @ViewBuilder
    var iOSSleepTimerRow: some View {
        iOSSettingsRow {
            HStack {
                iOSRowIcon(systemName: "moon.zzz", color: themeManager.accent)
                Text(loc.localized("settings.sleepTimer"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
                Menu {
                    ForEach(SleepTimerOption.allCases) { option in
                        Button {
                            sleepTimerMinutes = option.rawValue
                        } label: {
                            if sleepTimerMinutes == option.rawValue {
                                Label(loc.localized(option.localizationKey), systemImage: "checkmark")
                            } else {
                                Text(loc.localized(option.localizationKey))
                            }
                        }
                    }
                } label: {
                    let selected = SleepTimerOption(rawValue: sleepTimerMinutes) ?? .disabled
                    HStack(spacing: 4) {
                        Text(loc.localized(selected.localizationKey))
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: CinemaScale.pt(11), weight: .semibold))
                            .foregroundStyle(CinemaColor.outlineVariant)
                    }
                }
                .tint(themeManager.accent)
            }
        }
    }
}

/// The active-server card of Réglages → Serveur, with the « Mes serveurs »
/// card context menu for that server: « Renommer » and « Adresse locale… », never
/// « Supprimer » (the server the app is on cannot be removed). The flow is the
/// shared `ServerEntryEditor` (`ServerEntryEditing.swift`), the very one the
/// « Mes serveurs » cards use.
///
/// A standalone `View` owning its editor, NOT a part of the `iOSServerDetail`
/// extension property: that page is a `navigationDestination(item:)`, where an
/// extension property does not re-render on `@Observable` changes (root RULE),
/// so the alerts hung off it would never open. The menu targets
/// `appState.activeServerId` (never `currentActiveEntry`, `ServersScreen` RULE
/// (a)) and carries only the id — the edits re-resolve the entry at action time.
struct IOSActiveServerCard<Badge: View>: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @ViewBuilder let badge: () -> Badge

    @State private var editor = ServerEntryEditor()

    /// The server the app is ON, when it is in the registry.
    private var activeId: String? {
        guard let id = appState.activeServerId,
              appState.servers.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
        HStack(spacing: CinemaSpacing.spacing3) {
            ZStack {
                RoundedRectangle(cornerRadius: CinemaRadius.medium)
                    .fill(themeManager.accent.opacity(0.15))
                    .frame(width: 40, height: 40)

                Image(systemName: "server.rack")
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                    .foregroundStyle(themeManager.accent)
            }

            IOSActiveServerLabel(badge: badge)
        }
        .padding(CinemaSpacing.spacing4)
        .glassPanel(cornerRadius: CinemaRadius.extraLarge)
        // The long press answers on the whole panel, padding included, and the
        // lifted preview keeps the panel's corners.
        .contentShape(.interaction, shape)
        .contentShape(.contextMenuPreview, shape)
        .contextMenu {
            if let activeId {
                editor.renameButton(for: activeId, appState: appState, loc: loc)
                editor.localAddressButton(for: activeId, appState: appState, loc: loc)
            }
        }
        .serverEntryEditing(editor)
    }
}

/// Name + address of the active server on the Server page.
///
/// A standalone `View` with its own `@Environment`, NOT a read of
/// `SettingsScreen.serverName`: that page is rendered through
/// `navigationDestination(item:)`, where an extension property does not
/// re-render on `@Observable` changes (see the iOS `NavigationStack` RULE) —
/// a switch made from « Mes serveurs », presented over this page, left the
/// previous server's name on it.
///
/// The status badge (« EN LIGNE ») rides the NAME row, so the address and
/// route lines under it span the card's full width: beside the badge they had
/// ~135 pt on an iPhone, the public address was cut and « Local · host:port »
/// never fit.
struct IOSActiveServerLabel<Badge: View>: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @ViewBuilder let badge: () -> Badge

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                Text(appState.activeServerDisplayName)
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)

                badge()
                    .fixedSize()
            }

            Text(appState.activeServerAddress ?? loc.localized("settings.server.unknownAddress"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .truncationMode(.middle)

            // The road being dialled: « Local · 192.168.1.10:8920 » / « Internet ».
            ServerRouteLine(font: CinemaFont.dynamicLabel(.medium))
        }
    }
}

// MARK: - iOS Home Genre Rows Picker

/// Native multi-select `List` for choosing which genres appear as rows on
/// Home. Pushed from the Home page settings section. Standalone `View` so its
/// `@State` (fetched genres) and `@AppStorage` selection drive re-renders even
/// though it's reached through a `NavigationLink` inside the settings stack.
/// Selection persists through `HomeGenrePreferences` (`home.selectedGenres`).
struct IOSHomeGenrePickerView: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    /// Held only for reactivity — the source of truth is `HomeGenrePreferences`.
    @AppStorage(SettingsKey.homeSelectedGenres) private var selectionJSON: String = ""
    @State private var availableGenres: [String] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if availableGenres.isEmpty {
                EmptyStateView(
                    systemImage: "theatermasks",
                    title: loc.localized("settings.homePage.genreRows.empty")
                )
            } else {
                List(availableGenres, id: \.self, selection: selectionBinding) { genre in
                    Text(genre)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .listRowBackground(CinemaColor.surfaceContainer)
                }
                .environment(\.editMode, .constant(.active))
                .scrollContentBackground(.hidden)
                .tint(themeManager.accent)
            }
        }
        .background(CinemaColor.surface.ignoresSafeArea())
        .navigationTitle(loc.localized("settings.homePage.genreRows"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !availableGenres.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.localized(allSelected
                        ? "settings.homePage.genreRows.deselectAll"
                        : "settings.homePage.genreRows.selectAll")) {
                        HomeGenrePreferences.setSelectedGenres(allSelected ? [] : availableGenres)
                    }
                    .tint(themeManager.accent)
                }
            }
        }
        .task { await loadGenres() }
    }

    /// `true` when every available genre is currently selected — drives the
    /// select-all / deselect-all toggle label and action.
    private var allSelected: Bool {
        !availableGenres.isEmpty && selectionBinding.wrappedValue.count == availableGenres.count
    }

    /// `Set` binding the multi-select `List` drives. The getter falls back to a
    /// default prefix while unconfigured so the checkmarks match what Home
    /// shows; the first edit materializes the explicit selection.
    private var selectionBinding: Binding<Set<String>> {
        Binding(
            get: {
                let explicit = HomeGenrePreferences.decode(selectionJSON)
                if explicit.isEmpty && !HomeGenrePreferences.isConfigured() {
                    return Set(availableGenres.prefix(HomeGenrePreferences.defaultRowCount))
                }
                return Set(explicit)
            },
            set: { newValue in
                // Persist in canonical (available) order — matches Home's row order.
                HomeGenrePreferences.setSelectedGenres(availableGenres.filter { newValue.contains($0) })
            }
        )
    }

    private func loadGenres() async {
        guard let userId = appState.currentUserId else { isLoading = false; return }
        let genres = (try? await appState.apiClient.getGenres(
            userId: userId, includeItemTypes: [.movie, .series]
        )) ?? []
        availableGenres = genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        isLoading = false
    }
}

#endif
