import CinemaxKit
import JellyfinAPI
import SwiftUI

/// « Chercher des sous-titres » (page of a film or an episode): the language,
/// one search per press, then what the server's providers hold. Choosing a
/// result hands it to `SubtitleDownloadCenter`, which outlives this sheet.
struct SubtitleSearchSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var model: SubtitleSearchModel
    #if os(tvOS)
    @State private var showsLanguages = false
    #endif

    private let downloads = SubtitleDownloadCenter.shared
    private var target: SubtitleSearchTarget { model.target }

    init(target: SubtitleSearchTarget, defaultLanguage: String, locale: Locale) {
        _model = State(initialValue: SubtitleSearchModel(target: target, defaultLanguage: defaultLanguage, locale: locale))
    }

    var body: some View {
        chrome
            .task { await model.loadLanguages(api: appState.apiClient, locale: loc.locale) }
            .onAppear {
                downloads.clearOutcome(of: target)
                downloads.fileOnScreen = target.id
            }
            .onDisappear { if downloads.fileOnScreen == target.id { downloads.fileOnScreen = nil } }
            .onChange(of: downloads.phases[target.id]) { _, phase in
                if phase == .added { dismiss() }
                if case .failed(_, let message) = phase { AccessibilityNotification.Announcement(message).post() }
            }
    }

    @ViewBuilder
    private var chrome: some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text(loc.localized("subtitles.search.action"))
                    .font(CinemaFont.headline(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                Spacer(minLength: CinemaSpacing.spacing6)
                CinemaButton(title: loc.localized("action.done"), style: .accent) { dismiss() }
                    .frame(width: CinemaTVLayout.ctaWidth)
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)
            .padding(.top, CinemaSpacing.spacing8)
            .padding(.bottom, CinemaSpacing.spacing5)
            .focusSection()

            ScrollView {
                content
                    .padding(.horizontal, CinemaTVLayout.pagePadding)
                    .padding(.bottom, CinemaSpacing.spacing8)
            }
            .focusSection()
        }
        .background(CinemaColor.surface.ignoresSafeArea())
        .tvCoverColorScheme()
        .onExitCommand { dismiss() }
        #else
        NavigationStack {
            ScrollView {
                content.padding(CinemaSpacing.spacing4)
            }
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(loc.localized("subtitles.search.action"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc.localized("action.done")) { dismiss() }
                        .tint(themeManager.accent)
                }
            }
        }
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text([target.title, target.versionName].compactMap { $0 }.joined(separator: " · "))
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(CinemaColor.onSurface)
                Text(presentTracks)
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
            .accessibilityElement(children: .combine)

            languagePicker
            searchButton

            Text(loc.localized("subtitles.search.shared"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)

            outcome
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var presentTracks: String {
        let names = SubtitleSearchPolicy.present(target.tracks).map { entry in
            let name = entry.key.flatMap { SubtitleSearchPolicy.name(ofLanguage: $0, locale: loc.locale) }
                ?? loc.localized("subtitles.search.present.unknown")
            return entry.isForcedOnly ? loc.localized("subtitles.search.present.forced", name) : name
        }
        return names.isEmpty
            ? loc.localized("subtitles.search.present.none")
            : loc.localized("subtitles.search.present", names.joined(separator: ", "))
    }

    // MARK: - Language and search

    /// Side by side, or one under the other at the accessibility text sizes,
    /// where a sliver of width would break the words.
    private var rowLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: CinemaSpacing.spacing3))
            : AnyLayout(HStackLayout(spacing: CinemaSpacing.spacing3))
    }

    private var languageRow: some View {
        rowLayout {
            Text(loc.localized("subtitles.search.language"))
                .foregroundStyle(CinemaColor.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: CinemaSpacing.spacing3) {
                Text(model.language?.name ?? "")
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Image(systemName: "chevron.up.chevron.down")
                    .foregroundStyle(themeManager.accent)
                    .accessibilityHidden(true)
            }
        }
        .font(CinemaFont.dynamicLabel(.large))
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        .background(CinemaColor.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: CinemaRadius.large))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var languagePicker: some View {
        #if os(tvOS)
        Button { showsLanguages = true } label: { languageRow }
            .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
            .focusEffectDisabled()
            .hoverEffectDisabled()
            .fullScreenCover(isPresented: $showsLanguages) {
                LanguageTVOptionList(
                    title: loc.localized("subtitles.search.language"),
                    options: model.languages.map { ($0.id, $0.name) },
                    selectedCode: model.selected
                ) { model.select($0) }
                .environment(themeManager)
                .environment(loc)
            }
        #else
        Menu {
            Picker(loc.localized("subtitles.search.language"), selection: Binding(
                get: { model.selected }, set: { model.select($0) }
            )) {
                ForEach(model.languages) { Text($0.name).tag($0.id) }
            }
        } label: {
            languageRow
        }
        .buttonStyle(.plain)
        #endif
    }

    /// Never disabled while it works: on the Apple TV the focus is on it.
    private var searchButton: some View {
        CinemaButton(title: loc.localized("subtitles.search.run"), style: .accent, icon: "magnifyingglass",
                     isLoading: model.phase == .searching) {
            model.search(api: appState.apiClient, loc: loc)
        }
        .accessibilityLabel(loc.localized("subtitles.search.run"))
        #if os(tvOS)
        .frame(width: CinemaTVLayout.ctaWidth)
        #endif
    }

    // MARK: - Results

    @ViewBuilder
    private var outcome: some View {
        // On its own row while that row is listed, here once it is not.
        if let phase = downloads.phases[target.id], !isListed(phase.subtitleId) { downloadStatus(phase) }

        switch model.phase {
        case .idle, .searching:
            EmptyView()
        case .failed(let message):
            status(message, icon: "exclamationmark.triangle", color: CinemaColor.error)
        case .results(let results) where results.isEmpty:
            EmptyStateView(
                systemImage: "captions.bubble",
                title: loc.localized("subtitles.search.empty.title"),
                subtitle: loc.localized("subtitles.search.empty.subtitle")
            )
        case .results(let results):
            VStack(spacing: CinemaSpacing.spacing3) {
                ForEach(results, id: \.id) { resultRow($0) }
            }
        }
    }

    private func isListed(_ subtitleId: String?) -> Bool {
        guard case .results(let results) = model.phase else { return false }
        return results.contains { $0.id == subtitleId }
    }

    @ViewBuilder
    private func downloadStatus(_ phase: SubtitleDownloadCenter.Phase) -> some View {
        switch phase {
        case .working:
            status(loc.localized("subtitles.search.working"), icon: "clock", color: CinemaColor.onSurface)
        case .failed(_, let message):
            status(message, icon: "exclamationmark.triangle", color: CinemaColor.error)
        case .added:
            EmptyView()
        }
    }

    private func status(_ message: String, icon: String, color: Color) -> some View {
        Label(message, systemImage: icon)
            .font(CinemaFont.dynamicLabel(.medium))
            .foregroundStyle(color)
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func resultRow(_ result: RemoteSubtitleInfo) -> some View {
        let button = Button { pick(result) } label: { resultLabel(result) }
            .accessibilityHint(loc.localized("subtitles.search.pick.hint"))
        #if os(tvOS)
        button.buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
            .focusEffectDisabled()
            .hoverEffectDisabled()
        #else
        button.buttonStyle(.plain)
        #endif
    }

    private func resultLabel(_ result: RemoteSubtitleInfo) -> some View {
        let name = result.name ?? ""
        let phase = downloads.phases[target.id].flatMap { $0.subtitleId == result.id ? $0 : nil }
        return rowLayout {
            VStack(alignment: .leading, spacing: 4) {
                Text(name.isEmpty ? loc.localized("subtitles.search.untitled") : name)
                    .font(CinemaFont.dynamicBody)
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                if result.isHashMatch == true {
                    Label(loc.localized("subtitles.search.exact"), systemImage: "checkmark.seal.fill")
                        .foregroundStyle(themeManager.accent)
                }
                ForEach([details(result), notes(result)].filter { !$0.isEmpty }, id: \.self) {
                    Text($0).foregroundStyle(CinemaColor.onSurfaceVariant)
                }
                if let phase { downloadStatus(phase) }
            }
            .font(CinemaFont.dynamicLabel(.medium))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if case .working = phase {
                ProgressView().tint(themeManager.accent)
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: CinemaScale.pt(22), weight: .semibold))
                    .foregroundStyle(themeManager.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(CinemaSpacing.spacing4)
        .background(CinemaColor.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: CinemaRadius.large))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// « Open Subtitles · SRT · 1 240 téléchargements ».
    private func details(_ result: RemoteSubtitleInfo) -> String {
        [result.providerName, result.format?.uppercased(),
         result.downloadCount.map {
             loc.localized(loc.pluralKey("subtitles.search.downloads", $0), $0.formatted(.number.locale(Locale(identifier: loc.languageCode))))
         }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func notes(_ result: RemoteSubtitleInfo) -> String {
        [(result.isHearingImpaired, "subtitles.search.hearingImpaired"),
         (result.isForced, "subtitles.search.forcedOnly"),
         (result.isMachineTranslated == true || result.isAiTranslated == true, "subtitles.search.machine")]
            .filter { $0.0 == true }.map { loc.localized($0.1) }.joined(separator: " · ")
    }

    private func pick(_ result: RemoteSubtitleInfo) {
        guard let id = result.id, let userId = appState.currentUserId else { return }
        let account = appState.activeAccountKey
        downloads.start(
            id, for: target,
            session: .init(api: appState.apiClient, userId: userId) { [appState] in appState.activeAccountKey == account },
            loc: loc, toast: toast
        )
    }
}

/// A bottom sheet on iOS, a full-screen cover on tvOS, with the environment a
/// presentation does not reliably inherit. On the SCREEN, never on the iPad's
/// stage, whose dark look a sheet would take.
struct SubtitleSearchPresentation: ViewModifier {
    @Binding var target: SubtitleSearchTarget?
    let appState: AppState
    let themeManager: ThemeManager
    let loc: LocalizationManager
    let toast: ToastCenter

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.fullScreenCover(item: $target) { sheet($0) }
        #else
        content.sheet(item: $target) { sheet($0) }
        #endif
    }

    private func sheet(_ target: SubtitleSearchTarget) -> some View {
        SubtitleSearchSheet(
            target: target,
            defaultLanguage: SubtitleSearchPolicy.defaultLanguage(
                account: appState.currentUser?.configuration?.subtitleLanguagePreference, app: loc.languageCode),
            locale: loc.locale
        )
        .environment(appState)
        .environment(themeManager)
        .environment(loc)
        .environment(toast)
    }
}
