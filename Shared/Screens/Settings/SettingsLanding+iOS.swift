#if os(iOS)
import SwiftUI
import CinemaxKit

// MARK: - iOS Layout

extension SettingsScreen {
    /// Drawn in the `NavigationStack` `MainTabView` puts around the tab — never
    /// in one of its own: whatever wraps it, a nested stack pushes on the OUTER
    /// one (measured 2026-12-29, the left column was covered). So with room for
    /// two columns the page is not pushed at all, it is the right column's
    /// content; with less, the list pushes it (`pushedCategory`).
    ///
    /// ONE destination per level: the category here, the Interface sub-page on
    /// the Interface page (`IOSInterfacePage`). Side by side on this view, the
    /// second replaced the first and SwiftUI cleared `selectedCategory` 50 ms
    /// after the push — Back from « Page d'accueil » came out on the list.
    ///
    /// The bar is hidden: the profile card is the account's place here, the
    /// avatar every tab root wears would be a second one, over the rows.
    var iOSLayout: some View {
        @Bindable var nav = settingsNav
        return Group {
            if nav.showsTwoColumns {
                iOSTwoColumns
            } else {
                iOSListPage
            }
        }
        .settingsPageBackground()
        .reportsSettingsWidth()
        // Unseen, but it names the pushed page's back button.
        .navigationTitle(loc.localized("tab.settings"))
        .toolbar(.hidden, for: .navigationBar)
        .task { await probeQuickConnect() }
        .onAppear { rateAppURL = AppUpdateChecker.rateAppURL() }
        .navigationDestination(item: $nav.pushedCategory) { category in
            settingsDetailView(for: category)
                .reportsSettingsWidth()
        }
    }

    private var iOSListPage: some View {
        ScrollView(showsIndicators: false) {
            iOSList(inSidebar: false)
                .padding(.horizontal, CinemaSpacing.spacing3)
                .settingsReadableWidth()
        }
        .modifier(SettingsWindowControlsReader())
    }

    // MARK: Two columns

    private var iOSTwoColumns: some View {
        let category = SettingsLayoutPolicy.columnCategory(selected: selectedCategory)
        return HStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                iOSList(inSidebar: true)
                    .padding(.horizontal, CinemaSpacing.spacing3)
            }
            .containerRelativeFrame(.horizontal) { width, _ in SettingsLayoutPolicy.sidebarWidth(for: width) }
            .background(CinemaColor.surfaceContainer.opacity(0.6).ignoresSafeArea())

