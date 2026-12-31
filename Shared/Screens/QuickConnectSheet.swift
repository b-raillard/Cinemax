import SwiftUI

/// Quick Connect sheet: shows the six-character code the user approves from an
/// already-signed-in session (web dashboard or another app). While open, the
/// owning `LoginViewModel` polls the server; once approved it completes the
/// session and the whole login surface is replaced, tearing this down.
///
/// iOS presents it as a `.sheet`; tvOS as a `.fullScreenCover` wearing the one
/// chrome every tvOS modal shares (`WatchedHistoryScreen`): header row with the
/// title and an accent Cancel button, content below at the page margin, Menu
/// dismisses.
struct QuickConnectSheet: View {
    @Bindable var viewModel: LoginViewModel
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    /// A landscape phone: at full spacing the column overflowed the sheet and
    /// pushed the close button off its top edge. Drops the glyph and tightens.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var isShortLayout: Bool { verticalSizeClass == .compact }
    #endif

    var body: some View {
        #if os(tvOS)
        tvOSBody
        #else
        iOSBody
        #endif
    }

    #if !os(tvOS)
    /// The ✕ keeps its place whatever the column's height: inside the column,
    /// one taller than the `.medium` detent was centred over the sheet and the
    /// ✕ came out half cut at its top edge (iPhone 17 Pro, 100 % text; same
    /// in 2.9.1). The column scrolls only when it does not fit.
    private var iOSBody: some View {
        ScrollView {
            iOSColumn
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Spacer()
                closeButton
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .padding(.top, CinemaSpacing.spacing4)
        }
        .background(CinemaColor.surface.ignoresSafeArea())
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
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
        .accessibilityLabel(loc.localized("action.cancel"))
    }

    private var iOSColumn: some View {
        VStack(spacing: isShortLayout ? CinemaSpacing.spacing3 : CinemaSpacing.spacing6) {
            if !isShortLayout {
                Image(systemName: "qrcode")
                    .font(.system(size: CinemaScale.pt(40)))
                    .foregroundStyle(themeManager.accent)
            }

            Text(loc.localized("quickConnect.title"))
                .font(.system(size: CinemaScale.pt(24), weight: .black))
                .foregroundStyle(CinemaColor.onSurface)

            contentColumn
        }
        .padding(.horizontal, isShortLayout ? CinemaSpacing.spacing4 : CinemaSpacing.spacing6)
        .padding(.bottom, CinemaSpacing.spacing4)
        .frame(maxWidth: .infinity)
    }
    #endif

    #if os(tvOS)
    private var tvOSBody: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()

            VStack(spacing: 0) {
                tvHeader

                Group {
                    if let page = viewModel.quickConnectPageURL {
                        HStack(spacing: CinemaSpacing.spacing20) {
                            VStack(spacing: CinemaSpacing.spacing6) { contentColumn }
                                // Narrower than the column: the sentence breaks
                                // before « Quick Connect », not inside it.
                                .frame(maxWidth: 560)
                                .frame(maxWidth: .infinity)
                            QuickConnectQRPanel(url: page)
                        }
                    } else {
                        // The header carries the title, so the column keeps
                        // only the glyph above the instructions.
                        VStack(spacing: CinemaSpacing.spacing6) {
                            Image(systemName: "qrcode")
                                .font(.system(size: CinemaScale.pt(40)))
                                .foregroundStyle(themeManager.accent)

                            contentColumn
                        }
                        .frame(maxWidth: CinemaTVLayout.readingMaxWidth)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, CinemaTVLayout.pagePadding)
                .padding(.top, CinemaSpacing.spacing6)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tvCoverColorScheme()
        .onExitCommand { dismiss() }
    }

    private var tvHeader: some View {
        HStack(alignment: .center) {
            Text(loc.localized("quickConnect.title"))
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)

            Spacer(minLength: CinemaSpacing.spacing6)

            CinemaButton(
                title: loc.localized("action.cancel"),
                style: .accent
            ) {
                dismiss()
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        // The header's button is the screen's only focusable — the column
        // below holds no control — so it must be its own focus section.
        .focusSection()
    }
    #endif

    // MARK: - Shared column

    /// Instructions, the code, and the waiting / error line — everything under
    /// the title, identical on both platforms.
    @ViewBuilder
    private var contentColumn: some View {
        Text(loc.localized("quickConnect.instructions"))
            .font(CinemaFont.body)
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

        codeBlock

        if let error = viewModel.quickConnectError {
            Text(error)
                .font(CinemaFont.label(.small))
                .foregroundStyle(CinemaColor.error)
                .multilineTextAlignment(.center)
        } else {
            HStack(spacing: CinemaSpacing.spacing2) {
                ProgressView()
                Text(loc.localized("quickConnect.waiting"))
                    .font(CinemaFont.label(.small))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
        }
    }

    /// Larger on the TV: the digits stay the main path beside the QR code.
    #if os(tvOS)
    private static let codeSize: CGFloat = 64
    #else
    private static let codeSize: CGFloat = 40
    #endif

    @ViewBuilder
    private var codeBlock: some View {
        if let code = viewModel.quickConnectCode {
            Text(code)
                .font(.system(size: CinemaScale.pt(Self.codeSize), weight: .heavy, design: .monospaced))
                .tracking(8)
                .foregroundStyle(CinemaColor.onSurface)
                .padding(.vertical, CinemaSpacing.spacing4)
                .padding(.horizontal, CinemaSpacing.spacing8)
                .glassPanel(cornerRadius: CinemaRadius.large)
                .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
        } else {
            ProgressView()
                .padding(.vertical, CinemaSpacing.spacing6)
        }
    }
}

#if os(tvOS)
/// The shortcut beside the digits: the server's own web page with the code
/// filled in (`QuickConnectWebPage`), so the phone only has to confirm. The
/// digits stay the main path; nothing here takes the focus.
private struct QuickConnectQRPanel: View {
    let url: URL
    @Environment(LocalizationManager.self) private var loc

    var body: some View {
        let code = QRCodeView(payload: url.absoluteString)
        if code.side > 0 {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                code
                Text(loc.localized("quickConnect.qr.title"))
                    .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                LiveTvTVText.hint(loc.localized("quickConnect.qr.body"))
            }
            .frame(width: code.side, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.localized("quickConnect.qr.label"))
            .accessibilityValue(loc.localized("quickConnect.qr.body"))
        }
    }
}
#endif
