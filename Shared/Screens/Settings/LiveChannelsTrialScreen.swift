import SwiftUI
import CinemaxKit

/// Réglages → Debug → « Chaînes (essai) »: the server's live TV channels, each
/// row playing its channel — the first way into channel playback, before the
/// real « TV en direct » tab exists. Debug category only, both platforms.
///
/// A standalone `View` with its own `@Environment` properties: on iOS it is a
/// pushed destination, where an extension of `SettingsScreen` would never
/// redraw (root RULE). On tvOS it is a full-screen cover wearing the one cover
/// chrome (header + accent Done + `.focusSection()`, Menu closes it); the Done
/// button is the focusable of the loading / error / empty states.
///
/// The rows sit in a plain `VStack` (no lazy container: a handful of channels,
/// and the iOS `PlayLink` is a `NavigationLink`). Each one carries the channel
/// zapping (`LiveChannelNavigation`) and a provider that re-fetches the list.
struct LiveChannelsTrialScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(ThemeManager.self) private var themeManager
    #if os(tvOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    private enum Phase {
        case loading
        case failed
        case loaded([LiveChannel], [String: LiveChannelNavigationResult])
    }

    @State private var phase: Phase = .loading
    @State private var hasLoaded = false

    var body: some View {
        chrome
            .task {
                guard !hasLoaded else { return }
                await load()
            }
    }

    // MARK: - Chrome

    #if os(tvOS)
    private var chrome: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            VStack(spacing: 0) {
                tvHeader
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onExitCommand { dismiss() }
    }

    private var tvHeader: some View {
        HStack(alignment: .center) {
            Text(loc.localized("settings.debug.liveChannels"))
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)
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
    #else
    private var chrome: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(loc.localized("settings.debug.liveChannels"))
            .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            LoadingStateView()
        case .failed:
            ErrorStateView(message: loc.localized("error.generic"), retryTitle: loc.localized("action.retry")) {
                Task { await load() }
            }
        case .loaded(let channels, _) where channels.isEmpty:
            EmptyStateView(
                systemImage: "tv",
                title: loc.localized("settings.debug.liveChannels.empty.title"),
                subtitle: loc.localized("settings.debug.liveChannels.empty.subtitle")
            )
        case .loaded(let channels, let navigation):
            list(channels, navigation: navigation)
        }
    }

    private func list(_ channels: [LiveChannel], navigation: [String: LiveChannelNavigationResult]) -> some View {
        let provider = channelProvider()
        return ScrollView {
            #if os(tvOS)
            VStack(spacing: CinemaSpacing.spacing3) {
                ForEach(channels) { channel in
                    playLink(channel, navigation: navigation[channel.id] ?? .empty, provider: provider)
                        .buttonStyle(TVFilterRowButtonStyle(accent: themeManager.accent))
                        .focusEffectDisabled()
                        .hoverEffectDisabled()
                }
            }
            .padding(.horizontal, CinemaTVLayout.pagePadding)
            .padding(.vertical, CinemaSpacing.spacing4)
            #else
            VStack(spacing: 0) {
                ForEach(Array(channels.enumerated()), id: \.element.id) { index, channel in
                    if index > 0 { iOSSettingsDivider }
                    playLink(channel, navigation: navigation[channel.id] ?? .empty, provider: provider)
                        .buttonStyle(.plain)
                }
            }
            .glassPanel(cornerRadius: CinemaRadius.extraLarge)
            .padding(.horizontal, CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing4)
            #endif
        }
    }

    private func playLink(
        _ channel: LiveChannel, navigation: LiveChannelNavigationResult, provider: @escaping LiveChannelProvider
    ) -> some View {
        PlayLink(
            itemId: channel.id,
            title: LiveChannelNavigation.title(for: channel),
            previousEpisode: navigation.previous,
            nextEpisode: navigation.next,
            episodeNavigator: navigation.navigator,
            liveChannels: provider
        ) {
            row(channel)
        }
    }

    // MARK: - Row

    /// Number · name · the programme on air now (or nothing).
    private func row(_ channel: LiveChannel) -> some View {
        HStack(spacing: CinemaSpacing.spacing3) {
            Text(channel.number ?? "")
                .font(numberFont)
                .monospacedDigit()
                .foregroundStyle(themeManager.accent)
                .frame(minWidth: numberWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                Text(channel.name)
                    .font(nameFont)
                    .foregroundStyle(CinemaColor.onSurface)
                if let program = channel.programTitle, !program.isEmpty {
                    Text(program)
                        .font(programFont)
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: CinemaSpacing.spacing2)
            Image(systemName: "play.fill")
                .font(programFont)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .accessibilityHidden(true)
        }
        #if os(tvOS)
        .padding(.horizontal, CinemaSpacing.spacing5)
        .padding(.vertical, CinemaSpacing.spacing4)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
        #else
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        #endif
        .contentShape(Rectangle())
    }

    #if os(tvOS)
    private var numberFont: Font { .system(size: CinemaScale.pt(20), weight: .semibold) }
    private var nameFont: Font { .system(size: CinemaScale.pt(20), weight: .medium) }
    private var programFont: Font { .system(size: CinemaScale.pt(16), weight: .regular) }
    private var numberWidth: CGFloat { CinemaScale.pt(56) }
    #else
    private var numberFont: Font { CinemaFont.dynamicLabel(.large) }
    private var nameFont: Font { CinemaFont.dynamicLabel(.large) }
    private var programFont: Font { CinemaFont.dynamicLabel(.small) }
    private var numberWidth: CGFloat { CinemaScale.pt(36) }
    #endif

    // MARK: - Data

    private func load() async {
        guard let userId = appState.currentUserId else {
            phase = .failed
            return
        }
        phase = .loading
        do {
            let channels = try await appState.apiClient.getLiveTvChannels(userId: userId)
            var navigation: [String: LiveChannelNavigationResult] = [:]
            for channel in channels {
                navigation[channel.id] = LiveChannelNavigation.build(for: channel.id, in: channels)
            }
            phase = .loaded(channels, navigation)
            hasLoaded = true
        } catch {
            phase = .failed
        }
    }

    /// The list a live player re-reads (the HUD, the « Chaînes » panel). An
    /// error reads as an empty list: the player keeps what it has.
    private func channelProvider() -> LiveChannelProvider {
        let api = appState.apiClient
        guard let userId = appState.currentUserId else { return { [] } }
        return { (try? await api.getLiveTvChannels(userId: userId)) ?? [] }
    }
}
