#if os(iOS)
import SwiftUI
import CinemaxKit

// The grouped look of Réglages on iPhone and iPad (style A, 2026-12-29): white
// cards on a light grey page, dark cards on a near-black one, plain accent
// icons, rows of ~54 pt. Every page of Réglages is drawn with these.

// MARK: - Surfaces

/// The page's background and its cards' fill: in light the cards are the
/// LIGHTEST surface (white on grey), in dark a raised one. Givre's light
/// palette runs the other way (`surface` is its deepest blue,
/// `surfaceContainerLow` its palest), hence tokens of their own.
enum SettingsSurface {
    static let page = Color.dynamic(light: 0xF1F1F2, dark: 0x0E0E0E, season: .surface)

    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? CinemaColor.surfaceContainerHigh : lightCard
    }

    private static let lightCard = Color.dynamic(light: 0xFFFFFF, dark: 0x1F2020, season: .surfaceContainerLow)

    static let cardRadius: CGFloat = 22
}

private struct SettingsGroupModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SettingsSurface.cardRadius)
        content
            .background(shape.fill(SettingsSurface.card(colorScheme)))
            // « No borders » yields to Increase Contrast, as `glassPanel`.
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(CinemaColor.onSurfaceVariant.opacity(0.6), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A `List` section's rows on the same card fill (« Menu principal »).
private struct SettingsListRowBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.listRowBackground(SettingsSurface.card(colorScheme))
    }
}

extension View {
    /// A set of rows on its card.
    func settingsGroup() -> some View { modifier(SettingsGroupModifier()) }
    func settingsPageBackground() -> some View { background(SettingsSurface.page.ignoresSafeArea()) }
    func settingsListRowBackground() -> some View { modifier(SettingsListRowBackground()) }

    /// A page's content no wider than a comfortable line, centred.
    func settingsReadableWidth() -> some View {
        frame(maxWidth: SettingsLayoutPolicy.contentMaxWidth).frame(maxWidth: .infinity)
    }
}

// MARK: - A choice between a few named options

/// « Sombre | Clair », « FR | EN | DE », « Par genre | Tout afficher »: every
/// option readable at once, the current one filled. Never a switch whose label
/// changes with its state — it read « Mode clair », OFF, while light was on.
struct SettingsChoicePills<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let label: String
        /// What VoiceOver reads when the label is not a word (« FR »).
        var spoken: String?
        var id: Value { value }
    }

    @Environment(ThemeManager.self) private var themeManager
    /// Never read: redraws the pills when the text size changes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let options: [Option]
    let selection: Value
    /// The pills share the row's width equally (long labels under their title).
    var fillsWidth = false
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option.value == selection
                Button {
                    guard !isSelected else { return }
                    onSelect(option.value)
                    Haptics.tap()
                } label: {
                    Text(option.label)
                        .font(CinemaFont.dynamicSystem(15, weight: .semibold, relativeTo: .subheadline))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(isSelected ? themeManager.onAccent : CinemaColor.onSurfaceVariant)
                        .padding(.horizontal, CinemaSpacing.spacing2)
                        .frame(maxWidth: fillsWidth ? .infinity : nil)
                        .frame(minWidth: 44, minHeight: 32)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: CinemaRadius.medium).fill(themeManager.accent)
                            }
                        }
                        // The pill is 32 pt; the tap target is the 44 pt minimum.
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.spoken ?? option.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: CinemaRadius.medium + 3).fill(CinemaColor.outlineVariant.opacity(0.35)))
    }
}

// MARK: - A row of the list

/// Icon, name, state, chevron on one ~54 pt line. Too narrow for it (the left
/// column, a long device name), the state goes under the name at full size. At
/// the accessibility sizes always, the icon stepping aside, and the name keeps
/// ONE line that shrinks: a long word (« Administration ») broke in the middle.
struct SettingsListRow<Trailing: View>: View {
    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let icon: String
    let title: String
    var chevron: String? = "chevron.right"
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            iOSRowIcon(systemName: icon, color: themeManager.accent)
                .accessibilityHidden(true)
            if dynamicTypeSize.isAccessibilitySize {
                stacked(lines: 1, minScale: 0.4)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        name.fixedSize()
                        Spacer(minLength: CinemaSpacing.spacing2)
                        trailing.fixedSize()
                    }
                    stacked(lines: 2, minScale: 0.8)
                }
            }
            if let chevron {
                Image(systemName: chevron)
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant.opacity(0.6))
                    .padding(.leading, CinemaSpacing.spacing2)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, CinemaSpacing.spacing3)
        .padding(.vertical, CinemaSpacing.spacing2)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }

    private func stacked(lines: Int, minScale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            name.lineLimit(lines).minimumScaleFactor(minScale)
            trailing
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var name: some View {
        Text(title)
            .font(CinemaFont.dynamicLabel(.large))
            .foregroundStyle(CinemaColor.onSurface)
    }
}

/// A row's current state, on its right.
struct SettingsStateText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// « ● En ligne » / « ● Absent » / « ● Hors ligne » (`ServerPresence`).
struct SettingsServerState: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(network.serverPresence.color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            SettingsStateText(loc.localized(network.serverPresence.titleKey))
        }
    }
}

