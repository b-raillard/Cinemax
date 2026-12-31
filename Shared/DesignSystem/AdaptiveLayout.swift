import SwiftUI

/// Size-class-aware layout metrics for iOS.
///
/// Phone uses the existing compact values (unchanged). iPad (`horizontalSizeClass == .regular`)
/// gets larger poster cards, denser adaptive grids, and roomier padding. tvOS is handled by
/// the existing `#if os(tvOS)` branches at each call site and does not consult this helper.
///
/// Grids use `GridItem(.adaptive(minimum:))` on iPad so the column count auto-scales with
/// available width (including sidebar, split view, Stage Manager). iPhone keeps its fixed
/// column count so card sizing stays stable across its narrow range of widths.
enum AdaptiveLayout {
    /// Narrow compact horizontal class (iPhone) vs wide regular class (iPad).
    enum Form {
        case compact
        case regular
    }

    static func form(horizontalSizeClass: UserInterfaceSizeClass?) -> Form {
        horizontalSizeClass == .regular ? .regular : .compact
    }

    // MARK: - Horizontal-scroll card widths

    /// 2:3 poster card in a horizontal-scroll row (HomeScreen recentlyAdded, genre rows).
    static func posterCardWidth(for form: Form) -> CGFloat {
        form == .regular ? 180 : 140
    }

    /// 16:9 wide card (HomeScreen continue-watching, watching-now).
    static func wideCardWidth(for form: Form) -> CGFloat {
        form == .regular ? 380 : 280
    }

    // MARK: - Grids (`LazyVGrid`)

    /// Grid columns for 2:3 poster grids (search results, filtered library).
    /// iPhone: fixed 3 flexible columns. iPad: adaptive minimum so landscape packs more.
    static func posterGridColumns(for form: Form) -> [GridItem] {
        switch form {
        case .compact:
            return Array(repeating: GridItem(.flexible(), spacing: 16), count: 3)
        case .regular:
            return [GridItem(.adaptive(minimum: 160), spacing: 16)]
        }
    }

    /// Grid columns for browse-genre tiles (shorter, wider rectangles).
    static func browseGenreColumns(for form: Form) -> [GridItem] {
        switch form {
        case .compact:
            return Array(repeating: GridItem(.flexible(), spacing: CinemaSpacing.spacing3), count: 2)
        case .regular:
            return [GridItem(.adaptive(minimum: 220), spacing: CinemaSpacing.spacing3)]
        }
    }

    /// Grid columns for the user-switch sheet. Smaller minimum since avatars are compact.
    static func userGridColumns(for form: Form) -> [GridItem] {
        switch form {
        case .compact:
            return Array(repeating: GridItem(.flexible(), spacing: CinemaSpacing.spacing3), count: 3)
        case .regular:
            return [GridItem(.adaptive(minimum: 150), spacing: CinemaSpacing.spacing3)]
        }
    }

    // MARK: - Padding / content width

    /// Horizontal screen padding for grids and scroll content.
    static func horizontalPadding(for form: Form) -> CGFloat {
        form == .regular ? CinemaSpacing.spacing6 : CinemaSpacing.spacing3
    }

    /// Maximum readable width for prose on large iPads (detail overviews, license body).
    /// `nil` means "no cap — fill the container".
    static func readingMaxWidth(for form: Form) -> CGFloat? {
        form == .regular ? 900 : nil
    }

    // MARK: - Section titles

    /// Title of a rail or a page section (« Continue Watching », « Cast & Crew »,
    /// « Browse by genre »). Compact takes the smaller face: at 32 pt a section
    /// title outsized the hero and fiche titles above it, and on a 382 pt-wide
    /// screen (iPhone Duo closed) « Action & Adventure » truncated beside
    /// « View All ». 24 pt is the size Home's « Because you watched » header
    /// already used. tvOS does not consult this (`headline(.large)` there).
    static func sectionTitleFont(for form: Form) -> Font {
        form == .regular ? CinemaFont.headline(.large) : CinemaFont.headline(.small)
    }

    // MARK: - Hero / backdrop heights

