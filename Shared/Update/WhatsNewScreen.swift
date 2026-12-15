import SwiftUI

/// « Quoi de neuf » — one page per new feature, shown once on the first launch
/// of a version and replayable from Réglages.
///
/// **Deliberately the same pager as `OnboardingScreen`, not a second one**: one
/// switched page plus explicit controls on both platforms, with the iOS swipe
/// added on top as a convenience. `PageTabViewStyle` does not exist on tvOS and
/// a swipe is not an input there, so a `TabView` pager could never serve both —
/// and the app already answered this question once. Which pages appear is
/// `WhatsNewPolicy`'s business, locked by its own tests; this file renders.
///
/// **iOS presents it as a sheet, tvOS as a full-screen cover**
/// (`whatsNewPresentation`): on a phone a full-screen page read as a place the
/// user had been sent to rather than a note they can close, so iOS carries the
/// same top-trailing close button as the app's other sheets — which is also why
/// « Passer » is tvOS-only (two controls doing the same thing, one of them in
/// the footer's already-tight row). A tvOS `.sheet` renders cramped, and Menu is
/// its close.
struct WhatsNewScreen: View {
    /// The pages as they were when the reel opened. FROZEN on purpose: the
    /// language offer resolves against the app's language, so the Réglages
    /// replay — which recomputes its pages on every render — would drop the
    /// page from under the user the moment they accept it.
    @State private var pages: [WhatsNewPage]
    /// Called by the close button / « Passer » and by the last page's CTA. The
    /// host owns what that means: stamping the installed version at launch,
    /// dismissing on a replay.
    let onFinish: () -> Void
    /// The last page may invite to rate the app (tvOS « Noter JellyGlass »):
    /// the install's reel and the Réglages replay; never a profile's short
    /// reel of menu offers (`WhatsNewAccountOffers.Decision.offersRating`).
    let offersRating: Bool

