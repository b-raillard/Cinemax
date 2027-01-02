import SwiftUI
import CinemaxKit
import JellyfinAPI

// MARK: - tvOS Layout

#if os(tvOS)
/// What the left half follows of the page's scroll view.
private struct TVSettingsScrollMetrics: Equatable {
    var offset: CGFloat
    var visibleHeight: CGFloat
}

/// Which page is on screen: a new one speaks for itself on the left and starts
/// at its top.
private struct TVSettingsPageKey: Equatable {
    var category: SettingsCategory?
    var sub: InterfaceSubcategory?
    var about: Bool
    var appIcon: Bool
}

extension SettingsScreen {

    /// Style C (2026-12-29): what the focused row does on the left, the rows on
    /// the right (`SettingsTVFrame`). The landing, the categories and the
    /// Interface sub-pages live in that frame. « Votre niveau », « Demandes »,
    /// the Live TV sources and « Icône de l'app » keep the whole width under a
    /// « ‹ » row: they are lists, forms or a gallery with a layout of their own.
    var tvOSLayout: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id("settings.top")

                // Every back step is registered on `TVBackCoordinator`, never a
                // local `.onExitCommand`: `MainTabView` carries one on the
                // `TabView`, and on tvOS the ANCESTOR wins.
                Group {
                    if showsAppIconPage {
                        tvAppIconPage
                            .tvBackAction { closeAppIconPage() }
                    } else if let sub = selectedInterfaceSub {
                        tvInterfaceSubPage(sub)
                            .tvBackAction { closeInterfaceSub() }
                    } else if let category = selectedCategory {
                        tvCategoryPage(category)
                            .tvBackAction { closeCategory() }
                    } else if settingsNav.showsAboutPage {
                        tvAboutPage
                            .tvBackAction { closeAboutPage() }
                    } else {
                        tvLandingPage
                            .watchesServer()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 720, maxHeight: .infinity, alignment: .top)
            }
            .scrollClipDisabled()
            .tvReportsPageScroll()
            // Into the guide, which the left half alone reads: a scroll never
            // redraws the page.
            .onScrollGeometryChange(for: TVSettingsScrollMetrics.self) { geometry in
                TVSettingsScrollMetrics(
                    offset: max(0, (geometry.contentOffset.y + geometry.contentInsets.top).rounded()),
                    visibleHeight: (geometry.containerSize.height - geometry.contentInsets.top
                                    - geometry.contentInsets.bottom).rounded()
                )
            } action: { _, metrics in
                tvGuide.scrolled(to: metrics.offset, visibleHeight: metrics.visibleHeight)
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
                if newValue == nil {
                    selectedInterfaceSub = nil
                    showsAppIconPage = false
                    settingsNav.requestsUserId = nil
                    settingsNav.requestsPage = nil
                }
            }
            .onChange(of: TVSettingsPageKey(category: selectedCategory, sub: selectedInterfaceSub,
                                            about: settingsNav.showsAboutPage, appIcon: showsAppIconPage)) { _, _ in
                tvGuide.clear()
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
        .environment(tvGuide)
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
                // The accent bloom, behind the explanation.
                Circle()
                    .fill(themeManager.accent.opacity(0.3))
                    .frame(width: CinemaBloom.settingsSize, height: CinemaBloom.settingsSize)
                    .blur(radius: CinemaBloom.settingsBlur)
                    .offset(x: -SettingsTVMetrics.explanationWidth * 0.7)
            }
        }
        .onChange(of: focusedItem) { _, row in settingsNav.rowDidFocus(row) }
        .onAppear { moveFocus(to: settingsNav.rowOwedFocus) }
        .onChange(of: settingsNav.accountSwitchesClosed) { _, _ in moveFocus(to: settingsNav.rowOwedFocus) }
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

    // MARK: Opening and closing a page

    /// Opening names the row that takes the focus, the page's first: tvOS
    /// picked the one at the height of the row just pressed, in the middle of
    /// the page. Next turn, once the page is drawn.
    private func openCategory(_ category: SettingsCategory) {
        selectedCategory = category
        moveFocus(to: tvFirstRow(of: category))
    }

    private func openInterfaceSub(_ sub: InterfaceSubcategory) {
        // The menu editor owns its focus: it takes this as it appears.
        tvGuide.startsOnFirstRow = sub == .menu
        selectedInterfaceSub = sub
        moveFocus(to: tvFirstRow(of: sub))
    }

    private func openAboutPage() {
        settingsNav.showsAboutPage = true
        moveFocus(to: rateAppURL == nil ? .toggle("licenses") : .rateApp)
    }

    /// Each closes the page AND gives the focus back to the row that opened
    /// it (`SettingsReturnFocus`). In these, never in an `onChange` of the
    /// page: a page also closes by itself (another account, a route
    /// elsewhere), and that must not move the focus.
    func closeCategory() {
        let closed = selectedCategory
        selectedCategory = nil
        moveFocus(to: closed.map(SettingsReturnFocus.row(closing:)))
    }

    func closeInterfaceSub() {
        let closed = selectedInterfaceSub
        selectedInterfaceSub = nil
        moveFocus(to: closed.map(SettingsReturnFocus.row(closing:)))
    }

    func closeAppIconPage() {
        showsAppIconPage = false
        moveFocus(to: SettingsReturnFocus.appIconRow)
    }

    private func closeAboutPage() {
        settingsNav.showsAboutPage = false
        moveFocus(to: .about)
    }

    private func moveFocus(to row: SettingsFocus?) {
        guard let row else { return }
        Task { @MainActor in focusedItem = row }
    }

    /// `nil` for a full page: its « ‹ » row is the first focusable.
    private func tvFirstRow(of category: SettingsCategory) -> SettingsFocus? {
        switch category {
        case .appearance: .toggle("theme")
        case .interface: InterfaceSubcategory.allCases.first.map { .interfaceSub($0.rawValue) }
        case .playback: playbackToggleRows.first.map { .toggle($0.id) }
        case .liveTV: .toggle(liveTv.isAvailable ? "liveTvFavourites" : Self.liveTvSourcesRowID)
        case .account: displayUsers.first?.id.map { .profile($0) }
        case .server: .refreshConnection
        case .debug: debugToggleRows.first.map { .toggle($0.id) }
        case .pro, .requests, .administration: nil
        }
    }

    private func tvFirstRow(of sub: InterfaceSubcategory) -> SettingsFocus? {
        switch sub {
        case .menu: nil
        case .homePage: homePageToggleRows.first.map { .toggle($0.id) }
        case .library: .toggle("libraryLayout")
        case .detailPage: detailPageToggleRows.first.map { .toggle($0.id) }
        }
    }

    // MARK: - The frame

    private func tvFrame<Rows: View>(_ page: SettingsTVNote, showsTitle: Bool = true,
                                     @ViewBuilder rows: () -> Rows) -> some View {
        HStack(alignment: .top, spacing: 0) {
            SettingsTVExplanation(page: page, pageColor: page.color ?? SettingsTVPalette.neutral)
            Spacer(minLength: CinemaSpacing.spacing6)
            VStack(alignment: .leading, spacing: SettingsTVMetrics.rowSpacing) {
                if showsTitle {
                    Text(page.title)
                        .font(.system(size: CinemaScale.pt(24), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.leading, SettingsTVMetrics.rowPadding)
                        .padding(.bottom, CinemaSpacing.spacing1)
                        .accessibilityAddTraits(.isHeader)
                }
                rows()
            }
            .frame(width: SettingsTVMetrics.listWidth)
            .padding(.top, CinemaSpacing.spacing3)
            // Nine rows fit under the bar without scrolling.
            .padding(.bottom, CinemaSpacing.spacing1)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        // Deliberately NOT a `.focusSection()`: nothing on the left takes focus.
    }

    private func tvNote(_ category: SettingsCategory) -> SettingsTVNote {
        SettingsTVNote(icon: category.icon, title: category.shortName(loc) ?? category.localizedName(loc),
                       text: loc.localized(SettingsHelp.key(category)), color: SettingsTVPalette.color(category))
    }

    private var tvAboutNote: SettingsTVNote {
        SettingsTVNote(icon: "info.circle", title: loc.localized("settings.about"),
                       text: SettingsHelp.text("about", loc), color: SettingsTVPalette.neutral)
    }

    // MARK: - Landing

    private var tvLandingPage: some View {
        tvFrame(tvNote(.appearance), showsTitle: false) {
            ForEach(tvLandingCategories) { category in
                tvCategoryButton(category)
            }
            // The door to « Votre niveau », once the Pro is on sale.
            if headerTierLook != nil { tvCategoryButton(.pro) }
            tvAboutButton
        }
        // `canOpenURL` is an IPC: re-resolved each time the landing appears,
        // never per render.
        .onAppear { rateAppURL = AppUpdateChecker.rateAppURL() }
    }

    /// The landing's categories, top to bottom — the Administration
    /// category is iOS-only. `isAdmin: false` is safe for it because the
    /// filter short-circuits on `isTVOS: true` regardless of the admin flag.
    /// « Demandes » is the deliberate exception: it reads the REAL admin flag
    /// (`showsRequestsCategory`), its admin rows living inside the page.
    private var tvLandingCategories: [SettingsCategory] {
        SettingsCategory.visibleCases(isAdmin: false, isTVOS: true, showsDebug: showsDebugCategory,
                                      showsRequests: showsRequestsCategory, showsLiveTV: showsLiveTVCategory)
    }

    private func tvCategoryButton(_ category: SettingsCategory) -> some View {
        // A Pro category (Demandes) a free user still sees, badged: the press
        // opens the Pro sheet instead of the page, as on iOS.
        let isLocked = category.proFeature.map { proAccess?.allows($0) == false } ?? false
        let note = tvNote(category)

        return Button {
            if let feature = category.proFeature, proAccess?.admit(feature) == false { return }
            openCategory(category)
        } label: {
            SettingsTVRow(icon: category.icon, label: note.title, help: note.text, square: note.color) {
                if isLocked { ProBadge() } else { tvCategoryState(category) }
            }
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: .category(category.rawValue))
        .accessibilityLabel(category.localizedName(loc))
        .accessibilityValue(tvSpokenState(category, isLocked: isLocked))
        .accessibilityHint(isLocked ? loc.localized("pro.locked.hint") : note.text)
    }

    @ViewBuilder
    private func tvCategoryState(_ category: SettingsCategory) -> some View {
        switch category {
        case .pro: SettingsTVValueText(headerTierLook?.tier.name(loc) ?? "")
        case .appearance: SettingsTVValueText(category.shortSubtitle(loc, themeManager: themeManager) ?? "")
        case .liveTV: SettingsTVValueText(loc.localized("settings.liveTv.beta"))
        case .account: SettingsTVValueText(username)
        case .requests:
            if let pending = pendingBadgeLabel { SettingsCountBadge(label: pending) }
        case .server: tvServerState
        default: EmptyView()
        }
    }

    private func tvSpokenState(_ category: SettingsCategory, isLocked: Bool) -> String {
        if isLocked { return loc.localized("pro.badge") }
        return switch category {
        case .pro: headerTierLook?.tier.name(loc) ?? ""
        case .appearance: category.shortSubtitle(loc, themeManager: themeManager) ?? ""
        case .account: username
        case .requests: pendingBadgeValue
        case .server: loc.localized(network.serverPresence.titleKey)
        default: ""
        }
    }

    /// « ● En ligne » / « ● Absent » / « ● Hors ligne » (`ServerPresence`).
    private var tvServerState: some View {
        HStack(spacing: CinemaSpacing.spacing2) {
            Circle()
                .fill(network.serverPresence.color)
                .frame(width: 12, height: 12)
            SettingsTVValueText(loc.localized(network.serverPresence.titleKey))
        }
    }

    // MARK: - « À propos »

    /// The app and this device: the landing's last row. Not a
    /// `SettingsCategory`: iOS lists these rows on its landing.
    private var tvAboutButton: some View {
        Button { openAboutPage() } label: {
            SettingsTVRow(icon: tvAboutNote.icon, label: tvAboutNote.title, help: tvAboutNote.text,
                          square: SettingsTVPalette.neutral) {
                SettingsTVValueText(appVersion)
            }
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: .about)
        .accessibilityHint(tvAboutNote.text)
    }

    private var tvAboutPage: some View {
        tvFrame(tvAboutNote) {
            // Absent while `rateAppURL` is `nil`: see `AppUpdateChecker.rateAppURL`.
            if let url = rateAppURL {
                tvActionRow(focus: .rateApp, icon: "star", label: loc.localized("settings.rateApp"),
                            help: loc.localized("settings.rateApp.subtitle"), chevron: "arrow.up.forward") {
                    UIApplication.shared.open(url)
                }
            }
            tvActionRow(id: "licenses", icon: "doc.text", label: loc.localized("settings.licenses"),
                        help: SettingsHelp.text("licenses", loc), chevron: "chevron.right") {
                showLicenses = true
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                tvFact(loc.localized("settings.deviceName"), deviceName)
                tvFact(loc.localized("settings.network"), networkName)
                Text(loc.localized("settings.version", appVersion))
                    .font(.system(size: CinemaScale.pt(18), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            .padding(.horizontal, SettingsTVMetrics.rowPadding)
            .padding(.top, CinemaSpacing.spacing4)
        }
        // A remount (the bar rebuilt) lands here without the landing.
        .onAppear { rateAppURL = AppUpdateChecker.rateAppURL() }
    }

    /// Read-only, no focus: a press on it would do nothing.
    private func tvFact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing4) {
            Text(name)
                .font(.system(size: CinemaScale.pt(18), weight: .medium))
                .foregroundStyle(CinemaColor.onSurface)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - A category's page

    /// A real container, not a `Group`: `.tvBackAction` on it must register
    /// ONCE, before the Live TV sources' own (« TV en direct » moves between
    /// the frame and a full page while it is open).
    private func tvCategoryPage(_ category: SettingsCategory) -> some View {
        VStack(spacing: 0) {
            switch category {
            case .pro, .requests:
                tvFullPage(category)
            case .liveTV where canManageLiveTv && settingsNav.liveTvSourcesPage != nil:
                tvFullPage(category)
            default:
                tvFrame(tvNote(category)) { tvRows(of: category) }
            }
        }
        // Back from the sources (Menu or the « ‹ TV en direct » row): focus
        // returns to the door once the rows are drawn again. Only while the
        // category is on screen: a page closed with the category (or by a
        // route elsewhere) has no door to return to.
        .onChange(of: settingsNav.liveTvSourcesPage) { closed, now in
            guard now == nil, closed != nil, selectedCategory == .liveTV else { return }
            moveFocus(to: .toggle(Self.liveTvSourcesRowID))
        }
    }

    @ViewBuilder
    private func tvRows(of category: SettingsCategory) -> some View {
        switch category {
        case .appearance: tvAppearanceRows
        case .interface: tvInterfaceRows
        case .playback: tvPlaybackRows
        case .liveTV: tvLiveTvRows
        case .account: tvAccountRows
        case .server: tvServerRows
        case .debug: tvDebugRows
        // `.administration` is never listed on tvOS; the others are full pages.
        case .pro, .requests, .administration: EmptyView()
        }
    }

    /// The whole width, under a « ‹ » row that goes back one level like Menu.
    private func tvFullPage(_ category: SettingsCategory) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                tvBackRow(category)
                switch category {
                case .pro:
                    ProScreen()
                case .requests:
                    RequestsSettingsScreen()
                case .liveTV:
                    tvLiveTvSources
                default:
                    EmptyView()
                }
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)
            .padding(.vertical, CinemaSpacing.spacing8)
        }
    }

    private func tvBackRow(_ category: SettingsCategory) -> some View {
        let backFocused = focusedItem == .back
        return Button {
            // Demandes → a user's page, then a page: closed first,
            // newest first.
            if category == .requests, settingsNav.requestsUserId != nil {
                settingsNav.requestsUserId = nil
            } else if category == .requests, settingsNav.requestsPage != nil {
                settingsNav.requestsPage = nil
            } else if category == .liveTV, settingsNav.liveTvSourcesPage != nil {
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
        .settingsTVRowButton()
        .focused($focusedItem, equals: .back)
        .environment(\.colorScheme, category == .pro || themeManager.colorScheme != .light ? .dark : .light)
    }

    // MARK: Apparence

    @ViewBuilder
    private var tvAppearanceRows: some View {
        SettingsTVChoiceRow(
            icon: themeManager.colorScheme == .dark ? "moon" : "sun.max",
            label: loc.localized("settings.theme"),
            help: SettingsHelp.text("theme", loc),
            options: [
                .init(id: true, label: loc.localized("settings.darkMode.short")),
                .init(id: false, label: loc.localized("settings.lightMode.short"))
            ],
            selected: themeManager.colorScheme == .dark
        ) { themeManager.darkModeEnabled = $0 }
            .focused($focusedItem, equals: .toggle("theme"))

        tvAccentColorPicker

        tvAppIconPicker

        tvLanguagePicker

        // The row keeps the app's own preference; when the system's Reduce
        // Motion is on it wins anyway, and the explanation says so —
        // otherwise a switch reading "on" over a still screen looks broken.
        tvToggleRow(
            .init(id: "motion", icon: "sparkles", label: loc.localized("settings.motionEffects"),
                  value: $motionEffectsSetting),
            help: systemReduceMotion ? loc.localized("settings.motionEffects.systemOverride") : nil
        )

        tvSeasonalPicker

        tvToggleRow(.init(
            id: "seasonalAmbiance", icon: "sparkles", label: loc.localized("settings.seasonal.ambiance"),
            value: Binding(get: { seasonal.ambianceEnabled }, set: { seasonal.setAmbianceEnabled($0) })
        ))

        tvToggleRow(.init(
            id: "seasonalRow", icon: "rectangle.stack", label: loc.localized("settings.seasonal.row"),
            value: Binding(get: { seasonal.rowEnabled }, set: { seasonal.setRowEnabled($0) })
        ))

        // Below the season's switches, space always kept: appearing over
        // the focused switch shifted it (same fix as iOS).
        let noteTheme = seasonal.activeTheme ?? SeasonalThemeCatalogue.all.first
        Text(loc.localized("settings.seasonal.accentNote", noteTheme.map { loc.localized($0.nameKey) } ?? ""))
            .font(CinemaFont.label(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .padding(.horizontal, SettingsTVMetrics.rowPadding)
            .opacity(seasonal.activeTheme == nil ? 0 : 1)
            .accessibilityHidden(seasonal.activeTheme == nil)

        tvFontSizeRow
    }

    private var tvFontSizeRow: some View {
        tvActionRow(id: "fontSize", icon: "textformat.size", label: loc.localized("settings.fontSize"),
                    help: SettingsHelp.text("fontSize", loc),
                    value: "\(Int((fontScale * 100).rounded()))%", chevron: "chevron.up.chevron.down") {
            showFontSizePicker = true
        }
        .confirmationDialog(loc.localized("settings.fontSize"), isPresented: $showFontSizePicker) {
            ForEach(fontScaleOptions, id: \.self) { option in
                Button("\(Int((option * 100).rounded()))%") {
                    fontScale = option
                    themeManager.uiScale = option
                }
            }
        }
    }

    // MARK: Interface

    @ViewBuilder
    private var tvInterfaceRows: some View {
        ForEach(InterfaceSubcategory.allCases) { sub in
            tvActionRow(focus: .interfaceSub(sub.rawValue), icon: sub.icon, label: sub.localizedName(loc),
                        help: loc.localized(SettingsHelp.key(sub)), chevron: "chevron.right") {
                openInterfaceSub(sub)
            }
        }
    }

    private func tvInterfaceSubPage(_ sub: InterfaceSubcategory) -> some View {
        tvFrame(SettingsTVNote(icon: sub.icon, title: sub.localizedName(loc), text: loc.localized(SettingsHelp.key(sub)),
                               color: SettingsTVPalette.color(.interface))) {
            switch sub {
            case .menu:
                MenuSettingsScreen()
            case .homePage:
                let source = UpcomingSource.of(seerr, proAccess: proAccess)
                let offersScope = UpcomingScope.isOffered(rowIsOn: showUpcoming, source: source)
                ForEach(homePageToggleRows) { row in
                    // Whose episodes, dated by whom, as things stand now.
                    tvToggleRow(row, help: row.id == "homeUpcoming"
                        ? loc.localized(source.helpKey(scope: UpcomingScope(stored: upcomingScope))) : nil)
                    if row.id == "homeUpcoming", offersScope { tvUpcomingScopeRow }
                }
                // Seerr signed out behind the page: the row leaves, the focus
                // goes back to its switch.
                .onChange(of: offersScope) { _, offered in
                    if !offered, focusedItem == .toggle(Self.upcomingScopeRowID) { focusedItem = .toggle("homeUpcoming") }
                }
                if showGenreRows { TVHomeGenrePickerView() }
            case .library:
                tvLibraryLayoutRow
                tvToggleRow(.init(id: "dimUnfocusedPosters", icon: "viewfinder",
                                  label: loc.localized("settings.dimUnfocusedPosters"), value: $dimUnfocusedPosters))
            case .detailPage:
                tvToggleRows(detailPageToggleRows)
            }
        }
    }

    private static let upcomingScopeRowID = "homeUpcomingScope"

    /// Which series « Prochainement » announces; on iOS, `UpcomingRowDetails`.
    private var tvUpcomingScopeRow: some View {
        SettingsTVChoiceRow(
            icon: UpcomingScope.icon, label: loc.localized("settings.homePage.upcomingScope"),
            help: SettingsHelp.text("homeUpcomingScope", loc),
            options: UpcomingScope.allCases.map { .init(id: $0, label: loc.localized($0.labelKey)) },
            selected: UpcomingScope(stored: upcomingScope)
        ) { upcomingScope = $0.rawValue }
            .focused($focusedItem, equals: .toggle(Self.upcomingScopeRowID))
    }

    /// Library landing layout ("By genre" browse vs "Show all" flat grid); the
    /// iOS equivalent lives in `iOSLibrarySection`.
    private var tvLibraryLayoutRow: some View {
        SettingsTVChoiceRow(
            icon: "square.grid.2x2", label: loc.localized("settings.libraryLayout"),
            help: SettingsHelp.text("libraryLayout", loc),
            options: LibraryBrowseLayout.allCases.map {
                .init(id: $0, label: loc.localized($0 == .browse ? "settings.libraryLayout.browse" : "settings.libraryLayout.grid"))
            },
            selected: LibraryBrowseLayout(rawValue: libraryBrowseLayout) ?? .browse
        ) { libraryBrowseLayout = $0.rawValue }
            .focused($focusedItem, equals: .toggle("libraryLayout"))
    }

    // MARK: Lecture

    @ViewBuilder
    private var tvPlaybackRows: some View {
        tvToggleRows(playbackToggleRows)
        tvActionRow(id: "sleepTimer", icon: "moon.zzz", label: loc.localized("settings.sleepTimer"),
                    help: SettingsHelp.text("sleepTimer", loc),
                    value: loc.localized((SleepTimerOption(rawValue: sleepTimerMinutes) ?? .disabled).localizationKey),
                    chevron: "chevron.up.chevron.down") {
            showSleepTimerPicker = true
        }
        .confirmationDialog(loc.localized("settings.sleepTimer"), isPresented: $showSleepTimerPicker) {
            ForEach(SleepTimerOption.allCases) { option in
                Button(loc.localized(option.localizationKey)) { sleepTimerMinutes = option.rawValue }
            }
        }
        PlaybackLanguageSection()
            .padding(.top, CinemaSpacing.spacing4)
    }

    // MARK: TV en direct

    /// « Chaînes favorites » (a full-screen cover, `LiveTvFavouritesCover`)
    /// while Live TV is available, then — for a manager — the door to the
    /// sources, drawn IN PLACE of the rows (`tvLiveTvSources`).
    @ViewBuilder
    private var tvLiveTvRows: some View {
        if liveTv.isAvailable {
            tvActionRow(id: "liveTvFavourites", icon: "star", label: loc.localized("settings.liveTv.favourites"),
                        help: SettingsHelp.text("liveTvFavourites", loc), chevron: "chevron.right") {
                showLiveTvFavourites = true
            }
        }
        if LiveTvSettingsVisibility.showsSourcesDoor(canManage: canManageLiveTv) {
            // No `ProFeatureAccess`, no badge: the sources are not a
            // Pro feature (Conflict C3).
            tvActionRow(id: Self.liveTvSourcesRowID, icon: "antenna.radiowaves.left.and.right",
                        label: loc.localized("settings.liveTv.sources"),
                        help: SettingsHelp.text("liveTvSources", loc), chevron: "chevron.right") {
                settingsNav.liveTvSourcesPage = .list
            }
        }
    }

    /// `LiveTvSourcesTVPage`, its list then its form (Demandes' pattern).
    /// Menu walks back through `.tvBackAction` only — form → list → the
    /// category's rows — reading the level at the press (the closure is
    /// captured once, at appear). Gated on `canManageLiveTv` too, so a stale
    /// page never stays on screen (or registered) for an account that cannot
    /// manage.
    @ViewBuilder
    private var tvLiveTvSources: some View {
        if canManageLiveTv, let page = settingsNav.liveTvSourcesPage {
            LiveTvSourcesTVPage(page: page)
                // The page — its view model, its list — belongs to ONE
                // account: a new account is a new page.
                .id(appState.activeAccountKey)
                .tvBackAction { [settingsNav] in
                    settingsNav.liveTvSourcesBack()
                }
        }
    }

    static let liveTvSourcesRowID = "liveTvSources"

    // MARK: Compte

    @ViewBuilder
    private var tvAccountRows: some View {
        tvProfileSection
            .padding(.bottom, CinemaSpacing.spacing2)
        tvActionRow(id: "profile", icon: "person.crop.circle", label: loc.localized("profile.title"),
                    help: SettingsHelp.text("profile", loc), chevron: "chevron.right") { showProfile = true }
        tvActionRow(id: "favorites", icon: "heart", label: loc.localized("home.favorites"),
                    help: SettingsHelp.text("favorites", loc), chevron: "chevron.right") { showFavoritesScreen = true }
        tvActionRow(id: "watchedHistory", icon: "clock.arrow.circlepath", label: loc.localized("settings.watchedHistory"),
                    help: SettingsHelp.text("watchedHistory", loc), chevron: "chevron.right") { showWatchedHistory = true }
        tvActionRow(id: "privacySecurity", icon: "lock.shield", label: loc.localized("settings.privacySecurity"),
                    help: SettingsHelp.text("privacySecurity", loc), chevron: "chevron.right") { showPrivacySecurity = true }
        if quickConnectEnabled {
            tvActionRow(id: "quickConnect", icon: "qrcode.viewfinder", label: loc.localized("settings.quickConnect"),
                        help: SettingsHelp.text("quickConnect", loc), chevron: "chevron.right") {
                showQuickConnectAuthorize = true
            }
        }
        tvActionRow(id: "logout", icon: "rectangle.portrait.and.arrow.right", label: loc.localized("action.logOut"),
                    help: SettingsHelp.text("logout", loc), tint: CinemaColor.error) { showLogOutAlert = true }
    }

    // MARK: Serveur

    @ViewBuilder
    private var tvServerRows: some View {
        // Which server, and the road being dialled. Read-only, no focus.
        HStack(spacing: CinemaSpacing.spacing4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(serverName)
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                Text(serverAddress)
                    .font(.system(size: CinemaScale.pt(15), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .lineLimit(1)
                    .truncationMode(.middle)
                // « Local · 192.168.1.10:8920 » / « Internet ».
                ServerRouteLine(font: .system(size: CinemaScale.pt(15), weight: .regular))
            }
            Spacer(minLength: 0)
            tvServerState
        }
        .padding(.horizontal, SettingsTVMetrics.rowPadding)
        .padding(.bottom, CinemaSpacing.spacing2)
        .accessibilityElement(children: .combine)
        .watchesServer()

        tvActionRow(focus: .refreshConnection, icon: "arrow.clockwise", label: loc.localized("settings.refreshConnection"),
                    help: SettingsHelp.text("refreshConnection", loc)) {
            Task { await appState.restoreSession() }
        }
        tvActionRow(id: "refreshCatalogue", icon: "arrow.triangle.2.circlepath",
                    label: loc.localized("settings.refreshCatalogue"),
                    help: loc.localized("settings.refreshCatalogue.subtitle"), action: refreshCatalogue)
        tvActionRow(id: "servers", icon: "server.rack", label: loc.localized("settings.servers"),
                    help: SettingsHelp.text("servers", loc), chevron: "chevron.right") { showServers = true }
        tvActionRow(id: "discover", icon: "sparkles", label: loc.localized("settings.discoverApp"),
                    help: SettingsHelp.text("discover", loc), chevron: "chevron.right") { showOnboarding = true }
        tvActionRow(id: "whatsNew", icon: "wand.and.stars", label: loc.localized("settings.whatsNew"),
                    help: SettingsHelp.text("whatsNew", loc), chevron: "chevron.right") { showWhatsNew = true }
    }

    // MARK: Debug

    /// Page Debug (dernière catégorie), outils QA. Visible hors App Store —
    /// voir `SettingsCategory.showsDebug` et `Settings/CLAUDE.md`. The states
    /// are sentences: they are on the left, with the row's name.
    @ViewBuilder
    private var tvDebugRows: some View {
        tvToggleRows(debugToggleRows)
        // Read-only: pressing it only re-reads the stores (local + the
        // iCloud mirror) — a focusable row is the only kind tvOS can reach.
        tvActionRow(id: "entitlement", icon: "crown", label: loc.localized("settings.debug.entitlement"),
                    help: entitlementStatusText(entitlements.state, loc: loc)) { entitlements.refresh() }
        #if DEBUG
        // Custom Binding: the write goes through the store's mutator,
        // never a property setter (`@Observable` RULE).
        tvToggleRow(.init(
            id: "debugSimulatePro", icon: "crown.fill", label: loc.localized("settings.debug.simulatePro"),
            value: Binding(get: { entitlements.debugOverride }, set: { entitlements.setDebugOverride($0) })
        ))
        #endif
        // DEBUG: cycles the override; Release: asks the App Store again.
        tvActionRow(id: "earlyAdopter", icon: "star.circle", label: loc.localized("settings.debug.earlyAdopter"),
                    help: [earlyAdopterStatusText(earlyAdopter, loc: loc), earlyAdopterFactsText(earlyAdopter, loc: loc)]
                        .compactMap { $0 }.joined(separator: "\n")) { earlyAdopterRowAction(earlyAdopter) }
        #if DEBUG || PRO_PREVIEW
        // Free / Pro / founder, forced — cycles on each press.
        tvActionRow(id: "proTier", icon: "person.2.badge.key", label: loc.localized("settings.debug.proTier"),
                    help: proTierText(entitlements, earlyAdopter: earlyAdopter, loc: loc)) {
            entitlements.setProTierOverride(entitlements.proTierOverride.next)
        }
        #endif
        // Never `.disabled`, which would throw the focus off the row: a press
        // does nothing while it cannot, and the left says why.
        if let upcoming {
            let scope = UpcomingScope(stored: upcomingScope)
            let status = upcoming.status(seerr, proAccess: proAccess, rowIsOn: showUpcoming, scope: scope)
            tvActionRow(id: "upcomingRefresh", icon: UpcomingRefreshStatus.icon, label: loc.localized("settings.debug.upcoming"),
                        help: status.text(loc)) {
                guard status.canRefresh else { return }
                upcoming.forceRefresh(seerr: seerr, appState: appState, proAccess: proAccess, network: network, scope: scope)
            }
            .onAppear { upcoming.restoreAnswers(seerr, proAccess: proAccess) }
        }
        // tvOS has no share sheet and no MetricKit (every MetricKit class
        // is `API_UNAVAILABLE(tvos)`), so the export is iOS-only. The row
        // stays so the limitation is stated rather than silently absent;
        // pressing it repeats the explanation instead of doing nothing.
        tvActionRow(id: "diagnostics", icon: "doc.text.magnifyingglass",
                    label: loc.localized("settings.debug.exportDiagnostics"),
                    help: loc.localized("settings.debug.exportDiagnostics.tvUnavailable")) {
            toasts.info(
                loc.localized("settings.debug.exportDiagnostics"),
                message: loc.localized("settings.debug.exportDiagnostics.tvUnavailable")
            )
        }
    }

    // MARK: - Switches

    /// `row.tint` (the iOS orange of the Debug symbols) is ignored here.
    private func tvToggleRows(_ rows: [SettingsToggleRow]) -> some View {
        ForEach(rows) { tvToggleRow($0) }
    }

    private func tvToggleRow(_ row: SettingsToggleRow, help: String? = nil) -> some View {
        SettingsTVToggleRow(icon: row.icon, label: row.label,
                            help: help ?? loc.localized(SettingsHelp.key(toggle: row.id)), isOn: row.value.wrappedValue) {
            row.value.wrappedValue.toggle()
        }
        .focused($focusedItem, equals: .toggle(row.id))
    }

    // MARK: - The server's accounts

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
        let scheme: ColorScheme = themeManager.colorScheme != .light ? .dark : .light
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
            .settingsTVNote(.init(icon: "square.grid.2x2", title: loc.localized("settings.homePage.genreRows"),
                                  text: SettingsHelp.text("genres", loc)))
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
        let scheme: ColorScheme = themeManager.colorScheme != .light ? .dark : .light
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
            .settingsTVNote(.init(icon: "square.grid.2x2", title: loc.localized("settings.homePage.genreRows"),
                                  text: SettingsHelp.text("genres", loc)))
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent, ringOutside: isSelected))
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

#endif