    /// HomeScreen hero backdrop.
    static func heroHeight(for form: Form) -> CGFloat {
        form == .regular ? 500 : 360
    }

    /// MediaDetailScreen backdrop hero.
    static func detailBackdropHeight(for form: Form) -> CGFloat {
        form == .regular ? 460 : 310
    }

    // MARK: - Detail hero title logo

    /// The fiche draws the work's LOGO instead of its text title only when its
    /// hero is at least this wide (iPad, iPhone in landscape): narrower, the
    /// mark would shrink past its own legibility. Keyed on the measured width,
    /// not the size class — an iPhone in landscape is still `.compact`.
    static let detailLogoMinHeroWidth: CGFloat = 600
    /// 0.6 × tvOS's `CinemaTVLayout.logoHeight` / `logoMaxWidth` (160 / 700 pt):
    /// the same height-led box, scaled to arm's length.
    static let detailLogoHeight: CGFloat = 96
    static let detailLogoMaxWidth: CGFloat = 420
    /// Ceiling on the logo as a share of the CLAMPED hero height. An iPhone in
    /// landscape clamps the hero to ~200 pt (see `containerRelativeFrame` in
    /// `MediaDetailScreen.backdropSection`); a full 96 pt mark there would push
    /// the badges row out of the top of the clipped hero.
    static let detailLogoMaxHeroFraction: CGFloat = 0.3

    /// Height of the fiche's title logo for a hero of `size`, or `nil` when
    /// the hero is too narrow to carry one (the text title stands instead).
    static func detailLogoHeight(forHero size: CGSize) -> CGFloat? {
        guard size.width >= detailLogoMinHeroWidth else { return nil }
        return min(detailLogoHeight, size.height * detailLogoMaxHeroFraction)
    }
}

// MARK: - tvOS layout metrics

#if os(tvOS)
/// Fixed layout metrics for tvOS — the counterpart to `AdaptiveLayout`, which
/// answers only for iOS size classes.
///
/// tvOS renders to one canvas at one viewing distance, so these are constants
/// rather than functions of a size class. They were previously bare literals
/// repeated inside `#if os(tvOS)` branches across seven screens, which is how
/// one margin came to be drawn on Library, Search, Home and the detail fiche and
/// another on Favourites and Watch History — two screens the user moves between,
/// with visibly different card sizes and gutters.
///
/// These are raw points on purpose: `CinemaScale.factor` scales *type*, and a
/// hero that grew with the font-size slider would push its own buttons off the
/// bottom of the screen.
enum CinemaTVLayout {
    // MARK: Page rhythm

    /// The margin tvOS keeps clear on each side of the screen (its safe area).
    static let overscan: CGFloat = 80
    /// Horizontal margin for every full-page surface: grids, heroes, top bars,
    /// in-scroll titles, and the header of any rail that sits among them. On top
    /// of `overscan`, and nothing: content starts right on it, 80 pt from the
    /// edge of the screen (owner's choice « C », 2026-12-30; 192 before). Never
    /// a vertical measure.
    static let pagePadding: CGFloat = 0
    /// The page column from the EDGE OF THE SCREEN, for what is laid out there:
    /// a view that ignores the safe area, a frame in window coordinates.
    static let screenPagePadding: CGFloat = overscan + pagePadding

    /// The account avatar left of the top tab bar (`TVAccountAvatarButton`):
    /// its diameter, and the top inset that centres it on the native bar
    /// (measured on the Apple TV 4K simulator, tvOS 27).
    static let accountAvatarSize: CGFloat = 64
    static let accountAvatarTop: CGFloat = 47

    // MARK: Heroes

    /// Hero of the TV tab. Home, Films and Séries have their own,
    /// `homeHeroHeight`.
    static let heroHeight: CGFloat = 820

    /// The canvas: tvOS always lays out 1920 × 1080 points.
    static let screenSize = CGSize(width: 1920, height: 1080)
    /// What the top tab bar takes above every tab's scroll content (constant,
    /// see the pill RULE in docs/rules/home.md).
    static let tabBarInset: CGFloat = 157

