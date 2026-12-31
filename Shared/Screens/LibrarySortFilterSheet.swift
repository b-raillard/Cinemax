import SwiftUI
import JellyfinAPI

struct LibrarySortFilterSheet: View {
    /// Read here rather than handed over in pieces: the languages arrive while
    /// the sheet is up.
    let viewModel: MediaLibraryViewModel
    /// `LibraryFilterChoices.offers4K`, for this library on this server.
    let offers4K: Bool
    let onOpen: () -> Void
    let onApply: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.motionEffectsEnabled) private var motionEffects

    private var sortFilter: LibrarySortFilterState {
        get { viewModel.sortFilter }
        nonmutating set { viewModel.sortFilter = newValue }
    }

    private var sortOptions: [(label: String, value: ItemSortBy)] {
        LibrarySortOption.all.map { (loc.localized($0.labelKey), $0.value) }
    }

    var body: some View {
        Group {
            #if os(tvOS)
            tvBody
            #else
            iOSBody
            #endif
        }
        .onAppear(perform: onOpen)
    }

    /// What narrows the list. The languages close it: they arrive after the
    /// sheet, and nothing under a finger or the focus may move for them.
    @ViewBuilder
    private var filterSections: some View {
        unwatchedSection
        if offers4K {
            resolutionSection
        }
        ratingSection
        decadeSection
        if !viewModel.genres.isEmpty {
            genreSection
        }
        languageSection("filter.audioLanguage", codes: viewModel.languageCodes.audio, selection: \.audioLanguages)
        languageSection("filter.subtitles", codes: viewModel.languageCodes.subtitles, selection: \.subtitleLanguages)
    }

    // MARK: iOS Body

    #if os(iOS)
    private var iOSBody: some View {
        NavigationStack {
            ZStack {
                CinemaColor.surface.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
                        sortSection
                        sortOrderSection
                        filterSections
                        Spacer(minLength: 80)
                    }
                    .padding(.horizontal, sheetHorizontalPadding)
                    .padding(.top, CinemaSpacing.spacing4)
                }
            }
            .navigationTitle(loc.localized("movies.sortFilter.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(loc.localized("action.apply")) {
                        onApply()
                        dismiss()
                    }
                    .font(.system(size: CinemaScale.pt(17), weight: .semibold))
                    .foregroundStyle(themeManager.accent)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("action.reset")) {
                        sortFilter = LibrarySortFilterState()
                        onApply()
                        dismiss()
                    }
                    .font(CinemaFont.body)
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
        }
    }
    #endif

    // MARK: tvOS Body
    //
    // tvOS sheets render full-screen, but `NavigationStack` toolbar items
    // come out as the broken white pills shown in the bug report. We bypass
    // that here: explicit title at the top, scrollable filter sections in
    // the middle, sticky footer with `CinemaButton` Apply (.accent) + Reset
    // (.ghost) — same look as every other admin/save screen. Dismiss via
    // the Menu remote button (default sheet behavior).

    #if os(tvOS)
    private var tvBody: some View {
        ZStack {
            // Dimmed rather than opaque, with the panel itself in glass: this
            // is a modal over the library, and a flat page hid that entirely.
            CinemaColor.surface.opacity(0.75).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                // Title row
                HStack {
                    Text(loc.localized("movies.sortFilter"))
                        .font(CinemaFont.headline(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                    Spacer()
                }
                .padding(.horizontal, sheetHorizontalPadding)
                .padding(.top, CinemaSpacing.spacing8)
                .padding(.bottom, CinemaSpacing.spacing4)

                // Filter sections
                ScrollView {
                    // The sort at the left, the filters at the right: in one
                    // column the filters began six presses down, and the
                    // footer thirteen (2026-12-29).
                    HStack(alignment: .top, spacing: CinemaSpacing.spacing10) {
                        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
                            sortSection
                            sortOrderSection
                        }
                        .frame(width: 480)
                        // As tall as the filters: Left finds the sort from the
                        // lowest of them.
                        .frame(maxHeight: .infinity, alignment: .top)
                        .focusSection()

                        VStack(alignment: .leading, spacing: CinemaSpacing.spacing6) {
                            filterSections
                        }
                    }
                    .padding(.bottom, CinemaSpacing.spacing6)
                    .padding(.horizontal, sheetHorizontalPadding)
                    .padding(.top, CinemaSpacing.spacing2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Deliberately clipped: nothing in here grows on focus (chips and
                // rows are the "rangée" level), and with the clip disabled the
                // decade chips scrolled straight under the footer's buttons.

                // Footer actions — same pattern as AdminFormScreen / DestructiveConfirmSheet:
                // primary accent on the right, ghost reset on the left, both `CinemaButton`.
                HStack(spacing: CinemaSpacing.spacing4) {
                    CinemaButton(title: loc.localized("action.reset"), style: .ghost, icon: "arrow.counterclockwise") {
                        sortFilter = LibrarySortFilterState()
                        onApply()
                        dismiss()
                    }
                    .frame(maxWidth: CinemaTVLayout.ctaWidth)

                    CinemaButton(title: loc.localized("action.apply"), style: .accent, icon: "checkmark") {
                        onApply()
                        dismiss()
                    }
                    .frame(maxWidth: CinemaTVLayout.ctaWidth)
                }
                .padding(.horizontal, sheetHorizontalPadding)
                .padding(.vertical, CinemaSpacing.spacing5)
                // Full width as one focus section: both buttons sit at the
                // left, and Down from a genre chip further right found
                // nothing below it (recette 2026-12-28).
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // To the screen's edges: the content sits on the page column, which
            // is the safe area's own edge, and a panel stopping there had its
            // text flush against its side.
            .background { Color.clear.glassPanel(cornerRadius: 0).ignoresSafeArea() }
        }
        .tvCoverColorScheme()
    }
    #endif

    // MARK: Sort By

    private var sortSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            sectionHeader(loc.localized("sort.by"))

            VStack(spacing: 0) {
                ForEach(sortOptions, id: \.value.rawValue) { option in
                    sortRow(label: option.label, value: option.value)
                }
            }
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        }
    }

    @ViewBuilder
    private func sortRow(label: String, value: ItemSortBy) -> some View {
        let isSelected = sortFilter.sortBy == value

        Button {
            sortFilter.sortBy = value
        } label: {
            HStack {
                Text(label)
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(isSelected ? themeManager.accent : CinemaColor.onSurface)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                        .foregroundStyle(themeManager.accent)
                }
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .background(
                isSelected
                    ? themeManager.accent.opacity(0.08)
                    : Color.clear
            )
            // Without this the row is tappable only where it actually draws: an
            // unselected row's background is `Color.clear`, which takes no hits,
            // so only the label itself responded and the rest of the row read as
            // dead. The selected row worked by accident — its accent fill at 0.08
            // is a real colour. Every other control in this sheet always has a
            // real background, which is why this row was the only one affected.
            .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        if value != sortOptions.last?.value {
            Divider()
                .background(CinemaColor.outlineVariant)
                .padding(.leading, CinemaSpacing.spacing4)
        }
    }

    // MARK: Sort Order

    private var sortOrderSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            sectionHeader(loc.localized("sort.order"))

            FlowLayout(spacing: CinemaSpacing.spacing3) {
                orderChip(label: loc.localized("sort.ascending"), icon: "arrow.up", isAscending: true)
                orderChip(label: loc.localized("sort.descending"), icon: "arrow.down", isAscending: false)
            }
        }
    }

    @ViewBuilder
    private func orderChip(label: String, icon: String, isAscending: Bool) -> some View {
        let isSelected = sortFilter.sortAscending == isAscending

        Button {
            sortFilter.sortAscending = isAscending
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(13), weight: .semibold))
                Text(label)
                    .font(CinemaFont.dynamicSystem(15, weight: .medium))
            }
            .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurfaceVariant)
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing2)
            .background(
                isSelected
                    ? themeManager.accentContainer
                    : CinemaColor.surfaceContainerHigh
            )
            .clipShape(Capsule())
        }
        #if os(tvOS)
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent, ringOutside: isSelected))
        .focusEffectDisabled()
        .hoverEffectDisabled()
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Watch Status, Resolution

    private var unwatchedSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            sectionHeader(loc.localized("filter.watchStatus"))
            toggleRow(loc.localized("filter.unwatchedOnly"), value: \.showUnwatchedOnly)
        }
    }

    private var resolutionSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            sectionHeader(loc.localized("filter.resolution"))
            toggleRow(
                loc.localized(viewModel.itemType == .series ? "filter.4K.series" : "filter.4K"),
                value: \.show4KOnly
            )
        }
    }

    @ViewBuilder
    private func toggleRow(_ label: String, value: WritableKeyPath<LibrarySortFilterState, Bool>) -> some View {
        let isOn = sortFilter[keyPath: value]
        let toggle = {
            sortFilter[keyPath: value].toggle()
            Haptics.tap()
        }
        let row = Button(action: toggle) {
            HStack {
                Text(label)
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer()
                CinemaToggleIndicator(isOn: isOn, accent: themeManager.accent, animated: motionEffects)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.vertical, CinemaSpacing.spacing3)
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(loc.localized(isOn ? "a11y.toggle.on" : "a11y.toggle.off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction(.default, toggle)

        #if os(tvOS)
        row.buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
            .focusEffectDisabled()
            .hoverEffectDisabled()
        #else
        row.buttonStyle(.plain)
        #endif
    }

    // MARK: Chips (rating, decade, genre, languages)

    /// One floor at a time: pressing another chip moves it, pressing the same
    /// one again lifts it.
    private var ratingSection: some View {
        chipSection(loc.localized("filter.minRating"), filter: \.minRating) {
            ForEach(LibraryFilterChoices.ratings, id: \.self) { rating in
                let isSelected = sortFilter.minRating == rating
                chip(loc.localized("filter.rating", rating), isSelected: isSelected) {
                    sortFilter.minRating = isSelected ? nil : rating
                }
            }
        }
    }

    /// Decades offered in the UI. Starting years, most-recent-first.
    private static let decadeOptions: [Int] = [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950]

    private var decadeSection: some View {
        chipSection(loc.localized("filter.byDecade"), filter: \.selectedDecades) {
            ForEach(Self.decadeOptions, id: \.self) { decade in
                chip(loc.localized("filter.decade", decade), isSelected: sortFilter.selectedDecades.contains(decade)) {
                    sortFilter.selectedDecades.formSymmetricDifference([decade])
                }
            }
        }
    }

    private var genreSection: some View {
        chipSection(loc.localized("filter.byGenre"), filter: \.selectedGenres) {
            ForEach(viewModel.genres, id: \.self) { genre in
                chip(genre, isSelected: sortFilter.selectedGenres.contains(genre)) {
                    sortFilter.selectedGenres.formSymmetricDifference([genre])
                }
            }
        }
    }

    /// Absent while the library's languages are unknown (`languageCodes`).
    @ViewBuilder
    private func languageSection(
        _ titleKey: String, codes: [String],
        selection: WritableKeyPath<LibrarySortFilterState, [String: [String]]>
    ) -> some View {
        let languages = LibraryFilterChoices.languages(
            codes: codes, locale: loc.locale, unspecifiedName: loc.localized("filter.language.unspecified")
        )
        if !languages.isEmpty {
            chipSection(
                loc.localized(titleKey),
                note: viewModel.itemType == .series ? loc.localized("filter.language.seriesNote") : nil,
                filter: selection
            ) {
                ForEach(languages) { language in
                    let isSelected = sortFilter[keyPath: selection][language.id] != nil
                    chip(language.name, isSelected: isSelected) {
                        sortFilter[keyPath: selection][language.id] = isSelected ? nil : language.codes
                    }
                }
            }
        }
    }

    /// `filter` is what « Effacer » puts back to its default.
    private func chipSection(
        _ title: String, note: String? = nil,
        filter: WritableKeyPath<LibrarySortFilterState, some Equatable>,
        @ViewBuilder chips: () -> some View
    ) -> some View {
        let off = LibrarySortFilterState()[keyPath: filter]
        let isActive = sortFilter[keyPath: filter] != off
        let clear = { sortFilter[keyPath: filter] = off }
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            HStack {
                sectionHeader(title)
                Spacer()
                #if !os(tvOS)
                // iOS keeps the top-right Clear because it's tappable. On tvOS
                // the same button is unreachable via remote (right-arrow from
                // the last chip never lands on it), so it lives inline as a
                // trailing chip in the FlowLayout below.
                if isActive {
                    Button(action: clear) {
                        Text(loc.localized("action.clear"))
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(themeManager.accent)
                    }
                    .buttonStyle(.plain)
                }
                #endif
            }

            if let note {
                Text(note)
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }

            FlowLayout(spacing: CinemaSpacing.spacing2) {
                chips()
                #if os(tvOS)
                if isActive {
                    clearChip(action: clear)
                }
                #endif
            }
        }
        #if os(tvOS)
        // Full width as one focus section, like the footer: three rating chips
        // at the left stand under nothing when the focus is further right.
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        #endif
    }

    @ViewBuilder
    private func chip(_ label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Text(label)
                .font(CinemaFont.dynamicSystem(chipFontSize, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? themeManager.onAccentContainer : CinemaColor.onSurface)
                .padding(.horizontal, chipHorizontalPadding)
                .padding(.vertical, chipVerticalPadding)
                .background(
                    isSelected
                        ? themeManager.accentContainer
                        : CinemaColor.surfaceContainerHigh
                )
                .clipShape(Capsule())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])

        #if os(tvOS)
        button
            .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent, ringOutside: isSelected))
            .focusEffectDisabled()
            .hoverEffectDisabled()
        #else
        button.buttonStyle(.plain)
        #endif
    }

    // MARK: Clear Chip (tvOS)
    //
    // Trailing chip in the FlowLayout that resets the section's selection.
    // Living inside the flow makes it remote-reachable: right-arrow from the
    // last chip lands here. Visually distinct from filter chips: ghost outline,
    // accent foreground, with an x-circle icon to read as a destructive action.

    #if os(tvOS)
    @ViewBuilder
    private func clearChip(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle.fill")
                    .font(CinemaFont.dynamicSystem(chipFontSize - 2, weight: .semibold))
                Text(loc.localized("action.clear"))
                    .font(CinemaFont.dynamicSystem(chipFontSize, weight: .semibold))
            }
            .foregroundStyle(themeManager.accent)
            .padding(.horizontal, chipHorizontalPadding)
            .padding(.vertical, chipVerticalPadding)
            .background(CinemaColor.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        .buttonStyle(TVFilterChipButtonStyle(accent: themeManager.accent))
        .focusEffectDisabled()
        .hoverEffectDisabled()
    }
    #endif

    // MARK: Section Header

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.large))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .textCase(.uppercase)
            .tracking(0.8)
            .accessibilityAddTraits(.isHeader)
    }

    /// tvOS sheets are full-screen overlays — bumping horizontal padding keeps
    /// the chip flow readable on a 1080p viewport.
    private var sheetHorizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        CinemaSpacing.spacing4
        #endif
    }

    /// Before the app's scale and the system's text size.
    private var chipFontSize: CGFloat {
        #if os(tvOS)
        18
        #else
        14
        #endif
    }

    private var chipHorizontalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing3
        #else
        CinemaSpacing.spacing3
        #endif
    }

    private var chipVerticalPadding: CGFloat {
        #if os(tvOS)
        CinemaSpacing.spacing2
        #else
        CinemaSpacing.spacing2
        #endif
    }
}