    init(pages: [WhatsNewPage], offersRating: Bool = true, onFinish: @escaping () -> Void) {
        _pages = State(initialValue: pages)
        self.offersRating = offersRating
        self.onFinish = onFinish
    }

    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.motionEffectsEnabled) private var motionEffects
    @Environment(SeasonalThemeController.self) private var seasonal
    @Environment(ToastCenter.self) private var toasts
    /// The menu the two menu offers act on (`WhatsNewOffer.libraryHub` /
    /// `.liveTvTab`). OPTIONAL: a host that forgets to inject it costs those
    /// offers — their pages read as plain pages — never a crash.
    @Environment(MenuConfigStore.self) private var menu: MenuConfigStore?

    /// The page on screen, held by its id: the shown pages can change under
    /// the user (`shownPages`). `index` is its last known position, the
    /// fallback when it leaves (`WhatsNewPager`).
    @State private var currentID: String?
    @State private var index = 0
    /// A page with a Duo variant speaks to an iPhone Duo's owner (`detectsIPhoneDuo`).
    @State private var isDuo = false
    @FocusState private var focusedControl: Control?
    #if os(iOS)
    /// Height of the scrolling page area, so a short page can be centred in it
    /// while a long one (large Dynamic Type) still scrolls.
    @State private var pageViewportHeight: CGFloat = 0
    @State private var pageViewportWidth: CGFloat = 0
    /// The page's text (badges, title, body, the offer's line), measured
    /// WITHOUT the illustration so the illustration can give way without
    /// changing what decides it (`illustrationFit`). Keyed by the page it
    /// was measured on: another page's height never decides (fix round 3b).
    @State private var pageTextMeasure: PageTextMeasure?

    private struct PageTextMeasure: Equatable {
        let pageID: String
        let height: CGFloat
    }
    #endif

    private enum Control: Hashable { case primary, back, skip, decline, rate }
    #if os(tvOS)
    /// The app's page in the Apple TV's App Store (`AppUpdateChecker.rateAppURL`),
    /// `nil` until a Store lookup has succeeded or when the device cannot open
    /// it (the simulator) — then the last page has no « Noter » button.
    @State private var rateURL: URL? = AppUpdateChecker.rateAppURL()
    #endif

    /// The frozen pages without the menu pages this menu is not shown, read
    /// LIVE: the reel opens at launch before Live TV's first answer, and the
    /// « TV » page joins the reel when that answer lands
    /// (`WhatsNewMenuOffers.resolving`). Without the menu store, every page.
    private var shownPages: [WhatsNewPage] {
        guard let menu else { return pages }
        return WhatsNewMenuOffers.resolving(pages, menu: menu.whatsNewSnapshot)
    }

    private var position: Int {
        WhatsNewPager.position(of: currentID, in: shownPages, fallback: index)
    }

    private var page: WhatsNewPage? {
        let shown = shownPages
        let at = position
        return shown.indices.contains(at) ? shown[at] : nil
    }

    private var isLast: Bool { position >= shownPages.count - 1 }

    /// Where the page's menu offer stands, read live — `nil` for any other
    /// page, and without the menu store.
    private var menuOfferState: WhatsNewMenuOfferState? {
        guard let menu, let offer = page?.offer, WhatsNewMenuOffers.isMenuOffer(offer) else { return nil }
        return WhatsNewMenuOffers.state(for: offer, menu: menu.whatsNewSnapshot)
    }

    /// The season this page offers, if it offers one.
    private var offeredSeason: SeasonalTheme? {
        guard case .seasonalTheme(let id) = page?.offer else { return nil }
        return SeasonalThemeCatalogue.theme(id: id)
    }

    /// The language this page offers (`WhatsNewOffer.appLanguage`), if any.
    private var offeredLanguage: String? {
        guard case .appLanguage(let code) = page?.offer else { return nil }
        return code
    }

    /// The offered language named in the app's CURRENT language (« allemand »),
    /// for the body. The button stays « Activer »: « Passer en allemand »
    /// truncated in the iPhone's half-width slot, and the chip and the title
    /// above it already say which language.
    private func languageName(_ code: String) -> String {
        loc.locale.localizedString(forLanguageCode: code) ?? loc.localized(AppLanguage.nameKey(code))
    }

    /// The page still has something to switch on: « Activer » / « Non merci »
    /// replace the navigation button. Once on (or on a replay after
    /// accepting), the page reads like any other and wears a « ✓ Activé » chip.
    private var offerPending: Bool {
        // A forced Halloween (lot C) has accepted it too: never re-offered.
        if offeredSeason != nil { return !seasonal.setting.isOptedIn }
        if let code = offeredLanguage { return loc.languageCode != code }
        return menuOfferState == .pending || mergesToMakeRoom
    }

    /// The « TV » page whose « Activer » also turns the hub on, to free the
    /// slot (`.pendingWithHub`, owner 02/12).
    private var mergesToMakeRoom: Bool { menuOfferState == .pendingWithHub }

    /// Title and body of a page. The language offer is the exception to the
    /// `whatsNew.<id>.*` rule on two counts: its TITLE is read in the offered
    /// language (« JellyGlass auf Deutsch » — the line meant for the person
    /// whose phone speaks it), and its body names that language.
    private func texts(for page: WhatsNewPage) -> (title: String, body: String) {
        if let code = offeredLanguage {
            let title = Bundle.localizedBundle(for: code)
                .localizedString(forKey: "whatsNew.\(page.id).title", value: nil, table: nil)
            return (title, loc.localized("whatsNew.\(page.id).body", languageName(code)))
        }
        let key = page.textKey(onDuo: isDuo)
        return (loc.localized("whatsNew.\(key).title"), loc.localized("whatsNew.\(key).body"))
    }

    var body: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                #if os(iOS)
                header
                #endif
                pageBody
                footer
            }
        }
        #if os(tvOS)
        // Unlike the onboarding's, this screen is ALWAYS dismissible — it is
        // never the only thing between the user and their server — so Menu
        // needs no `nil` branch and no shared helper: back one page, or out.
        .onExitCommand { goBack(orFinish: true) }
        #else
        .presentationDragIndicator(.visible)
        #endif
        .detectsIPhoneDuo($isDuo)
        .onAppear { if currentID == nil { currentID = shownPages.first?.id } }
        // The page on screen left (Live TV's status flipped while it was
        // open): hold the page now at its place, so its return cannot move
        // the pager by itself.
        .onChange(of: shownPages.map(\.id)) { _, ids in
            guard let id = currentID, !ids.contains(id), let current = page else { return }
            currentID = current.id
        }
        // A cover does not inherit the root's `.preferredColorScheme`: under
        // a seasonal accent the app's light accent landed on a dark surface
        // (navy on navy). Same fix as `WhoIsWatchingScreen`.
        .preferredColorScheme(themeManager.colorScheme)
    }

    // MARK: - Header (iOS)

    #if os(iOS)
    private var header: some View {
        HStack(alignment: .center) {
            Text(loc.localized("settings.whatsNew"))
                .font(.system(size: CinemaScale.pt(17), weight: .bold))
                .foregroundStyle(CinemaColor.onSurface)

            Spacer(minLength: CinemaSpacing.spacing4)

            Button { onFinish() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: CinemaScale.pt(14), weight: .bold))
                    .foregroundStyle(themeManager.onAccentContainer)
                    .padding(10)
                    .background(themeManager.accentContainer)
                    .clipShape(Circle())
                    // A 34 pt disc inside a 44 pt target (audit §5, lot 9).
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(loc.localized("action.done"))
        }
        .padding(.horizontal, pagePadding)
        .padding(.top, CinemaSpacing.spacing5)
    }
    #endif

    // MARK: - Page

    @ViewBuilder
    private var pageBody: some View {
        #if os(tvOS)
        pageContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        ScrollView {
            pageContent
                .padding(.vertical, CinemaSpacing.spacing4)
                // Room for the last line to scroll clear of the fade.
                .padding(.bottom, pageOverflows ? Self.overflowFadeHeight : 0)
                .frame(maxWidth: .infinity, minHeight: pageViewportHeight)
                .contentShape(Rectangle())
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24).onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        if value.translation.width < 0 { advance() } else { goBack() }
                    }
                )
        }
        .scrollBounceBehavior(.basedOnSize)
        // Where the text still cannot fit (large Dynamic Type), the page
        // scrolls — and shows it: the indicators flash on every page.
        .scrollIndicatorsFlash(onAppear: true)
        .scrollIndicatorsFlash(trigger: currentID)
        // …and, while the text runs past the bottom, a fade on that edge: a
        // line fading out reads as « more below », a line cut in half does not.
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: pageOverflows ? Self.overflowFadeHeight : 0)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            pageViewportHeight = $0.height
            pageViewportWidth = $0.width
        }
        #endif
    }

    /// The illustration gives way before the text is cut (fix round 3, D2):
    /// on the smallest screens (iPhone Duo closed; an iPhone in German at a
    /// larger text size) the « TV » page's merge line — the only one saying
    /// what « Activer et regrouper » does — sat cut under the page dots, with
    /// nothing showing that more text followed. Pages that fit are unchanged.
    #if os(iOS)
    private static let overflowFadeHeight: CGFloat = 40

    /// Even without its illustration the page's text is taller than the
    /// visible area (large Dynamic Type): it scrolls, with the fade as cue.
    private var pageOverflows: Bool {
        guard let text = currentPageTextHeight else { return false }
        return pageViewportHeight > 0 && text + 2 * CinemaSpacing.spacing4 > pageViewportHeight
    }

    /// The current page's text height, or `nil` until it has been measured
    /// on THIS page.
    private var currentPageTextHeight: CGFloat? {
        guard let measure = pageTextMeasure, measure.pageID == page?.id else { return nil }
        return measure.height
    }

    /// The illustration's height, COMPUTED from its known size (never
    /// measured: a dropped illustration has no height to read, and a measure
    /// would be the last page's): the motif square, the Duo scene's box, or a
    /// season scene fitted to the text column's width.
    private func illustrationHeight(of kind: WhatsNewIllustration) -> CGFloat {
        let column = min(proseWidth, max(pageViewportWidth - 2 * pagePadding, 0))
        return WhatsNewIllustrationView.height(of: kind, baseSize: illustrationSize, columnWidth: column)
    }
    #endif

    /// How the illustration is laid out (`WhatsNewIllustrationFit`, pure):
    /// its own size, a season scene drawn smaller, or given way.
    private var illustrationFit: WhatsNewIllustrationFit {
        #if os(iOS)
        // Unknown (the first layout of a page, before its text is measured):
        // SHOWN, deliberately — the layout every page had before, so a page
        // that fits (the common case) never moves; a long page's first frame
        // falls inside the page crossfade.
        guard pageViewportHeight > 0, let page, let text = currentPageTextHeight else { return .natural }
        let room = pageViewportHeight - 2 * CinemaSpacing.spacing4 - text - CinemaSpacing.spacing5
        return WhatsNewIllustrationFit(kind: page.illustration, natural: illustrationHeight(of: page.illustration),
                                       room: room)
        #else
        return .natural
        #endif
    }

    @ViewBuilder
    private var pageContent: some View {
        if let page {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                let fit = illustrationFit
                // ONE branch for a shown illustration, at its own size or
                // smaller: the same view either way, so the scene is not
                // recreated (its animation restarted) when the text measure
                // lands after the first frame or the text size changes.
                if fit.isShown {
                    WhatsNewIllustrationView(kind: page.illustration, baseSize: illustrationSize)
                        // A shrunk scene is aspect-fit: the fixed height
                        // narrows it too…
                        .frame(height: fit.height)
                        // …and it sits on the text's leading edge, like the
                        // other illustrations — explicitly. At its own size
                        // the frame is transparent (no width constraint).
                        .frame(maxWidth: fit.height == nil ? nil : .infinity, alignment: .leading)
                }
                pageText(page)
            }
            .frame(maxWidth: proseWidth, alignment: .leading)
            .padding(.horizontal, pagePadding)
            .id(page.id)
            .transition(.opacity)
            .animation(motionEffects ? .easeInOut(duration: 0.25) : nil, value: currentID)
        }
    }

    /// Everything on a page but its illustration.
    private func pageText(_ page: WhatsNewPage) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            if let season = offeredSeason { offerBadges(for: season) }
            if let code = offeredLanguage { languageBadges(for: code) }
            if menuOfferState == .enabled {
                badge(loc.localized("whatsNew.offer.enabled"), systemImage: "checkmark", tint: themeManager.accent)
            }

            Text(texts(for: page).title)
                .font(offeredSeason.flatMap { SeasonalTypography.titleFont(for: $0, size: CinemaScale.pt(titleFaceSize)) }
                      ?? CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)

            Text(texts(for: page).body)
                .font(CinemaFont.dynamicBody)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)

            if case .blocked(let noteKey)? = menuOfferState {
                Text(blockedNote(noteKey))
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mergesToMakeRoom {
                Text(loc.localized(WhatsNewMenuOffers.mergeNoteKey))
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(iOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
            pageTextMeasure = PageTextMeasure(pageID: page.id, height: $0)
        }
        #endif
    }

    /// « Éphémère · du 1er octobre au 2 novembre » — dates read from the
    /// catalogue, so the page cannot announce a window the theme does not
    /// have — and « ✓ Activé » once the user said yes.
    private func offerBadges(for season: SeasonalTheme) -> some View {
        // In the SEASON's accent, not the user's: the pill belongs to the
        // scene above it, and the theme is not on yet.
        let tint = Color.dynamic(light: season.accent.accentLight, dark: season.accent.accentDark)
        let window = badge(
            loc.localized(
                "whatsNew.offer.window",
                SeasonalSettingsText.dayMonth(season.window.start, locale: loc.locale, abbreviated: true),
                SeasonalSettingsText.dayMonth(season.window.end, locale: loc.locale, abbreviated: true)
            ),
            systemImage: "hourglass", tint: tint
        )
        // VoiceOver reads the dates in full, not « oct. → nov. ».
        .accessibilityLabel(SeasonalSettingsText.windowSummary(
            for: season, name: loc.localized(season.nameKey),
            template: loc.localized("settings.seasonal.window"),
            locale: loc.locale, calendar: .autoupdatingCurrent
        ))
        let enabled = badge(loc.localized("whatsNew.offer.enabled"), systemImage: "checkmark", tint: tint)
        // Side by side when they fit, stacked at large text sizes or on a
        // narrow phone rather than truncating the dates.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: CinemaSpacing.spacing2) {
                window
                if !offerPending { enabled }
            }
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                window
                if !offerPending { enabled }
            }
        }
    }

    /// « 🌐 Deutsch » — the language in its own name — and « ✓ Activé » once
    /// the app speaks it.
    private func languageBadges(for code: String) -> some View {
        let tint = themeManager.accent
        return HStack(spacing: CinemaSpacing.spacing2) {
            badge(loc.localized(AppLanguage.nameKey(code)), systemImage: "globe", tint: tint)
            if !offerPending {
                badge(loc.localized("whatsNew.offer.enabled"), systemImage: "checkmark", tint: tint)
            }
        }
    }

    private func badge(_ text: String, systemImage: String, tint: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(CinemaFont.label(.medium))
            .fixedSize()
            .foregroundStyle(tint)
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing1)
            .background(tint.opacity(0.14), in: Capsule())
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: CinemaSpacing.spacing4) {
            if let key = page?.footnoteKey {
                Text(loc.localized(key))
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: proseWidth, alignment: .leading)
            }
            dots
            #if os(iOS)
            if mergesToMakeRoom {
                mergeFooterButtons
            } else {
                footerRow
            }
            #else
            footerRow
            #endif
        }
        .padding(.horizontal, pagePadding)
        .padding(.top, CinemaSpacing.spacing4)
        .padding(.bottom, footerBottomPadding)
        #if os(tvOS)
        .focusSection()
        // A cover raised from a focused Réglages row (the replay) let the
        // engine pick the leading control, « Non merci »: the accent CTA is
        // the default, as in the launch reel.
        .defaultFocus($focusedControl, .primary)
        #endif
        // Same reason as the onboarding's: without this the focus engine lands
        // on whichever control comes first, which on a page carrying
        // « Précédent » is the one going backwards.
        .onAppear { focusedControl = .primary }
        .onChange(of: currentID) { focusedControl = .primary }
    }

    #if os(iOS)
    /// « Activer et regrouper » / « Non merci », STACKED: the label does not
    /// fit a half-width slot on an iPhone in French at the default text size
    /// (measured 2026-12-02: ≈ 155 pt of room for ≈ 210 pt of text), so the
    /// primary takes the row's whole width, « Non merci » under it.
    private var mergeFooterButtons: some View {
        VStack(spacing: CinemaSpacing.spacing3) {
            primaryButton
                .focused($focusedControl, equals: .primary)
            declineButton
        }
        .frame(maxWidth: proseWidth)
    }
    #endif

    /// Same layout rule as `OnboardingScreen`'s footer: fixed-width CTAs
    /// and a spacer on tvOS; equal slots across the row on iOS, where
    /// three fixed 130 pt buttons came to 486 pt on a 402 pt iPhone and
    /// pushed the whole screen past both edges.
    private var footerRow: some View {
        HStack(spacing: CinemaSpacing.spacing4) {
            #if os(tvOS)
            if position > 0 { backButton }
            Spacer(minLength: CinemaSpacing.spacing4)
            if offerPending {
                declineButton
            } else if !isLast {
                CinemaButton(title: loc.localized("whatsNew.skip"), style: .ghost) { onFinish() }
                    .frame(maxWidth: ctaWidth)
                    .focused($focusedControl, equals: .skip)
            } else if offersRating, let rateURL {
                rateButton(rateURL)
            }
            #else
            // The offer's « Non merci » takes the back slot; a swipe still
            // goes back. An offer is normally its reel's FIRST page (the
            // newest release leads), so no « Précédent » is lost — but an
            // install skipping from 2.2 to 2.3.1 gets the language offer
            // THEN the Halloween one, whose page then has no « Précédent »
            // button (the swipe still goes back) — accepted: going back to
            // a language already chosen has nothing left to do.
            if offerPending {
                declineButton
            } else {
                backButton.slotVisible(position > 0)
            }
            #endif
            primaryButton
                .frame(maxWidth: ctaWidth)
                .focused($focusedControl, equals: .primary)
        }
        #if os(iOS)
        .frame(maxWidth: proseWidth)
        #endif
    }

    private var primaryTitle: String {
        if mergesToMakeRoom { return loc.localized(WhatsNewMenuOffers.acceptAndMergeKey) }
        if offerPending { return loc.localized("whatsNew.offer.accept") }
        return loc.localized(isLast ? "whatsNew.done" : "whatsNew.next")
    }

    /// ONE button whose title and action switch: two views swapped under
    /// focus let tvOS drop focus onto « Précédent » while `index` moves in
    /// the same transaction. The iPhone / iPad exception: « Activer et
    /// regrouper » (on its own row, `mergeFooterButtons`) falls back to
    /// « Activer » when even the whole row is too narrow (very large text) —
    /// a shorter label, never a truncation — read by VoiceOver as one button
    /// with the full label (a
    /// `ViewThatFits` keeps its unchosen child in the accessibility tree).
    /// tvOS never gets there (its bar always has room for « TV ») and keeps
    /// the one button.
    @ViewBuilder
    private var primaryButton: some View {
        #if os(iOS)
        if mergesToMakeRoom {
            ViewThatFits(in: .horizontal) {
                CinemaButton(title: primaryTitle, style: .accent) { acceptOffer() }
                CinemaButton(title: loc.localized("whatsNew.offer.accept"), style: .accent) { acceptOffer() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(primaryTitle)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { acceptOffer() }
        } else {
            CinemaButton(title: primaryTitle, style: .accent) {
                if offerPending { acceptOffer() } else { advance() }
            }
        }
        #else
        CinemaButton(title: primaryTitle, style: .accent) {
            if offerPending { acceptOffer() } else { advance() }
        }
        #endif
    }

    private var declineButton: some View {
        CinemaButton(title: loc.localized("whatsNew.offer.decline"), style: .ghost) { declineOffer() }
            .frame(maxWidth: ctaWidth)
            .focused($focusedControl, equals: .decline)
    }

    #if os(tvOS)
    /// « Noter JellyGlass » on the LAST page, in the slot « Passer » leaves
    /// empty there. tvOS has no `requestReview` and guideline 5.6.1 forbids a
    /// home-made prompt, so the only way to ask is a button the user chooses to
    /// press — and the end of the reel, right after an update, is when the
    /// whole active base passes by. Finishes the reel first, so coming back
    /// from the Store does not show it again.
    private func rateButton(_ url: URL) -> some View {
        CinemaButton(title: loc.localized("settings.rateApp"), style: .ghost) {
            onFinish()
            UIApplication.shared.open(url)
        }
        .frame(maxWidth: ctaWidth)
        .focused($focusedControl, equals: .rate)
    }
    #endif

    private var backButton: some View {
        CinemaButton(title: loc.localized("whatsNew.back"), style: .ghost) { goBack() }
            .frame(maxWidth: ctaWidth)
            .focused($focusedControl, equals: .back)
    }

    /// One accessibility element for the whole pager, so VoiceOver says
    /// « Page 2 sur 4 » once instead of reading four circles.
    private var dots: some View {
        let shown = shownPages
        return HStack(spacing: CinemaSpacing.spacing2) {
            ForEach(shown) { candidate in
                Circle()
                    .fill(candidate.id == page?.id ? themeManager.accent : CinemaColor.onSurfaceVariant.opacity(0.3))
                    .frame(width: CinemaScale.pt(8), height: CinemaScale.pt(8))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.localized("whatsNew.page", position + 1, shown.count))
    }

    /// The « barre pleine » line: where to make room, Réglages → Interface →
    /// Menu principal, named with the app's own labels (as the « TV » page's
    /// removal message does).
    private func blockedNote(_ key: String) -> String {
        loc.localized(key, loc.localized("tab.settings"), loc.localized("settings.interface"),
                      loc.localized("settings.interface.menu"))
    }

    // MARK: - Actions

    /// One tap: the theme goes on through its only mutator, then the reel
    /// moves on. In season the app turns over at once, behind the sheet; out
    /// of season nothing would show, so a toast names the day it starts.
    private func acceptOffer() {
        // The menu offers: the bar changes behind the sheet. Never anything
        // more than what the page offered (« Non merci » is `advance` alone).
        if let menu, let offer = page?.offer, WhatsNewMenuOffers.isMenuOffer(offer) {
            menu.answerWhatsNewOffer(offer, accepted: true)
            advance()
            return
        }
        if let code = offeredLanguage {
            // The whole reel turns over at once, this page included — which
            // is how the user sees that it worked.
            loc.languageCode = code
            advance()
            return
        }
        guard let season = offeredSeason else { advance(); return }
        // Never downgrades a forced Halloween to Automatique (lot C).
        if !seasonal.setting.isOptedIn { seasonal.setSetting(.automatic) }
        if let start = SeasonalOffer.startsLater(season, on: Date(), calendar: .autoupdatingCurrent) {
            toasts.success(
                loc.localized("whatsNew.offer.accepted"),
                message: loc.localized("whatsNew.offer.startsOn", SeasonalSettingsText.dayMonth(start, locale: loc.locale))
            )
        }
        advance()
    }

    /// « Non merci »: the menu hears the refusal (which changes nothing,
    /// `MenuConfigStore.answerWhatsNewOffer`) and the reel moves on.
    private func declineOffer() {
        if let menu, let offer = page?.offer, WhatsNewMenuOffers.isMenuOffer(offer) {
            menu.answerWhatsNewOffer(offer, accepted: false)
        }
        advance()
    }

    private func advance() {
        let shown = shownPages
        let next = position + 1
        guard shown.indices.contains(next) else { onFinish(); return }
        index = next
        currentID = shown[next].id
    }

    private func goBack(orFinish: Bool = false) {
        let shown = shownPages
        let previous = position - 1
        guard shown.indices.contains(previous) else {
            if orFinish { onFinish() }
            return
        }
        index = previous
        currentID = shown[previous].id
    }

    // MARK: - Metrics

    #if os(tvOS)
    private var pagePadding: CGFloat { CinemaTVLayout.pagePadding }
    private var proseWidth: CGFloat { CinemaTVLayout.readingMaxWidth }
    private var ctaWidth: CGFloat { CinemaTVLayout.ctaWidth }
    private var illustrationSize: CGFloat { 180 }
    private var titleFaceSize: CGFloat { 52 }
    private var footerBottomPadding: CGFloat { CinemaSpacing.spacing8 }
    #else
    private var pagePadding: CGFloat { CinemaSpacing.spacing6 }
    private var proseWidth: CGFloat { 520 }
    private var ctaWidth: CGFloat { .infinity }
    private var illustrationSize: CGFloat { 132 }
    private var titleFaceSize: CGFloat { 34 }
    private var footerBottomPadding: CGFloat { CinemaSpacing.spacing5 }
    #endif
}

extension View {
    /// iOS: a sheet with its own close button; tvOS: a full-screen cover, since
    /// a tvOS `.sheet` renders cramped. Shared by the launch host
    /// (`AppNavigation`) and the Réglages replay, so the two cannot drift.
    func whatsNewPresentation<Content: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(tvOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}
