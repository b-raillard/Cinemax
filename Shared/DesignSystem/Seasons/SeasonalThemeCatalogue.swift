import Foundation

/// Every season the app knows. DATA, not code — like `WhatsNewCatalogue`.
enum SeasonalThemeCatalogue {
    /// TMDb's Horror genre in the three metadata languages the app ships in —
    /// Halloween's genre, and what « Films de Noël » leaves out.
    static let horrorGenres = ["Horror", "Horreur", "Épouvante-horreur", "Épouvante"]

    /// « Nuit d'Halloween » — the design canvas « Cinemax — Logo & Halloween ».
    /// Derived tokens (not on the canvas) are marked; their contrast is locked
    /// by `SeasonalThemePolicyTests`.
    static let halloween = SeasonalTheme(
        id: "halloween",
        nameKey: "season.halloween.name",
        window: SeasonWindow(start: MonthDay(month: 10, day: 1), end: MonthDay(month: 11, day: 2)),
        dark: SeasonPalette(
            surface: 0x0C0A10,                 // Nuit
            surfaceContainerLowest: 0x07060A,  // derived
            surfaceContainerLow: 0x15111C,     // Crypte
            surfaceContainer: 0x1D1726,        // Caveau
            surfaceContainerHigh: 0x262033,    // Tombe
            surfaceContainerHighest: 0x2E2740, // derived
            surfaceVariant: 0x2E2740,          // derived
            onSurface: 0xF1E9E0,               // Parchemin
            onSurfaceVariant: 0xB3A8B8,        // Cendre
            onSurfaceMuted: 0x9A90A2,          // derived
            outline: 0x7A6F84,                 // derived (strokes only)
            outlineVariant: 0x4A4058           // derived (strokes only)
        ),
        light: nil,
        accent: AccentOption.Palette(
            accentLight: 0xA84508, accentDark: 0xFF7A1A,     // Citrouille
            containerLight: 0xE06A1A, containerDark: 0xE06A1A,
            dimLight: 0x8A3806, dimDark: 0xCC5500,
            onAccentLight: 0xFFFFFF, onAccentDark: 0x1A0D05
        ),
        // Fraunces 1.000, static 72 pt optical size, Black Italic (OFL).
        titleFont: SeasonFont(postScriptName: "Fraunces72pt-BlackItalic", fileName: "Fraunces-BlackItalic.ttf"),
        ambiance: [.bats, .pumpkins, .focusGlow],
        row: SeasonRow(
            titleKey: "season.halloween.row",
            genreCandidates: horrorGenres,
            tagCandidates: ["halloween", "haunted house", "vampire", "zombie", "gothic"]
        ),
        backdrop: .nightSky
    )

