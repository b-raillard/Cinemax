import SwiftUI
import CinemaxKit
import JellyfinAPI

@MainActor @Observable
final class SeasonCollectionViewModel {
    private(set) var items: [BaseItemDto] = []
    private(set) var isLoading = true
    @ObservationIgnored private var loads = ContentLoads()

    func load(_ row: SeasonRow, using appState: AppState) async {
        guard let userId = appState.currentUserId else { return }
        let pass = loads.begin(ContentScope(appState))
        if pass.replacesAnother { items = [] }
        isLoading = true
        do {
            let answer = try await SeasonRowLoader.items(
                for: row, limit: SeasonRowLoader.fullLimit, userId: userId, appState: appState)
            finish(loads.verdict(of: pass, now: ContentScope(appState)), with: answer)
        } catch {
            finish(loads.verdict(of: pass, failure: error, now: ContentScope(appState)), with: [])
        }
    }

    private func finish(_ verdict: ContentLoads.Verdict, with answer: [BaseItemDto]) {
        switch verdict {
        case .drop: return
        case .keep: break
        case .show, .clear, .fail: items = verdict == .show ? answer : []
        }
        isLoading = false
    }
}

/// Every title of the season's Home row (« Tout voir »), films and series
/// together, in the row's order. Pushed onto Home's stack; the list is small
/// enough to load in one go (`SeasonRowLoader.fullLimit`).
struct SeasonCollectionScreen: View {
    let row: SeasonRow
    let title: String

    @Environment(AppState.self) private var appState
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.seasonID) private var seasonID
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var viewModel = SeasonCollectionViewModel()

    var body: some View {
        ZStack {
            SeasonalBackdrop().ignoresSafeArea()
            content.serverAbsenceSign(hasContent: !viewModel.items.isEmpty)
        }
        #if os(iOS)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // The title is drawn in the season's face just below; the bar keeps
        // the name (back-button menu, VoiceOver) without printing it twice.
        .toolbar {
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }
        }
        #endif
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .cinemaxShouldRefreshCatalogue)) { _ in
            Task { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.items.isEmpty {
            LoadingStateView()
        } else if viewModel.items.isEmpty {
            ErrorStateView(message: loc.localized("error.generic"), retryTitle: loc.localized("action.retry")) {
                Task { await load() }
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollView {
            Text(title)
                .accessibilityAddTraits(.isHeader)
                .font(SeasonalTypography.titleFont(for: SeasonalThemeCatalogue.theme(id: seasonID), size: CinemaScale.pt(40))
                      ?? CinemaFont.display(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, gridPadding)
                .padding(.top, CinemaSpacing.spacing5)

            LazyVGrid(columns: columns, spacing: gridSpacing) {
                ForEach(viewModel.items, id: \.id) { item in
                    LibraryPosterCard(item: item, itemType: item.type ?? .movie)
                }
            }
            .padding(.horizontal, gridPadding)
            .padding(.top, CinemaSpacing.spacing3)

            Spacer(minLength: 80)
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
        #if os(iOS)
        .refreshable { await load() }
        #endif
    }

    private func load() async { await viewModel.load(row, using: appState) }

    private var columns: [GridItem] {
        #if os(tvOS)
        CinemaTVLayout.posterGridColumns
        #else
        AdaptiveLayout.posterGridColumns(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }

    private var gridSpacing: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.gridGutter
        #else
        20
        #endif
    }

    private var gridPadding: CGFloat {
        #if os(tvOS)
        CinemaTVLayout.pagePadding
        #else
        AdaptiveLayout.horizontalPadding(for: AdaptiveLayout.form(horizontalSizeClass: sizeClass))
        #endif
    }
}
