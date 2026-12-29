#if os(iOS)
import SwiftUI

/// The iPad sidebar's own content, under the tabs (`tabViewSidebarFooter`):
/// « Bibliothèque » and « Genres ». Plain buttons, not tabs: a `Tab`, even
/// `.sidebarOnly`, shows in the bar while it is open and pushes Accueil out of
/// it, and one in a `TabSection` loses its pushed page when the window goes
/// narrow (simulator, 2026-12-29). Rows measured on the system's own.
struct SidebarPlacesFooter: View {
    let library: [SidebarPlace]
    let genres: [SidebarPlace]
    /// The place on screen, if one is.
    let open: SidebarPlace?
    /// Handed in, never read with `@Environment(Type.self)`: UIKit lays the
    /// footer out once without the app's environment when a narrow window goes
    /// wide, and a missing object is a crash.
    let accent: Color
    let loc: LocalizationManager
    let onOpen: (SidebarPlace) -> Void

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var anchor = SidebarAnchor()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            section(loc.localized("tab.library"), library)
            section(loc.localized("sidebar.genres"), genres)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The system insets the footer more than its own rows.
        .padding(.horizontal, -16)
        .background(SidebarAnchorView(anchor: anchor))
    }

    @ViewBuilder
    private func section(_ title: String, _ places: [SidebarPlace]) -> some View {
        if !places.isEmpty {
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .frame(minHeight: 54, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            ForEach(places) { row($0) }
        }
    }

    private func row(_ place: SidebarPlace) -> some View {
        let isOpen = place == open
        // The sidebar's width is fixed: large text takes the margins, or a
        // word like « Comédie » breaks on its last letter.
        let isLarge = textSize.isAccessibilitySize
        return Button {
            onOpen(place)
            anchor.closeIfCovering()
        } label: {
            HStack(spacing: isLarge ? 6 : 12) {
                Image(systemName: place.icon)
                    .foregroundStyle(accent)
                    // A floor: the symbol grows with the text.
                    .frame(minWidth: 30)
                    .accessibilityHidden(true)
                Text(place.title(loc))
                    .foregroundStyle(CinemaColor.onSurface)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.body)
            .padding(.leading, isLarge ? 8 : 15)
            .padding(.trailing, isLarge ? 0 : 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(isOpen ? accent.opacity(0.2) : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// Finds the tab controller the footer is drawn in, to close the sidebar as the
/// system does after one of its own rows.
@MainActor
private final class SidebarAnchor {
    weak var view: UIView?

    /// In portrait the sidebar covers the page, and closes; in landscape it
    /// sits beside it, which the page's safe area shows, and stays.
    func closeIfCovering() {
        var responder: UIResponder? = view
        while let next = responder, !(next is UITabBarController) { responder = next.next }
        guard let controller = responder as? UITabBarController,
              let page = controller.selectedViewController?.view else { return }
        let isBeside = page.safeAreaInsets.left > 0 || page.safeAreaInsets.right > 0
            || page.frame.width < controller.view.bounds.width
        guard !isBeside else { return }
        UIView.animate(withDuration: 0.3) { controller.sidebar.isHidden = true }
    }
}

private struct SidebarAnchorView: UIViewRepresentable {
    let anchor: SidebarAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
}
#endif