    /// The tab's content column, inside the overscan margins.
    static let contentWidth: CGFloat = screenSize.width - 2 * overscan

    /// Home's hero (owner's choice « B », 2026-12-21) at its tallest: its text
    /// and buttons take only this much, so the WHOLE first row shows below it
    /// on opening — `HomeHeroGeometry.heroHeight` shrinks it for a taller row.
    /// Its backdrop is not bound to it: the image fills the screen.
    static let homeHeroHeight: CGFloat = 476
    static let homeHeroMinHeight: CGFloat = 360
    /// What the count, the sort and « Filtres » take at the top right of the
    /// hero of Films and Séries, their gap below included.
    static let heroControlsHeight: CGFloat = 96
    /// Where the first row ends at the lowest.
    static let homeFirstRowBottom: CGFloat = 1076
    /// Foot of the hero to the buttons, and the buttons to the text above.
    static let homeHeroButtonsBottom: CGFloat = 76
    static let homeHeroButtonsGap: CGFloat = 26
    /// The text stays on the shaded side of the image (the shade is gone at
    /// two thirds of the width).
    static let homeHeroTextMaxWidth: CGFloat = 1000
    static let homeHeroOverviewMaxWidth: CGFloat = 760
    /// Caps the hero synopsis so it reads as a teaser, not a paragraph.
    static let heroOverviewMaxWidth: CGFloat = 600
    /// The TV hero's channel plate (`LiveChannelHeroPlate`, a programme
    /// without an image): its tallest, and its top — clear of the tab bar
    /// (the account avatar ends at `accountAvatarTop` + its 64 pt).
    static let liveHeroPlateMaxHeight: CGFloat = 300
    static let liveHeroPlateTop: CGFloat = 120
    /// Foot of the TV hero to its buttons.
    static let liveHeroButtonsBottom: CGFloat = 144

    // MARK: Cards

    /// 2:3 poster in a horizontal rail.
    static let posterCardWidth: CGFloat = 200
    /// 16:9 card (Continue Watching, Next Up, Watching Now).
    static let wideCardWidth: CGFloat = 400
    /// Filmography card on the person page — wider than a rail poster because
    /// the page carries only two rows.
    static let filmographyCardWidth: CGFloat = 220
    /// Circular portrait at the top of the person page.
    static let personPortraitSize: CGFloat = 280
    /// The square poster-stack cover heading a playlist's own page.
    static let playlistCoverSide: CGFloat = 320

    // MARK: Season pills (detail fiche)

    /// The season pills' rhythm, shared by the owned pills and Seerr's dashed
    /// ones appended after them (`MediaDetailMissingSeasonPills`) so the two
    /// kinds read as one row: the gap between pills, and a pill's vertical
    /// padding.
    static let seasonPillSpacing: CGFloat = 8
    static let seasonPillVerticalPadding: CGFloat = 8

    // MARK: Pro page (design C, 2026-10-24)

    /// The Gratuit and Pro columns of the comparison table.
    static let proCompareColumnWidth: CGFloat = 150
    /// The window the table's lines scroll in (design E, 2026-10-25), and
    /// the fade at its foot while lines are left below.
    static let proTableWindowHeight: CGFloat = 480
    static let proTableFadeHeight: CGFloat = 170
    /// The purchase panel right of the table, and the gap between them.
    static let proPanelWidth: CGFloat = 560
    static let proPanelGap: CGFloat = 64

    // MARK: Grids

    /// Every 2:3 poster grid in the app: library, search, favourites, watch
    /// history, collections.
    static let gridColumnCount = 7
    /// Horizontal gutter between grid columns. Also the vertical row spacing —
    /// a square rhythm reads as a grid rather than as stacked rows.
    static let gridGutter: CGFloat = 32