            iOSColumn(category)
                .frame(maxWidth: .infinity)
        }
    }

    private func iOSColumn(_ category: SettingsCategory) -> some View {
        let sub = category == .interface ? selectedInterfaceSub : nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: CinemaSpacing.spacing2) {
                if sub != nil {
                    Button { selectedInterfaceSub = nil } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: CinemaScale.pt(17), weight: .semibold))
                            .foregroundStyle(themeManager.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(category.localizedName(loc))
                    .padding(.leading, -CinemaSpacing.spacing2)
                }
                Text(sub?.localizedName(loc) ?? category.localizedName(loc))
                    .font(CinemaFont.dynamicSystem(24, weight: .bold, relativeTo: .title2))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, CinemaSpacing.spacing3 + CinemaSpacing.spacing1)
            .padding(.top, CinemaSpacing.spacing3)
            .padding(.bottom, CinemaSpacing.spacing2)

            Group {
                if let sub {
                    iOSInterfaceSubDetailView(for: sub)
                } else {
                    settingsDetailView(for: category)
                }
            }
            .environment(\.settingsInColumn, true)
            // Another page, scrolled to its top, with its own state.
            .id("\(category.rawValue).\(sub?.rawValue ?? "")")
        }
        .settingsReadableWidth()
    }

    // MARK: The list

    /// The whole of Réglages, the same rows in both layouts: the title, the
    /// profile card (« Compte »), the categories, then the app itself.
    private func iOSList(inSidebar: Bool) -> some View {
        VStack(alignment: .leading, spacing: inSidebar ? CinemaSpacing.spacing3 : 18) {
            SettingsRootTitle(font: CinemaFont.dynamicSystem(inSidebar ? 28 : 34, weight: .bold, relativeTo: .largeTitle))

            iOSSet(inSidebar: inSidebar) {
                iOSProfileRow(inSidebar: inSidebar)
                if let look = headerTierLook {
                    iOSSetDivider(inSidebar: inSidebar)
                    iOSCategoryRow(.pro, inSidebar: inSidebar) { SettingsStateText(look.tier.name(loc)) }
                }
            }

            ForEach(SettingsListGroups.groups(of: iOSVisibleCategories), id: \.first) { group in
                iOSSet(inSidebar: inSidebar) {
                    ForEach(group) { category in
                        iOSCategoryRow(category, inSidebar: inSidebar) { iOSCategoryState(category) }
                        if category != group.last { iOSSetDivider(inSidebar: inSidebar) }
                    }
                }
            }

            iOSSet(inSidebar: inSidebar) { iOSAboutRows(inSidebar: inSidebar) }

            Text("JellyGlass \(appVersion)")
                .font(CinemaFont.dynamicLabel(.small))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(loc.localized("settings.version", appVersion))
                .padding(.bottom, CinemaSpacing.spacing5)
        }
    }

    private var iOSVisibleCategories: [SettingsCategory] {
        SettingsCategory.visibleCases(isAdmin: appState.isAdministrator, isTVOS: false,
                                      showsDebug: showsDebugCategory, showsRequests: showsRequestsCategory,
                                      showsLiveTV: showsLiveTVCategory)
    }

    /// A card on the page; bare rows in the left column, whose panel is the card.
    @ViewBuilder
    private func iOSSet<Rows: View>(inSidebar: Bool, @ViewBuilder rows: () -> Rows) -> some View {
        if inSidebar {
            VStack(spacing: 2) { rows() }
        } else {
            VStack(spacing: 0) { rows() }.settingsGroup()
        }
    }

    @ViewBuilder
    private func iOSSetDivider(inSidebar: Bool) -> some View {
        if !inSidebar { iOSSettingsDivider }
    }

    private func iOSIsSelected(_ category: SettingsCategory, inSidebar: Bool) -> Bool {
        inSidebar && SettingsLayoutPolicy.columnCategory(selected: selectedCategory) == category
    }

    private func iOSProfileRow(inSidebar: Bool) -> some View {
        let isSelected = iOSIsSelected(.account, inSidebar: inSidebar)
        return Button { settingsNav.open(.account) } label: {
            HStack(spacing: 0) {
                SettingsProfileLabel(detail: .server, tier: headerTierLook, avatarSize: inSidebar ? 44 : 52)
                if !inSidebar {
                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurfaceVariant.opacity(0.6))
                        .padding(.leading, CinemaSpacing.spacing2)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, inSidebar ? CinemaSpacing.spacing2 : CinemaSpacing.spacing3)
            .padding(.vertical, CinemaSpacing.spacing2)
            .frame(minHeight: inSidebar ? 64 : 78)
            .contentShape(Rectangle())
            .modifier(SidebarSelection(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(SettingsCategory.account.localizedName(loc))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func iOSCategoryState(_ category: SettingsCategory) -> some View {
        switch category {
        case .appearance:
            SettingsStateText(category.shortSubtitle(loc, themeManager: themeManager) ?? "")
        case .liveTV:
            SettingsStateText(loc.localized("settings.liveTv.beta"))
        case .server:
            SettingsServerState()
        case .requests:
            if let pending = pendingBadgeLabel { SettingsCountBadge(label: pending) }
        default:
            EmptyView()
        }
    }

    /// A Pro category a free user still sees is badged: the tap opens the Pro
    /// sheet instead of the page.
    private func iOSCategoryRow<State: View>(_ category: SettingsCategory, inSidebar: Bool,
                                             @ViewBuilder state: () -> State) -> some View {
        let isLocked = category.proFeature.map { proAccess?.allows($0) == false } ?? false
        let isSelected = iOSIsSelected(category, inSidebar: inSidebar)
        return Button {
            if let feature = category.proFeature, proAccess?.admit(feature) == false { return }
            settingsNav.open(category)
        } label: {
            SettingsListRow(icon: category.icon, title: category.shortName(loc) ?? category.localizedName(loc),
                            chevron: isLocked || inSidebar ? nil : "chevron.right") {
                if isLocked { ProBadge() } else { state() }
            }
            .modifier(SidebarSelection(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(category.localizedName(loc))
        .accessibilityValue(iOSSpokenState(category, isLocked: isLocked))
        .accessibilityHint(isLocked ? loc.localized("pro.locked.hint") : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func iOSSpokenState(_ category: SettingsCategory, isLocked: Bool) -> String {
        if isLocked { return loc.localized("pro.badge") }
        return switch category {
        case .pro: headerTierLook?.tier.name(loc) ?? ""
        case .appearance: category.shortSubtitle(loc, themeManager: themeManager) ?? ""
        case .requests: pendingBadgeValue
        case .server: loc.localized(network.isOnline ? "settings.state.online" : "server.offline")
        default: ""
        }
    }

    // MARK: The app itself

    /// « Noter JellyGlass » (absent while `rateAppURL` is `nil`, see
    /// `AppUpdateChecker.rateAppURL`; the automatic request after a few films
    /// stays `ReviewPromptTracker`'s), this device's name, the licences.
    @ViewBuilder
    private func iOSAboutRows(inSidebar: Bool) -> some View {
        if let url = rateAppURL {
            Button { UIApplication.shared.open(url) } label: {
                SettingsListRow(icon: "star", title: loc.localized("settings.rateApp"),
                                chevron: "arrow.up.forward") { EmptyView() }
            }
            .buttonStyle(.plain)
            .accessibilityHint(loc.localized("settings.rateApp.subtitle"))
            iOSSetDivider(inSidebar: inSidebar)
        }

        SettingsListRow(icon: "iphone", title: loc.localized("settings.device"), chevron: nil) {
            SettingsStateText(deviceName)
        }
        .accessibilityElement(children: .combine)
        iOSSetDivider(inSidebar: inSidebar)

        Button { showLicenses = true } label: {
            SettingsListRow(icon: "doc.text", title: loc.localized("settings.licenses")) { EmptyView() }
        }
        .buttonStyle(.plain)
    }
}

/// « Réglages », the page's own title (the bar is hidden).
private struct SettingsRootTitle: View {
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.settingsWindowControlsWidth) private var windowControlsWidth
    /// Handed over resolved: a text size changed live redraws the page, not
    /// a view whose inputs did not move.
    let font: Font

    var body: some View {
        Text(loc.localized("tab.settings"))
            .font(font)
            .foregroundStyle(CinemaColor.onSurface)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, CinemaSpacing.spacing1)
            .padding(.top, CinemaSpacing.spacing2)
            .padding(.leading, max(0, windowControlsWidth - CinemaSpacing.spacing3))
    }
}

/// An iPad window's three buttons sit in the top-leading corner, over the
/// title once the tab bar is at the bottom. Measured on the page:
/// `containerCornerOffset` on the title does nothing inside a scroll view.
private struct SettingsWindowControlsReader: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.topLeading.width } action: { width = $0 }
            .environment(\.settingsWindowControlsWidth, width)
    }
}

private extension EnvironmentValues {
    @Entry var settingsWindowControlsWidth: CGFloat = 0
}

/// The left column's current row: a neutral fill, not the accent.
private struct SidebarSelection: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content.background {
            if isSelected {
                RoundedRectangle(cornerRadius: 14).fill(CinemaColor.onSurface.opacity(0.1))
            }
        }
    }
}

// MARK: - The Interface page

/// The four sub-pages, as rows. A standalone view that owns their destination:
/// it is the page they are pushed FROM (see `iOSLayout`), and an extension
/// method of `SettingsScreen` would not follow `settingsNav` once pushed.
struct IOSInterfacePage<SubPage: View>: View {
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    @Environment(LocalizationManager.self) private var loc
    @ViewBuilder let subPage: (InterfaceSubcategory) -> SubPage

    var body: some View {
        @Bindable var nav = settingsNav
        VStack(spacing: 0) {
            ForEach(InterfaceSubcategory.allCases) { sub in
                Button { nav.selectedInterfaceSub = sub } label: {
                    SettingsListRow(icon: sub.icon, title: sub.localizedName(loc)) { EmptyView() }
                }
                .buttonStyle(.plain)
                if sub != InterfaceSubcategory.allCases.last { iOSSettingsDivider }
            }
        }
        .settingsGroup()
        .navigationDestination(item: $nav.pushedInterfaceSub) { sub in
            subPage(sub).reportsSettingsWidth()
        }
    }
}
#endif