    /// « Givre » — the artifact « Noël JellyGlass » (theme Givre, chosen by the
    /// owner on 2026-11-20, replacing « Sapin de Noël »): a film watched
    /// through a frosted window while it snows outside. Night blue and frost
    /// blue, swapping with the mode; engraved serif capitals; frost in the corners and on the heroes'
    /// edges, snow. The window wraps the New Year, to Epiphany.
    static let christmas = SeasonalTheme(
        id: "christmas",
        nameKey: "season.christmas.name",
        window: SeasonWindow(start: MonthDay(month: 11, day: 25), end: MonthDay(month: 1, day: 6)),
        // TWO colours that swap with the mode (owner, 2026-11-20: « bleu clair
        // givré et bleu nuit … en alternant les couleurs »): Bleu nuit
        // #0B1A2E is the night ground and the day's ink and buttons; Bleu
        // givré #CFE2F5 is the day ground and the night's ink and buttons.
        // Every other tone is a step of one of the two (13.2:1 between them).
        dark: SeasonPalette(
            surface: 0x0B1A2E,                 // Bleu nuit
            surfaceContainerLowest: 0x07121F,
            surfaceContainerLow: 0x112238,
            surfaceContainer: 0x172B44,
            surfaceContainerHigh: 0x1E3552,
            surfaceContainerHighest: 0x274162,
            surfaceVariant: 0x274162,
            onSurface: 0xCFE2F5,               // Bleu givré
            onSurfaceVariant: 0xA9C2DD,
            onSurfaceMuted: 0x93ADCA,
            outline: 0x5F7896,                 // strokes only
            outlineVariant: 0x2E4664           // strokes only
        ),
        // Never a white page (owner, 2026-11-20, « ne le laisse pas blanc »).
        // Panels and cards are SNOW on the frost-blue ground (lighter than
        // it, not deeper): frosted white glass rather than grey-blue slabs.
        // `surfaceContainerLowest` is the exception, a step DEEPER: it is a
        // page ground too (Réglages' landing), which must never turn white.
        light: SeasonPalette(
            surface: 0xCFE2F5,                 // Bleu givré
            surfaceContainerLowest: 0xC6DBF1,
            surfaceContainerLow: 0xEDF4FC,
            surfaceContainer: 0xE5EFFA,
            surfaceContainerHigh: 0xDEEBF8,
            surfaceContainerHighest: 0xD6E6F6,
            surfaceVariant: 0xDEEBF8,
            onSurface: 0x0B1A2E,               // Bleu nuit
            onSurfaceVariant: 0x243A57,
            onSurfaceMuted: 0x30486A,
            outline: 0x7891B0,                 // strokes only
            outlineVariant: 0x9CB6D3           // strokes only
        ),
        // The buttons take the OTHER colour: frost on night, night on frost.
        accent: AccentOption.Palette(
            accentLight: 0x0B1A2E, accentDark: 0xCFE2F5,
            containerLight: 0x0B1A2E, containerDark: 0xCFE2F5,
            dimLight: 0x1B2F4C, dimDark: 0xA9C2DD,
            onAccentLight: 0xCFE2F5, onAccentDark: 0x0B1A2E,
            containerLabelLight: 0xCFE2F5, containerLabelDark: 0x0B1A2E
        ),
        titleFont: SeasonFont(
            postScriptName: "CormorantGaramond-Bold", fileName: "CormorantGaramond-Bold.ttf",
            uppercase: true, tracking: 0.08, sizeScale: 1.2, capitalFigures: true
        ),
        ambiance: [.snow, .focusGlow],
        // « Films de Noël » (owner, 2026-11-30 — was « Noël en famille »,
        // which kept Violent Night out): TMDb has no Christmas genre, so the
        // row is the keyword `christmas` (read on TMDb for 34 titles,
        // 2026-11-20: 21 of the 22 expected ones), read on the device, since
        // TMDb also hands it to the 7 Harry Potter films and Iron Man 3 (the
        // NAS, 2026-11-30). Kept: no horror (Silent Night, Deadly Night,
        // Krampus, Gremlins) AND one more sign — a family genre, another
        // Christmas tag (`saving christmas`, `christmas tree`, `holiday`,
        // `santa claus` — Violent Night, Hawkeye), or Christmas in the title
        // (« Un Noël à Ashford »). 7 of the NAS's 16 hits, the right 7.
        // `holiday` alone, without `christmas`, brings in Thanksgiving and
        // Coco, and `santa claus` alone Taxi 3; Die Hard carries
        // `christmas party` but not `christmas` — the keyword stays required.
        row: SeasonRow(
            titleKey: "season.christmas.row",
            genreCandidates: [],
            filter: SeasonRowFilter(
                keyword: "christmas",
                excludedGenres: horrorGenres,
                signGenres: ["Family", "Familial", "Familie", "Animation", "Kids", "Enfants", "Kinder"],
                signTagFragments: ["christmas", "holiday", "santa", "xmas"],
                titleWords: ["noel", "christmas", "xmas", "weihnacht"]
            )
        ),
        backdrop: .winterSky,
        decor: .frost,
        // « À demander pour Noël »: the same TMDb keyword, asked of Seerr.
        // Vote floor 50, not 300 (owner 2026-11-22, « pas de films de Noël
        // depuis 2024 »): a Christmas film is a few weeks old when its season
        // comes, and none of 2025 reached 300 votes (best: 289) — 50 opens on
        // the November 2026 releases. Older films under 100 votes sit far down
        // the list, which is newest first.
        requestRow: SeasonRequestRow(
            titleKey: "season.christmas.requestRow",
            keywordId: 207_317,
            minimumVotes: 50,
            excludedGenreIds: [27]
        )
    )

    static let all: [SeasonalTheme] = [halloween, christmas]

    private static let byID: [String: SeasonalTheme] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func theme(id: String?) -> SeasonalTheme? {
        id.flatMap { byID[$0] }
    }
}
