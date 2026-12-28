import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - tvOS Layout

#if os(tvOS)
/// What the landing's brand panel follows of the page's scroll view.
struct TVLandingScrollMetrics: Equatable {
    var offset: CGFloat
    var visibleHeight: CGFloat
}

extension SettingsScreen {

    var tvOSLayout: some View {
        // Wrap in a ScrollView + ScrollViewReader so we can force the page to
        // scroll back to its top whenever the user pops back from a category
        // detail. Without this, tvOS keeps the page scrolled (or focus stranded)
        // and the system top tab bar can stay hidden behind page content.
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id("settings.top")

                Group {
                    if showsAppIconPage {
                        // Apparence → « Icône de l'app » (lot D, design B).
                        tvAppIconPage
                            .tvBackAction { closeAppIconPage() }
                    } else if let sub = selectedInterfaceSub {
                        // Three-level state: pop sub → hub.
                        //
                        // Registered on `TVBackCoordinator` rather than held in
                        // a local `.onExitCommand`: `MainTabView` now carries
                        // one on the `TabView`, and on tvOS the ANCESTOR wins —
                        // a handler here would simply never run, and Menu would
                        // skip the sub-page: focus would go up into the tab bar.
                        tvInterfaceSubDetailView(for: sub)
                            .tvBackAction { closeInterfaceSub() }
                    } else if let category = selectedCategory {
                        tvDetailView(for: category)
                            .tvBackAction { closeCategory() }
                    } else {
                        tvLandingPage
                    }
                }
                // Hold full height so the visual layout is unchanged from the
                // pre-ScrollView version (brand panel + categories centered).
                .frame(maxWidth: .infinity, minHeight: tvLandingMinHeight, maxHeight: .infinity)
            }
            .scrollClipDisabled()
            // Only the landing reads it (`tvBrandPanel`): written there alone,
            // so scrolling a detail page never re-renders the screen.
            .onScrollGeometryChange(for: TVLandingScrollMetrics.self) { geometry in
                TVLandingScrollMetrics(
                    offset: (geometry.contentOffset.y + geometry.contentInsets.top).rounded(),
                    visibleHeight: (geometry.containerSize.height - geometry.contentInsets.top
                                    - geometry.contentInsets.bottom).rounded()
                )
            } action: { _, metrics in
                let onLanding = selectedCategory == nil && selectedInterfaceSub == nil && !showsAppIconPage
                let offset = onLanding ? max(0, metrics.offset) : 0
                if offset != tvLandingScrollY { tvLandingScrollY = offset }
                if metrics.visibleHeight != tvLandingVisibleHeight { tvLandingVisibleHeight = metrics.visibleHeight }
            }
            // Another account: its Live TV sources are another list (another
            // server, perhaps) — the page closes (Demandes' account-change
            // reset). On the layout, not the category, so it runs whatever
            // the Settings page on screen.
            .onChange(of: appState.activeAccountKey) { _, _ in
                settingsNav.closeAccountScopedPages()
            }
            .onChange(of: selectedCategory) { _, newValue in
                // The sources page belongs to « TV en direct » alone: any
                // other category (or none) closes it.
                if newValue != .liveTV { settingsNav.liveTvSourcesPage = nil }
                // When a category is closed (newValue == nil), bring the page
                // back to the top so the tab bar resurfaces naturally.
                if newValue == nil {
                    selectedInterfaceSub = nil
                    showsAppIconPage = false
                    settingsNav.requestsUserId = nil
                    settingsNav.requestsPage = nil
                    tierChipFocusable = false
                    proxy.scrollTo("settings.top", anchor: .top)
                }
            }
            // « Licences open source » sits low enough that focusing it
            // scrolls the landing a little, which hides the tab bar: from the
            // chip — nothing above it in its column — Up then found nothing
            // at all. The chip brings the page back to its top.
            .onChange(of: focusedItem) { _, item in
                if item == .tierChip { proxy.scrollTo("settings.top", anchor: .top) }
            }
            .onChange(of: selectedInterfaceSub) { _, newValue in
                if newValue == nil {
                    proxy.scrollTo("settings.top", anchor: .top)
                }
            }
            .onChange(of: showsAppIconPage) { _, _ in
                proxy.scrollTo("settings.top", anchor: .top)
            }
            // No `.onAppear { scrollTo(top) }` — that fired whenever SwiftUI
            // re-presented this view inside the `TabView` (which happens on
            // every `MenuConfigStore` mutation now that the sub-nav state
            // survives the remount via `SettingsNavCoordinator`), yanking the
            // user back to the top of the page and dropping focus on the
            // row they were just touching. A fresh `ScrollView` already
            // starts at the top — no explicit reset needed on first appear.
        }
        .background {
            if selectedCategory == .pro {
                // « Votre niveau » (design D): the tier's material, edge to
                // edge — the screen is the membership card.
                ProTierMaterial(tier: entitlements.proTier(earlyAdopter: earlyAdopter),
                                accent: themeManager.accent(onDarkImage: true), glowRadius: 1400)
                    // The pills and the small print sit low: shade the foot.
                    .overlay {
                        LinearGradient(colors: [.clear, CinemaColor.metalShade.opacity(0.55)],
                                       startPoint: .center, endPoint: .bottom)
                    }
                    .ignoresSafeArea()
            } else {
                // Centered accent bloom — persists across all other settings pages
                Circle()
                    .fill(themeManager.accent.opacity(0.3))
                    .frame(width: CinemaBloom.settingsSize, height: CinemaBloom.settingsSize)
                    .blur(radius: CinemaBloom.settingsBlur)
            }
        }
        .task { await loadServerUsers() }
        .task { await probeQuickConnect() }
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

    // MARK: Closing a page (Menu or its « ‹ » row)

    /// Each closes the page AND gives the focus back to the row that opened
    /// it (`SettingsReturnFocus`). In these three, never in an `onChange` of
    /// the page: a page also closes by itself (another account, a route
    /// elsewhere), and that must not move the focus.
    func closeCategory() {
        let closed = selectedCategory
        selectedCategory = nil
        returnFocus(to: closed.flatMap(SettingsReturnFocus.row(closing:)))
    }

    func closeInterfaceSub() {
        let closed = selectedInterfaceSub
        selectedInterfaceSub = nil
        returnFocus(to: closed.map(SettingsReturnFocus.row(closing:)))
    }

    func closeAppIconPage() {
        showsAppIconPage = false
        returnFocus(to: SettingsReturnFocus.appIconRow)
    }

    /// Next turn: the row is drawn by then (Demandes' and the Live TV
    /// sources' pattern).
    private func returnFocus(to row: SettingsFocus?) {
        guard let row else { return }
        Task { @MainActor in focusedItem = row }
    }

    // MARK: tvOS Landing Page

    var tvLandingPage: some View {
        HStack(alignment: .top, spacing: 0) {
            // Left Side: Identity & Logo (40%). One screen tall and pinned:
            // centred on the SCREEN, never on the menu column — which grew
            // taller than the screen (Debug, the footer) and dragged the logo
            // down with it (user report 2026-10-23) — and held in place while
            // the menu scrolls.
            tvBrandPanel
                .frame(maxWidth: .infinity)
                .frame(height: max(tvLandingVisibleHeight, tvLandingMinHeight))
                .offset(y: tvLandingScrollY)

            // Right Side: Navigation Categories (60%)
            tvNavigationPanel
                .frame(maxWidth: .infinity)
        }
        // `canOpenURL` is an IPC: re-resolved each time the landing appears
        // (including a pop back from a category), never per render.
        .onAppear { rateAppURL = AppUpdateChecker.rateAppURL() }
        // Only a landing item arms the chip: on a return from a category the
        // value still names that page's last focus until tvOS picks anew.
        .onChange(of: focusedItem) { _, item in
            switch item {
            case .category, .rateApp: tierChipFocusable = true
            default: break
            }
        }
        // Another tab, or a category: the landing will pick a first focus
        // again when it comes back, which must be a pill again.
        .onDisappear { tierChipFocusable = false }
        // Up into the tab bar: Select on « Réglages » brings focus back with
        // the same top-leading pick, and the armed chip won it (recette
        // 2026-10-23, DEF-TV2) — re-selecting the current tab never fires
        // `onDisappear`. Not `focusedItem == nil`: « Licences open source »
        // has no focus value either, and Left from it must reach the chip.
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { note in
            if TVTopBarFocus.isInTopBar(note) == true { tierChipFocusable = false }
        }
    }

    var tvBrandPanel: some View {
        VStack(spacing: CinemaSpacing.spacing6) {
            Spacer()

            Image("AppLogo")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 400, height: 400)
                .shadow(color: headerTierLook.map { $0.tier == .free ? themeManager.accent.opacity(0.5) : $0.glow } ?? themeManager.accent.opacity(0.5), radius: 40)
                // « Votre niveau » (design D): the medal. No ring on tvOS —
                // the parallax logo is transparent, a frame would float.
                .overlay(alignment: .bottomTrailing) {
                    if let look = headerTierLook, let glyph = look.glyph {
                        Image(systemName: glyph)
                            .font(.system(size: CinemaScale.pt(26), weight: .black))
                            .foregroundStyle(look.medalInk)
                            .frame(width: 84, height: 84)
                            .background(look.medalFill, in: Circle())
                            .padding(6)
                            .background(CinemaColor.surface, in: Circle())
                            .offset(x: -40, y: -40)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityHidden(true)

            VStack(spacing: CinemaSpacing.spacing2) {
                Text(loc.localized("settings.systemSettings"))
                    .font(.system(size: CinemaScale.pt(48), weight: .heavy))
                    .foregroundStyle(CinemaColor.onSurface)
                    .tracking(-1)

                Text(loc.localized("settings.version", appVersion))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .opacity(0.8)
                    .tracking(0.5)

                // The door to « Votre niveau ». Disabled until a pill has had
                // focus: the landing must open (and come back from a
                // category) on the menu on the right, and tvOS would
                // otherwise pick this chip, nearer the top-leading corner
                // (recette 2026-10-14, TV-06; same pick as TV-09).
                if let look = headerTierLook {
                    ProTierChip(tier: look.tier) { selectedCategory = .pro }
                        .focused($focusedItem, equals: .tierChip)
                        // Right from the chip opens the menu at its TOP
                        // (« Apparence »), the way the landing opens — never
                        // at the nearest row (« Licences open source », at the
                        // chip's height; recette 2026-10-23, Q-PUCE). The chip
                        // has nothing to its right (the menu is NOT a focus
                        // section), so this handler is the only mover: a
                        // user-initiated write, no automatic pick to lose to.
                        .onMoveCommand { direction in
                            guard direction == .right, let first = tvLandingCategories.first else { return }
                            focusedItem = .category(first.rawValue)
                        }
                        .padding(.top, CinemaSpacing.spacing4)
                        .disabled(!tierChipFocusable)
                }
            }

            Spacer()
        }
        // The whole panel is the section, so a left press from ANY pill —
        // « Apparence » sits far above the chip — lands on it.
        .focusSection()
    }

    var tvNavigationPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                ForEach(tvLandingCategories) { category in
                    tvCategoryButton(category)
                }

                tvRateAppButton
                    .padding(.top, CinemaSpacing.spacing5)
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)

            Spacer()

            // System Information bar + about footer (open-source licences —
            // reachable by pressing down past the last category pill; plain
            // vertical stack, no .focusSection() needed)
            tvSystemInfoBar
                .padding(.horizontal, CinemaTVLayout.pagePadding)

            tvLicensesButton
                .padding(.horizontal, CinemaTVLayout.pagePadding)
                .padding(.bottom, CinemaSpacing.spacing8)
        }
        // Deliberately NOT a `.focusSection()`: as one, it answered a right
        // press from the chip with its NEAREST row, « Licences open source »
        // (DEF-TV1's first fix, refused 2026-10-23, Q-PUCE). The chip's own
        // `onMoveCommand` sends Right to the first pill instead.
    }

    /// The landing's category pills, top to bottom — the Administration
    /// category is iOS-only. `isAdmin: false` is safe for it because the
    /// filter short-circuits on `isTVOS: true` regardless of the admin flag.
    /// « Demandes » is the deliberate exception: it reads the REAL admin flag
    /// (`showsRequestsCategory`), its admin rows living inside the page.
    var tvLandingCategories: [SettingsCategory] {
        SettingsCategory.visibleCases(isAdmin: false, isTVOS: true, showsDebug: showsDebugCategory,
                                      showsRequests: showsRequestsCategory, showsLiveTV: showsLiveTVCategory)
    }

    @ViewBuilder
    func tvCategoryButton(_ category: SettingsCategory) -> some View {
        let isFocused = focusedItem == .category(category.rawValue)
        // A Pro category (Demandes) a free user still sees, badged: the press
        // opens the Pro sheet instead of the page, as on iOS.
        let isLocked = category.proFeature.map { proAccess?.allows($0) == false } ?? false

        Button {
            if let feature = category.proFeature, proAccess?.admit(feature) == false { return }
            selectedCategory = category
        } label: {
            HStack(spacing: CinemaSpacing.spacing4) {
                // Icon circle
                ZStack {
                    Circle()
                        .fill(isFocused ? themeManager.accent.opacity(0.18) : CinemaColor.surfaceContainerHighest)
                        .frame(width: 56, height: 56)

                    Image(systemName: category.icon)
                        .font(CinemaFont.headline(.small))
                        .foregroundStyle(isFocused ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
                }

                // Label
                // One line, never cut mid-word: at 130 % the focused pill's
                // subtitle squeezed « Apparence » onto two lines (recette
                // 2026-10-26, PRO-07-B). The title keeps its room first.
                Text(category.localizedName(loc))
                    .font(.system(size: CinemaScale.pt(28), weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(isFocused ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .layoutPriority(1)

                Spacer()

                // Subtitle + chevron
                if let subtitle = category.subtitle(loc, themeManager: themeManager), isFocused {
                    // « Mode sombre » when it fits, else « Sombre » (user,
                    // 2026-10-27): « Mode… » at 130 % said nothing.
                    ViewThatFits(in: .horizontal) {
                        Text(subtitle)
                        Text(category.shortSubtitle(loc, themeManager: themeManager) ?? subtitle)
                    }
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(themeManager.onAccentContainer.opacity(0.8))
                    .lineLimit(1)
                    // Served after the title but before the Spacer, which
                    // would otherwise split the room with it.
                    .layoutPriority(0.5)
                }

                if !isLocked, category == .requests, let pending = pendingBadgeLabel {
                    SettingsCountBadge(label: pending, onAccent: isFocused)
                }

                if isLocked {
                    ProBadge(ink: isFocused ? themeManager.onAccentContainer : nil)
                } else if isFocused {
                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                        .foregroundStyle(themeManager.onAccentContainer.opacity(0.8))
                }
            }
            .modifier(TVLandingPillChrome(isFocused: isFocused, accentContainer: themeManager.accentContainer, animated: motionEffects))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .category(category.rawValue))
        .accessibilityValue(category == .requests ? pendingBadgeValue : "")
        .accessibilityHint(isLocked ? loc.localized("pro.locked.hint") : "")
    }

    /// « Noter JellyGlass » — its own block under the category pills, wearing
    /// their chrome and focus level, with the reason always spelled out under
    /// the label (it opens the App Store, which a category never does). Absent
    /// while `rateAppURL` is `nil`: see `AppUpdateChecker.rateAppURL`.
    @ViewBuilder
    var tvRateAppButton: some View {
        if let url = rateAppURL {
            let isFocused = focusedItem == .rateApp
            Button {
                UIApplication.shared.open(url)
            } label: {
                HStack(spacing: CinemaSpacing.spacing4) {
                    ZStack {
                        Circle()
                            .fill(isFocused ? themeManager.accent.opacity(0.18) : CinemaColor.surfaceContainerHighest)
                            .frame(width: 56, height: 56)
                        Image(systemName: "star.fill")
                            .font(CinemaFont.headline(.small))
                            .foregroundStyle(isFocused ? themeManager.onAccentContainer : themeManager.accent)
                    }

                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                        Text(loc.localized("settings.rateApp"))
                            .font(.system(size: CinemaScale.pt(28), weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(isFocused ? themeManager.onAccentContainer : CinemaColor.onSurface)
                        Text(loc.localized("settings.rateApp.subtitle"))
                            .font(.system(size: CinemaScale.pt(18), weight: .regular))
                            .foregroundStyle(isFocused ? themeManager.onAccentContainer.opacity(0.8) : CinemaColor.onSurfaceVariant)
                    }

                    Spacer()

                    if isFocused {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                            .foregroundStyle(themeManager.onAccentContainer.opacity(0.8))
                    }
                }
                .modifier(TVLandingPillChrome(isFocused: isFocused, accentContainer: themeManager.accentContainer, animated: motionEffects))
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .hoverEffectDisabled()
            .focused($focusedItem, equals: .rateApp)
        }
    }

    var tvSystemInfoBar: some View {
        HStack(spacing: CinemaSpacing.spacing8) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(loc.localized("settings.deviceName"))
                    .font(.system(size: CinemaScale.pt(14), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)

                Text(deviceName)
                    .font(.system(size: CinemaScale.pt(18), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
            }

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(loc.localized("settings.network"))
                    .font(.system(size: CinemaScale.pt(14), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)

                Text(networkName)
                    .font(.system(size: CinemaScale.pt(18), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
            }
        }
        .padding(CinemaSpacing.spacing5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - tvOS Detail Views

    @ViewBuilder
    func tvDetailView(for category: SettingsCategory) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                // Back button
                let backFocused = focusedItem == .back
                Button {
                    // Demandes → a user's page, then a page: closed first,
                    // newest first.
                    if category == .requests, settingsNav.requestsUserId != nil {
                        settingsNav.requestsUserId = nil
                    } else if category == .requests, settingsNav.requestsPage != nil {
                        settingsNav.requestsPage = nil
                    } else if category == .liveTV, canManageLiveTv, settingsNav.liveTvSourcesPage != nil {
                        // TV en direct → Sources → its forms: closed one
                        // level at a time, like Menu; the setup assistant
                        // walks its steps and ignores it mid-add.
                        settingsNav.liveTvSourcesBack()
                    } else {
                        closeCategory()
                    }
                } label: {
                    HStack(spacing: CinemaSpacing.spacing2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                        Text(category.localizedName(loc))
                            .font(CinemaFont.headline(.medium))
                    }
                    // On the Pro page's material (dark in both modes) the
                    // resting ink is the material's, not the page's.
                    .foregroundStyle(backFocused ? themeManager.accent(onDarkImage: category == .pro)
                                     : (category == .pro ? CinemaColor.onTitanium : CinemaColor.onSurface))
                    // Row-level focus (`CinemaTVFocus` stroke + brightness) —
                    // text colour alone was the only signal. The stroke BLEEDS
                    // OUTWARD through negative padding on the overlay rather
                    // than insetting the label, so the label keeps its left
                    // edge aligned with the rows below whether or not it holds
                    // focus — same technique as `TVFocusableProseModifier`.
                    .brightness(backFocused ? CinemaTVFocus.rowBrightness : 0)
                    .overlay {
                        RoundedRectangle(cornerRadius: CinemaRadius.large)
                            .strokeBorder(
                                themeManager.accent(onDarkImage: category == .pro)
                                    .opacity(backFocused ? CinemaTVFocus.strokeOpacity : 0),
                                lineWidth: CinemaTVFocus.strokeWidth
                            )
                            .padding(.horizontal, -CinemaSpacing.spacing3)
                            .padding(.vertical, -CinemaSpacing.spacing2)
                    }
                    .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: backFocused)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .hoverEffectDisabled()
                .focused($focusedItem, equals: .back)
                .environment(\.colorScheme, category == .pro || themeManager.darkModeEnabled ? .dark : .light)

                switch category {
                case .pro:
                    ProScreen()
                case .appearance:
                    tvAppearanceDetail
                case .account:
                    tvAccountDetail
                case .server:
                    tvServerDetail
                case .interface:
                    tvInterfaceDetail
                case .playback:
                    tvPlaybackDetail
                case .liveTV:
                    tvLiveTvDetail
                case .debug:
                    tvDebugDetail
                case .requests:
                    RequestsSettingsScreen()
                case .administration:
                    // Never selected on tvOS — the admin category is filtered
                    // out of the landing pill list. Render nothing as a
                    // safety net.
                    EmptyView()
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing20)
            .padding(.vertical, CinemaSpacing.spacing8)
        }
    }

    // MARK: Appearance Detail (tvOS)

    var tvAppearanceDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvGlassToggle(
                icon: themeManager.darkModeEnabled ? "moon.fill" : "sun.max.fill",
                label: themeManager.darkModeEnabled ? loc.localized("settings.darkMode") : loc.localized("settings.lightMode"),
                key: "darkMode",
                value: Binding(
                    get: { themeManager.darkModeEnabled },
                    set: { themeManager.darkModeEnabled = $0 }
                )
            )

            tvAccentColorPicker

            tvAppIconPicker

            tvLanguagePicker

            // The row keeps the app's own preference; when the system's Reduce
            // Motion is on it wins anyway, and the subtitle says so — otherwise
            // a switch reading "on" over a still screen looks broken.
            tvGlassToggle(
                icon: "sparkles",
                label: loc.localized("settings.motionEffects"),
                key: "motion",
                value: $motionEffectsSetting,
                subtitle: systemReduceMotion ? loc.localized("settings.motionEffects.systemOverride") : nil
            )

            tvSeasonalPicker

            tvGlassToggle(
                icon: "sparkles",
                label: loc.localized("settings.seasonal.ambiance"),
                key: "seasonalAmbiance",
                value: Binding(get: { seasonal.ambianceEnabled }, set: { seasonal.setAmbianceEnabled($0) })
            )

            tvGlassToggle(
                icon: "rectangle.stack",
                label: loc.localized("settings.seasonal.row"),
                key: "seasonalRow",
                value: Binding(get: { seasonal.rowEnabled }, set: { seasonal.setRowEnabled($0) })
            )

            // Below the season's switches, space always kept: appearing over
            // the focused switch shifted it (same fix as iOS).
            let noteTheme = seasonal.activeTheme ?? SeasonalThemeCatalogue.all.first
            Text(loc.localized("settings.seasonal.accentNote", noteTheme.map { loc.localized($0.nameKey) } ?? ""))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .opacity(seasonal.activeTheme == nil ? 0 : 1)
                .accessibilityHidden(seasonal.activeTheme == nil)

            tvFontSizeRow
        }
    }

    // MARK: Account Detail (tvOS)

    var tvAccountDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            tvProfileSection

            tvActionRow(
                id: "profile",
                icon: "person.crop.circle",
                label: loc.localized("profile.title"),
                showsChevron: true,
                action: { showProfile = true }
            )

            tvActionRow(
                id: "favorites",
                icon: "heart",
                label: loc.localized("home.favorites"),
                showsChevron: true,
                action: { showFavoritesScreen = true }
            )

            tvActionRow(
                id: "watchedHistory",
                icon: "clock.arrow.circlepath",
                label: loc.localized("settings.watchedHistory"),
                showsChevron: true,
                action: { showWatchedHistory = true }
            )

            tvActionRow(
                id: "privacySecurity",
                icon: "lock.shield",
                label: loc.localized("settings.privacySecurity"),
                showsChevron: true,
                action: { showPrivacySecurity = true }
            )

            if quickConnectEnabled {
                tvActionRow(
                    id: "quickConnect",
                    icon: "qrcode.viewfinder",
                    label: loc.localized("settings.quickConnect"),
                    showsChevron: true,
                    action: { showQuickConnectAuthorize = true }
                )
            }

            tvActionRow(
                id: "logout",
                icon: "rectangle.portrait.and.arrow.right",
                label: loc.localized("action.logOut"),
                tint: CinemaColor.error,
                action: { showLogOutAlert = true }
            )
        }
    }

    // MARK: Server Detail (tvOS)

    var tvServerDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                HStack(spacing: CinemaSpacing.spacing3) {
                    ZStack {
                        Circle()
                            .fill(themeManager.accent.opacity(0.12))
                            .frame(width: 40, height: 40)
                        Image(systemName: "server.rack")
                            .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                            .foregroundStyle(themeManager.accent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(serverName)
                            .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                            .foregroundStyle(CinemaColor.onSurface)
                        Text(serverAddress)
                            .font(.system(size: CinemaScale.pt(15), weight: .regular))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        // The road being dialled: « Local · 192.168.1.10:8920 » / « Internet ».
                        ServerRouteLine(font: .system(size: CinemaScale.pt(15), weight: .regular))
                    }

                    Spacer()

                    serverStatusBadge(label: loc.localized("settings.connected"), fontSize: 14)
                }

                tvRefreshConnectionButton
                tvRefreshCatalogueButton
            }
            .padding(CinemaSpacing.spacing4)
            .background(
                RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                    .fill(CinemaColor.surfaceContainerLow)
                    .overlay(
                        RoundedRectangle(cornerRadius: CinemaRadius.extraLarge)
                            .fill(CinemaColor.surfaceVariant.opacity(0.6))
                    )
            )

            tvActionRow(
                id: "servers",
                icon: "server.rack",
                label: loc.localized("settings.servers"),
                showsChevron: true,
                action: { showServers = true }
            )

            tvActionRow(
                id: "discover",
                icon: "sparkles",
                label: loc.localized("settings.discoverApp"),
                showsChevron: true,
                action: { showOnboarding = true }
            )

            tvActionRow(
                id: "whatsNew",
                icon: "wand.and.stars",
                label: loc.localized("settings.whatsNew"),
                showsChevron: true,
                action: { showWhatsNew = true }
            )
        }
    }

    // MARK: Playback Detail (tvOS)

    /// Page Lecture top-level : réglages du player (la section Débogage est
    /// devenue la catégorie Debug, 2026-10-22).
    var tvPlaybackDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvToggleList(playbackToggleRows)
            tvSleepTimerRow
            PlaybackLanguageSection()
                .padding(.top, CinemaSpacing.spacing4)
        }
    }

    // MARK: Live TV Detail (tvOS)

    /// Page « TV en direct »: « Chaînes favorites » (a full-screen cover,
    /// `LiveTvFavouritesCover`) while Live TV is available, then — for a
    /// manager — the door to the sources, drawn IN PLACE of the rows
    /// (`LiveTvSourcesTVPage`, its list then its form; Demandes' pattern).
    /// Menu walks back through `.tvBackAction` only — form → list → the
    /// category's rows — reading the level at the press (the closure is
    /// captured once, at appear), and focus returns to the door. Gated on
    /// `canManageLiveTv` too, so a stale page never stays on screen (or
    /// registered) for an account that cannot manage.
    @ViewBuilder
    var tvLiveTvDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            if canManageLiveTv, let page = settingsNav.liveTvSourcesPage {
                LiveTvSourcesTVPage(page: page)
                    // The page — its view model, its list — belongs to ONE
                    // account: a new account is a new page.
                    .id(appState.activeAccountKey)
                    .tvBackAction { [settingsNav] in
                        settingsNav.liveTvSourcesBack()
                    }
            } else {
                if liveTv.isAvailable {
                    tvActionRow(
                        id: "liveTvFavourites",
                        icon: "star",
                        label: loc.localized("settings.liveTv.favourites"),
                        showsChevron: true,
                        action: { showLiveTvFavourites = true }
                    )
                }
                if LiveTvSettingsVisibility.showsSourcesDoor(canManage: canManageLiveTv) {
                    // No `ProFeatureAccess`, no badge: the sources are not a
                    // Pro feature (Conflict C3).
                    tvActionRow(
                        id: Self.liveTvSourcesRowID,
                        icon: "antenna.radiowaves.left.and.right",
                        label: loc.localized("settings.liveTv.sources"),
                        showsChevron: true,
                        action: { settingsNav.liveTvSourcesPage = .list }
                    )
                }
            }
        }
        // Back from the sources (Menu or the « ‹ TV en direct » row): focus
        // returns to the door once the rows are drawn again.
        .onChange(of: settingsNav.liveTvSourcesPage) { closed, now in
            // Only while the category is on screen: a page closed with the
            // category (or by a route elsewhere) has no door to return to.
            guard now == nil, closed != nil, selectedCategory == .liveTV else { return }
            Task { @MainActor in focusedItem = .toggle(Self.liveTvSourcesRowID) }
        }
    }

    static let liveTvSourcesRowID = "liveTvSources"

    // MARK: Debug Detail (tvOS)

    /// Page Debug (dernière catégorie) : les outils QA qui fermaient la page
    /// Lecture, inchangés. Visible hors App Store — voir
    /// `SettingsCategory.showsDebug` et `Settings/CLAUDE.md`.
    var tvDebugDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvToggleList(debugToggleRows)
            // Read-only: pressing it only re-reads the stores (local + the
            // iCloud mirror) — a focusable row is the only kind tvOS can reach.
            tvActionRow(
                id: "entitlement",
                icon: "crown",
                label: loc.localized("settings.debug.entitlement"),
                subtitle: entitlementStatusText(entitlements.state, loc: loc),
                action: { entitlements.refresh() }
            )
            #if DEBUG
            // Custom Binding: the write goes through the store's mutator,
            // never a property setter (`@Observable` RULE).
            tvToggleList([
                .init(
                    id: "debugSimulatePro",
                    icon: "crown.fill",
                    label: loc.localized("settings.debug.simulatePro"),
                    value: Binding(
                        get: { entitlements.debugOverride },
                        set: { entitlements.setDebugOverride($0) }
                    )
                )
            ])
            #endif
            // DEBUG: cycles the override; Release: asks the App Store again.
            tvActionRow(
                id: "earlyAdopter",
                icon: "star.circle",
                label: loc.localized("settings.debug.earlyAdopter"),
                subtitle: [earlyAdopterStatusText(earlyAdopter, loc: loc), earlyAdopterFactsText(earlyAdopter, loc: loc)]
                    .compactMap { $0 }
                    .joined(separator: "\n"),
                action: { earlyAdopterRowAction(earlyAdopter) }
            )
            #if DEBUG || PRO_PREVIEW
            // Free / Pro / founder, forced — cycles on each press.
            tvActionRow(
                id: "proTier",
                icon: "person.2.badge.key",
                label: loc.localized("settings.debug.proTier"),
                subtitle: proTierText(entitlements, earlyAdopter: earlyAdopter, loc: loc),
                action: { entitlements.setProTierOverride(entitlements.proTierOverride.next) }
            )
            #endif
            // tvOS has no share sheet and no MetricKit (every MetricKit class
            // is `API_UNAVAILABLE(tvos)`), so the export is iOS-only. The row
            // stays so the limitation is stated rather than silently absent;
            // pressing it repeats the explanation instead of doing nothing.
            tvActionRow(
                id: "diagnostics",
                icon: "doc.text.magnifyingglass",
                label: loc.localized("settings.debug.exportDiagnostics"),
                subtitle: loc.localized("settings.debug.exportDiagnostics.tvUnavailable"),
                action: {
                    toasts.info(
                        loc.localized("settings.debug.exportDiagnostics"),
                        message: loc.localized("settings.debug.exportDiagnostics.tvUnavailable")
                    )
                }
            )
        }
    }

    // MARK: - Action Rows (tvOS)

    var tvRefreshCatalogueButton: some View {
        tvActionRow(
            id: "refreshCatalogue",
            icon: "arrow.triangle.2.circlepath",
            label: loc.localized("settings.refreshCatalogue"),
            subtitle: loc.localized("settings.refreshCatalogue.subtitle"),
            action: refreshCatalogue
        )
    }

    var tvLicensesButton: some View {
        tvActionRow(
            id: "licenses",
            icon: "doc.text",
            label: loc.localized("settings.licenses"),
            showsChevron: true,
            action: { showLicenses = true }
        )
    }

    // MARK: Interface Detail (tvOS) — Hub of sub-pages

    /// Renders a list of focusable rows, one per `InterfaceSubcategory`. Each
    /// row sets `selectedInterfaceSub`, triggering the third-level page below.
    var tvInterfaceDetail: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            ForEach(InterfaceSubcategory.allCases) { sub in
                tvActionRow(
                    focus: .interfaceSub(sub.rawValue),
                    icon: sub.icon,
                    label: sub.localizedName(loc),
                    showsChevron: true,
                    action: { selectedInterfaceSub = sub }
                )
            }
        }
    }

    // MARK: tvOS Interface Sub-Detail

    @ViewBuilder
    func tvInterfaceSubDetailView(for sub: InterfaceSubcategory) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                let backFocused = focusedItem == .back
                Button {
                    closeInterfaceSub()
                } label: {
                    HStack(spacing: CinemaSpacing.spacing2) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                        Text(sub.localizedName(loc))
                            .font(CinemaFont.headline(.medium))
                    }
                    .foregroundStyle(backFocused ? themeManager.accent : CinemaColor.onSurface)
                    // Row-level focus (`CinemaTVFocus` stroke + brightness) —
                    // text colour alone was the only signal. The stroke BLEEDS
                    // OUTWARD through negative padding on the overlay rather
                    // than insetting the label, so the label keeps its left
                    // edge aligned with the rows below whether or not it holds
                    // focus — same technique as `TVFocusableProseModifier`.
                    .brightness(backFocused ? CinemaTVFocus.rowBrightness : 0)
                    .overlay {
                        RoundedRectangle(cornerRadius: CinemaRadius.large)
                            .strokeBorder(
                                themeManager.accent.opacity(backFocused ? CinemaTVFocus.strokeOpacity : 0),
                                lineWidth: CinemaTVFocus.strokeWidth
                            )
                            .padding(.horizontal, -CinemaSpacing.spacing3)
                            .padding(.vertical, -CinemaSpacing.spacing2)
                    }
                    .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: backFocused)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .hoverEffectDisabled()
                .focused($focusedItem, equals: .back)

                switch sub {
                case .menu:       tvMenuSection
                case .homePage:   tvHomePageSection
                case .library:    tvLibrarySection
                case .detailPage: tvDetailPageSection
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing20)
            .padding(.vertical, CinemaSpacing.spacing8)
        }
    }

    var tvHomePageSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvToggleList(homePageToggleRows)
            if showGenreRows {
                TVHomeGenrePickerView()
            }
        }
    }

    var tvLibrarySection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvLibraryLayoutRow

            tvGlassToggle(
                icon: "viewfinder",
                label: loc.localized("settings.dimUnfocusedPosters"),
                key: "dimUnfocusedPosters",
                value: $dimUnfocusedPosters
            )
        }
    }

    var tvDetailPageSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvToggleList(detailPageToggleRows)
        }
    }

    /// Renders the shared `MenuSettingsScreen` body. The screen returns a
    /// VStack that composes inside the parent `tvInterfaceSubDetailView`'s
    /// ScrollView; no extra wrapping needed.
    var tvMenuSection: some View {
        MenuSettingsScreen()
    }

    /// Renders a `SettingsToggleRow` list as tvOS focused rows. tvOS currently
    /// uses `themeManager.accent` for every icon; `row.tint` is preserved on the
    /// data model but intentionally ignored here to match the pre-refactor
    /// visual (see CLAUDE.md — iOS orange debug icons, tvOS accent icons).
    @ViewBuilder
    func tvToggleList(_ rows: [SettingsToggleRow]) -> some View {
        ForEach(rows) { row in
            tvGlassToggle(icon: row.icon, label: row.label, key: row.id, value: row.value)
        }
    }

    // MARK: - tvOS Reusable Components

    func loadServerUsers() async {
        // Idempotent guard — `.task` re-fires every time `MainTabView` rebuilds
        // its `TabView` content (any menu mutation does this), which would
        // otherwise hit `getUsers`/`getPublicUsers` and trigger a toast on
        // every refresh / kind change. The quick-switch profile section
        // gracefully renders nothing if the list stays empty, and
        // `UserSwitchSheet` does its own fetch with `try?` when opened.
        guard !serverUsersLoadAttempted else { return }
        serverUsersLoadAttempted = true

        // Visibility rule (admin-only getUsers, hidden filter with a
        // current-user exemption, public fallback) is shared with
        // UserSwitchSheet — see AppState.fetchSwitchableUsers. Failures stay
        // silent: the profile section renders nothing on empty, and the
        // sheet does its own deeper retry when actually opened.
        serverUsers = await appState.fetchSwitchableUsers()
    }

    // MARK: - Server Connection

    var tvRefreshConnectionButton: some View {
        tvActionRow(
            focus: .refreshConnection,
            icon: "arrow.clockwise",
            label: loc.localized("settings.refreshConnection"),
            action: { Task { await appState.restoreSession() } }
        )
    }

    // MARK: - Interface Options

    var tvFontSizeRow: some View {
        let isFocused = focusedItem == .toggle("fontSize")
        return Button {
            showFontSizePicker = true
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: "textformat.size")
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                Text(loc.localized("settings.fontSize"))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
                Text("\(Int((fontScale * 100).rounded()))%")
                    .font(.system(size: CinemaScale.pt(17), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down")
                    .font(CinemaFont.label(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, animated: motionEffects, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle("fontSize"))
        .confirmationDialog(loc.localized("settings.fontSize"), isPresented: $showFontSizePicker) {
            ForEach(fontScaleOptions, id: \.self) { option in
                Button("\(Int(option * 100))%") {
                    fontScale = option
                    themeManager.uiScale = option
                }
            }
        }
    }

    /// Minimum height for the Settings landing page so the brand+categories layout
    /// keeps its visual proportions inside the new ScrollView wrapper. tvOS screens
    /// are ≥ 720pt tall, so this safely fills the viewport without forcing scroll.
    var tvLandingMinHeight: CGFloat { 720 }

    // MARK: - Library Layout + Sleep Timer Rows (tvOS)

    /// Library landing layout ("By genre" browse vs "Show all" flat grid).
    /// Rendered inside Interface → Library on both platforms; the iOS
    /// equivalent lives in `iOSLibrarySection`.
    var tvLibraryLayoutRow: some View {
        let isFocused = focusedItem == .toggle("libraryLayout")
        let selected = LibraryBrowseLayout(rawValue: libraryBrowseLayout) ?? .browse
        return Button {
            showLibraryLayoutPicker = true
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                Text(loc.localized("settings.libraryLayout"))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
                Text(loc.localized(selected == .browse ? "settings.libraryLayout.browse" : "settings.libraryLayout.grid"))
                    .font(.system(size: CinemaScale.pt(17), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Image(systemName: "chevron.up.chevron.down")
                    .font(CinemaFont.label(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, animated: motionEffects, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle("libraryLayout"))
        .confirmationDialog(loc.localized("settings.libraryLayout"), isPresented: $showLibraryLayoutPicker) {
            ForEach(LibraryBrowseLayout.allCases) { option in
                Button(loc.localized(option == .browse ? "settings.libraryLayout.browse" : "settings.libraryLayout.grid")) {
                    libraryBrowseLayout = option.rawValue
                }
            }
        }
    }

    var tvSleepTimerRow: some View {
        let isFocused = focusedItem == .toggle("sleepTimer")
        let selected = SleepTimerOption(rawValue: sleepTimerMinutes) ?? .disabled
        return Button {
            showSleepTimerPicker = true
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: "moon.zzz")
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)
                Text(loc.localized("settings.sleepTimer"))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
                Text(loc.localized(selected.localizationKey))
                    .font(.system(size: CinemaScale.pt(17), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Image(systemName: "chevron.up.chevron.down")
                    .font(CinemaFont.label(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, animated: motionEffects, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle("sleepTimer"))
        .confirmationDialog(loc.localized("settings.sleepTimer"), isPresented: $showSleepTimerPicker) {
            ForEach(SleepTimerOption.allCases) { option in
                Button(loc.localized(option.localizationKey)) {
                    sleepTimerMinutes = option.rawValue
                }
            }
        }
    }

    func tvGlassToggle(icon: String, label: String, key: String, value: Binding<Bool>, subtitle: String? = nil) -> some View {
        let isFocused = focusedItem == .toggle(key)

        return Button {
            value.wrappedValue.toggle()
        } label: {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    Text(label)
                        .font(.system(size: CinemaScale.pt(20), weight: .medium))
                        .foregroundStyle(CinemaColor.onSurface)
                    if let subtitle {
                        Text(subtitle)
                            .font(CinemaFont.label(.medium))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, subtitle == nil ? 0 : CinemaSpacing.spacing2)

                Spacer()

                CinemaToggleIndicator(isOn: value.wrappedValue, accent: themeManager.accent, animated: motionEffects)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, animated: motionEffects, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle(key))
        // Collapse the row into one VoiceOver element announcing label + on/off
        // state + toggle semantics (the CinemaToggleIndicator is purely visual).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(loc.localized(value.wrappedValue ? "a11y.toggle.on" : "a11y.toggle.off"))
        .accessibilityHint(subtitle ?? "")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction {
            value.wrappedValue.toggle()
        }
    }

    // MARK: - tvOS Helpers

    func tvSectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: CinemaScale.pt(17), weight: .bold))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .tracking(1.5)
    }
}

// MARK: - tvOS Settings Focus Style

extension View {
    func tvSettingsFocusable(isFocused: Bool, accent: Color, animated: Bool = true, colorScheme: ColorScheme) -> some View {
        self
            // Prevent tvOS's focus-induced trait collection override from flipping Color.dynamic
            // tokens (texts, chips, icons) inside the button label to their light-mode values.
            .environment(\.colorScheme, colorScheme)
            .background(
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .fill(CinemaColor.surfaceContainerHigh)
                    .environment(\.colorScheme, colorScheme)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CinemaRadius.large)
                    .strokeBorder(
                        accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0),
                        lineWidth: CinemaTVFocus.strokeWidth
                    )
            )
            // Dark only: the row level's brightness lifts a dark surface, but
            // on the pale light-mode surface it washes toward white and LOWERS
            // the contrast with the label. The accent stroke carries focus in
            // both modes; this is the half that is mode-dependent.
            .brightness(isFocused && colorScheme == .dark ? CinemaTVFocus.rowBrightness : 0)
            .animation(animated ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
    }
}

// MARK: - tvOS Home Genre Rows Picker

/// Focusable genre chips for choosing which genres appear as rows on Home.
/// Standalone `View` so it owns its `@State` (fetched genres) and re-renders
/// from `@AppStorage` even though it's hosted in the state-machine settings
/// detail rendered from an extension method (where `@Observable` wouldn't).
/// Selection persists through `HomeGenrePreferences` (`home.selectedGenres`).
struct TVHomeGenrePickerView: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    /// Held only for reactivity — the source of truth is `HomeGenrePreferences`.
    @AppStorage(SettingsKey.homeSelectedGenres) private var selectionJSON: String = ""
    @State private var availableGenres: [String] = []
    @State private var didLoad = false

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("settings.homePage.genreRows.hint"))
                .font(.system(size: CinemaScale.pt(17), weight: .medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)

            if availableGenres.isEmpty {
                Text(loc.localized("settings.homePage.genreRows.empty"))
                    .font(.system(size: CinemaScale.pt(17), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.vertical, CinemaSpacing.spacing2)
            } else {
                selectAllChip
                FlowLayout(spacing: CinemaSpacing.spacing2) {
                    ForEach(availableGenres, id: \.self) { genre in
                        chip(genre)
                    }
                }
            }
        }
        .padding(.top, CinemaSpacing.spacing2)
        .task {
            // getGenres is cached client-side (300s); guard so the tvOS `.task`
            // re-firing on settings re-entry doesn't thrash @State.
            guard !didLoad else { return }
            didLoad = true
            await loadGenres()
        }
    }

    private var selection: Set<String> {
        let explicit = HomeGenrePreferences.decode(selectionJSON)
        if explicit.isEmpty && !HomeGenrePreferences.isConfigured() {
            return Set(availableGenres.prefix(HomeGenrePreferences.defaultRowCount))
        }
        return Set(explicit)
    }

    private var allSelected: Bool {
        !availableGenres.isEmpty && selection.count == availableGenres.count
    }

    /// Select-all / deselect-all toggle. Selecting all persists the full list;
    /// deselecting persists an explicit empty choice (zero genre rows).
    private var selectAllChip: some View {
        let scheme: ColorScheme = themeManager.darkModeEnabled ? .dark : .light
        return Button {
            HomeGenrePreferences.setSelectedGenres(allSelected ? [] : availableGenres)
        } label: {
            HStack(spacing: CinemaSpacing.spacing1) {
                Image(systemName: allSelected ? "xmark.circle" : "checkmark.circle")
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                Text(loc.localized(allSelected
                    ? "settings.homePage.genreRows.deselectAll"
                    : "settings.homePage.genreRows.selectAll"))
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
            }
            .foregroundStyle(CinemaColor.onSurface)
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing2)
            .environment(\.colorScheme, scheme)
            .background(
                Capsule()
                    .fill(CinemaColor.surfaceContainerHigh)
                    .environment(\.colorScheme, scheme)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
    }

    @ViewBuilder
    private func chip(_ genre: String) -> some View {
        let isSelected = selection.contains(genre)
        // A focused tvOS button flips its label's UITraitCollection to light
        // mode, which would invert every Color.dynamic token (near-black text
        // on a near-white capsule in dark mode). Re-inject the real scheme on
        // the label content AND the background fill — same mechanism as
        // `tvSettingsFocusable`. See CLAUDE.md trait caveat.
        let scheme: ColorScheme = themeManager.darkModeEnabled ? .dark : .light
        Button {
            toggle(genre)
        } label: {
            HStack(spacing: CinemaSpacing.spacing1) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: CinemaScale.pt(15), weight: .bold))
                }
                Text(genre)
                    .font(.system(size: CinemaScale.pt(20), weight: isSelected ? .bold : .medium))
            }
            .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurface)
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing2)
            .environment(\.colorScheme, scheme)
            .background(
                Capsule()
                    .fill(isSelected ? themeManager.accentContainer : CinemaColor.surfaceContainerHigh)
                    .environment(\.colorScheme, scheme)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
    }

    private func toggle(_ genre: String) {
        var next = selection
        if next.contains(genre) { next.remove(genre) } else { next.insert(genre) }
        // Persist in canonical (available) order so Home renders rows in the
        // same order the chips appear here.
        HomeGenrePreferences.setSelectedGenres(availableGenres.filter { next.contains($0) })
    }

    private func loadGenres() async {
        guard let userId = appState.currentUserId else { return }
        let genres = (try? await appState.apiClient.getGenres(
            userId: userId, includeItemTypes: [.movie, .series]
        )) ?? []
        availableGenres = genres.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

/// The landing pill's surface on tvOS — shared by the category pills and
/// « Noter JellyGlass » so the two can never drift apart. The `accentContainer`
/// fill IS the focus signal, so it carries no ring — but its motion and
/// elevation match the card level (`CinemaTVFocus`) rather than a bespoke 4 pt
/// border and a radius-40 shadow found nowhere else.
private struct TVLandingPillChrome: ViewModifier {
    let isFocused: Bool
    let accentContainer: Color
    let animated: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, CinemaSpacing.spacing5)
            .padding(.vertical, CinemaSpacing.spacing4)
            .background(
                RoundedRectangle(cornerRadius: CinemaRadius.full)
                    .fill(isFocused ? accentContainer : .clear)
            )
            .shadow(
                color: accentContainer.opacity(isFocused ? CinemaTVFocus.haloOpacity : 0),
                radius: CinemaTVFocus.haloRadius,
                x: 0, y: 8
            )
            .shadow(
                color: Color.black.opacity(isFocused ? CinemaTVFocus.ambientOpacity : 0),
                radius: CinemaTVFocus.ambientRadius,
                x: 0, y: 16
            )
            .scaleEffect(isFocused ? CinemaTVFocus.cardScale : 1.0)
            .animation(animated ? .easeOut(duration: CinemaTVFocus.cardDuration) : nil, value: isFocused)
    }
}

#endif