/// The capsule on the active server's card.
struct SettingsServerBadge: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        if network.serverPresence == .online {
            serverStatusBadge(label: loc.localized("settings.live"), fontSize: 13)
        } else {
            SettingsStateText(loc.localized(network.serverPresence.titleKey))
        }
    }
}

// MARK: - The person

/// The account at the top of Réglages (a door to « Compte ») and of the
/// « Compte » page. Reads the account itself: on the pushed page nothing else
/// would redraw it (root RULE on pushed destinations).
struct SettingsProfileLabel: View {
    enum Detail {
        /// « Serveur Maison · En ligne »
        case server
        /// « Administrateur · Serveur Maison »
        case role
    }

    @Environment(AppState.self) private var appState
    @Environment(NetworkMonitor.self) private var network
    @Environment(LocalizationManager.self) private var loc
    /// Never read: redraws the names when the text size changes.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let detail: Detail
    var tier: ProTierLook?
    var avatarSize: CGFloat = 52

    var body: some View {
        // One keychain read per pass (`getUserSession` is a securityd round trip).
        let name = appState.keychain.getUserSession()?.username ?? appState.currentUser?.name ?? "User"
        HStack(spacing: 14) {
            UserAvatar(userId: appState.currentUserId, name: name,
                       primaryImageTag: appState.currentUser?.primaryImageTag, size: avatarSize)
                .proTierLogo(tier, cornerRadius: avatarSize / 2, medalSize: avatarSize * 0.34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(CinemaFont.dynamicSystem(19, weight: .semibold, relativeTo: .headline))
                    .foregroundStyle(CinemaColor.onSurface)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if dynamicTypeSize.isAccessibilitySize {
                    ForEach(details, id: \.self) { detailLine($0) }
                } else {
                    detailLine(details.joined(separator: " · "))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func detailLine(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .lineLimit(1)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.5 : 1)
            .truncationMode(.middle)
    }

    private var details: [String] {
        switch detail {
        case .server:
            [appState.activeServerDisplayName, loc.localized(network.serverPresence.titleKey)]
        case .role:
            [loc.localized(appState.isAdministrator ? "settings.role.admin" : "settings.role.user"), appState.activeServerDisplayName]
        }
    }
}

// MARK: - Which layout

/// The page in FRONT measures the room it has and says which layout fits
/// (`SettingsLayoutPolicy`). Set on the list and on the two levels both
/// layouts can draw (a category, an Interface sub-page) — never on a deeper
/// page: over one, nothing is reported and the layout waits for its close.
///
/// Its close means the END of the pop (`viewDidAppear`), not `onAppear`, which
/// fires as it starts: going to one column there set `pushedCategory` in the
/// middle of the pop, SwiftUI dropped the push but kept the item, and every
/// row of the list was dead (iPad window narrowed over « Choisir les genres »,
/// 2026-12-29).
private struct SettingsWidthReporter: ViewModifier {
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var width: CGFloat = 0
    @State private var isCovered = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; report() }
            .background(SettingsDidAppear {
                isCovered = false
                report()
                settingsNav.pageDidAppear()
            })
            .onDisappear { isCovered = true }
            .onChange(of: horizontalSizeClass) { _, _ in report() }
    }

    private func report() {
        guard !isCovered, width > 0 else { return }
        settingsNav.setTwoColumns(SettingsLayoutPolicy.usesTwoColumns(
            width: width, isRegular: horizontalSizeClass == .regular))
    }
}

/// `viewDidAppear`, which SwiftUI does not give: the transition is over.
struct SettingsDidAppear: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.action = action }

    final class Controller: UIViewController {
        var action: () -> Void = {}

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            action()
        }
    }
}

/// A page of Réglages names the bar only when it is pushed: in the right
/// column the bar is the root's, and stays empty (`SettingsRootBar`).
private struct SettingsPageTitle: ViewModifier {
    @Environment(\.settingsInColumn) private var inColumn
    let title: String
    let mode: NavigationBarItem.TitleDisplayMode

    func body(content: Content) -> some View {
        if inColumn {
            content
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(mode)
        }
    }
}

/// The page keeps its place when a fold (or a resized window) goes from one
/// column to two or back.
private struct SettingsKeepsScroll: ViewModifier {
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    let page: String
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onAppear {
                let carried = settingsNav.takeCarriedScroll(for: page)
                settingsNav.pageScrolled(page, to: carried ?? 0)
                if let carried { position.scrollTo(y: carried) }
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                settingsNav.pageScrolled(page, to: offset)
            }
    }
}

extension View {
    func settingsKeepsScroll(_ page: String) -> some View { modifier(SettingsKeepsScroll(page: page)) }

    func reportsSettingsWidth() -> some View { modifier(SettingsWidthReporter()) }

    /// The title of a page the right column can show too.
    func settingsPageTitle(_ title: String, _ mode: NavigationBarItem.TitleDisplayMode = .large) -> some View {
        modifier(SettingsPageTitle(title: title, mode: mode))
    }
}

extension EnvironmentValues {
    /// The page is drawn in the right column, under a header of Réglages' own:
    /// there is no navigation bar there, so a page's bar button moves into it.
    @Entry var settingsInColumn = false
}
#endif