    static var posterGridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gridGutter), count: gridColumnCount)
    }

    // MARK: Calls to action

    /// One key of the parental-lock PIN pad. Square, and large enough that the
    /// focus ring of a key never touches its neighbours' — the pad is driven
    /// with a remote, where a mis-focused digit is a wrong PIN.
    static let pinKeySize: CGFloat = 120

    /// Standard button width for a sheet's confirm/dismiss action.
    static let ctaWidth: CGFloat = 240
    /// A hero's Play button — narrower than `ctaWidth` because it sits beside a
    /// second button rather than alone.
    static let heroPlayButtonWidth: CGFloat = 220
    /// The documented Play/Lecture label exception: a bare 28 pt rather than a
    /// `CinemaScale.pt` value, so the primary CTA keeps its weight whatever the
    /// user's font-size setting.
    static let ctaLabelFontSize: CGFloat = 28
    /// One height for every control in the fiche's action row — the Play CTA,
    /// « Depuis le début » and the icon-over-label accessories. They used to
    /// size themselves (≈77 pt for Play, ≈115 pt for an accessory), so the
    /// row's rhythm was set by its secondary controls.
    static let actionRowHeight: CGFloat = 80
    /// Width of one accessory (favourite, watched, playlist…) beside Play.
    /// The same for all, whatever a translation's length; a row holding every
    /// action narrows them, down to the minimum.
    static let accessoryButtonWidth: CGFloat = 150
    static let accessoryButtonMinWidth: CGFloat = 130

    // MARK: Prose

    /// Caps a paragraph's measure. Unbounded, a synopsis ran the full 1920 px —
    /// roughly 200 characters a line, which is unreadable at 3 m.
    static let readingMaxWidth: CGFloat = 1100
    /// Caps a settings-style column (server list, privacy rows, help text) on a
    /// full-screen cover. Wider than `readingMaxWidth` because rows carry a
    /// control at their trailing edge, not just prose.
    static let formMaxWidth: CGFloat = 1400

    // MARK: Title logo

    /// A title logo is sized by HEIGHT, not width: marks vary from a short
    /// wordmark to a long sentence, and pinning the width would make one tower
    /// over the next. The width is only a ceiling for the longest of them.
    static let logoHeight: CGFloat = 160
    static let logoMaxWidth: CGFloat = 700
}
#endif

// MARK: - Scroll-linked motion (iOS)

/// The math of the scroll-linked effects (spec 2026-11-14): the fiche
/// backdrop's parallax, its title fading out, the navigation-bar title that
/// takes over, and the media rows' receding edge cards. Pure, so the views only
/// read it and the numbers are locked by `ScrollMotionTests`.
enum ScrollMotion {
    /// Downward offset of the backdrop for a hero whose top sits at `minY` in
    /// the scroll view: the image moves at (1 − factor) of the content's speed.
    /// No movement while overscrolling at the top.
    nonisolated static func parallaxOffset(minY: CGFloat, factor: CGFloat = 0.45) -> CGFloat {
        minY < 0 ? -minY * factor : 0
    }

    /// How much a hero's picture grows, from its bottom edge, while the page is
    /// pulled down by `minY`: its top stays where it was.
    nonisolated static func stretch(minY: CGFloat, height: CGFloat) -> CGFloat {
        minY > 0 && height > 0 ? (height + minY) / height : 1
    }

    /// The hero text fades out over the LAST `fadeDistance` points before the
    /// hero is gone — the moment `showsBarTitle` takes over.
    nonisolated static func heroTitleOpacity(scrolled: CGFloat, heroHeight: CGFloat, fadeDistance: CGFloat = 90) -> Double {
        Double(max(0, min(1, (heroHeight - scrolled) / fadeDistance)))
    }

    /// The item's name shows in the navigation bar once the hero is gone.
    nonisolated static func showsBarTitle(scrolled: CGFloat, heroHeight: CGFloat) -> Bool {
        heroHeight > 0 && scrolled >= heroHeight
    }

    /// A row card's scale and opacity for a scroll-transition phase (0 = fully
    /// in view, ±1 = at the edge).
    nonisolated static func edgeRecede(phase: Double) -> (scale: CGFloat, opacity: Double) {
        let p = min(1, abs(phase))
        return (1 - 0.1 * CGFloat(p), 1 - 0.45 * p)
    }
}
