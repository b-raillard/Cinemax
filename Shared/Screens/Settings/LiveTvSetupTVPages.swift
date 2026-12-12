#if os(tvOS)
import SwiftUI
import CinemaxKit

/// « Configurer la TV » on Apple TV: the setup assistant's three steps
/// (channels → guide → summary) and its end page, drawn IN PLACE inside
/// `LiveTvSourcesTVPage` (`Page.setup`) — no cover, no sheet. Same texts as
/// the iOS sheet (`LiveTvSetupAssistantSheet`), with the tvOS wording of
/// step 1 and no « Coller » (tvOS has no clipboard).
///
/// The state is the page's `LiveTvSetupModel`; the adds are the view model's
/// own entry points. Menu and the « ‹ TV en direct » row go through the
/// sources page's one back entry, which hands them to this view's step
/// decision (`LiveTvSetupTVBack`, `SettingsNavCoordinator.liveTvSourcesBack`)
/// — never a second `.tvBackAction`. Every state keeps a focusable:
/// while the list is read or an add runs, the button that started it stays
/// focusable, says so in its title, and ignores a press (the model's
/// mutators are no-ops then). An address is SHOWN only through the flow's
/// masked summary lines outside its text field.
struct LiveTvSetupTVPages: View {
    let viewModel: AdminLiveTvViewModel
    let model: LiveTvSetupModel
    let onClose: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    /// The status line of the end page (« N chaînes sur M ont un programme »).
    @Environment(LiveTvStore.self) private var liveTv
    @Environment(SettingsNavCoordinator.self) private var settingsNav

    @FocusState private var focus: Field?
    /// This view's claim on `SettingsNavCoordinator`'s back slot.
    @State private var backToken = UUID()
    /// The step's first focus is given once, on arrival — not on a return
    /// from another tab.
    @State private var hasAppeared = false
    /// The address field's focus, through `GlassTextField`'s own two-way
    /// mirror (one field per step, so one request serves both).
    @State private var addressFocusRequest = false
    @State private var showsAdvanced = false

    private enum Field: Hashable {
        case channelsContinue
        case advanced
        case decrease
        case increase
        case guideContinue
        case noGuide
        case main
        case withoutGuide
        case close
    }

    init(viewModel: AdminLiveTvViewModel, model: LiveTvSetupModel, onClose: @escaping () -> Void) {
        self.viewModel = viewModel
        self.model = model
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            if let number = model.flow.step.number {
                Text(loc.localized("admin.liveTv.setup.step", number).uppercased())
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(themeManager.accent)
                    .tracking(1.5)
                    .padding(.top, CinemaSpacing.spacing2)
            }
            page
        }
        .onAppear {
            // Menu and the « ‹ TV en direct » row reach this through the
            // sources page's one back entry (`liveTvSourcesBack`). Reads the
            // model (a reference) when it runs; the page re-creates the
            // model only from the list, never while this view is on screen.
            settingsNav.setLiveTvSetupBack(backToken) { [model, onClose] in
                switch LiveTvSetupTVBack.action(step: model.flow.step, canGoBack: model.flow.canGoBack,
                                                isAdding: model.isAdding) {
                case .stepBack: model.back()
                case .closeAssistant: onClose()
                case .ignore: break
                }
            }
            // The step's focus on arrival only: back from another tab, the
            // focus stays where the user put it (the bar).
            guard !hasAppeared else { return }
            hasAppeared = true
            focusStep()
        }
        // The focused control leaves with its step: a step opens on its field
        // (empty or refused) or its main button — also when an add sends the
        // flow back (a refused list → step 1, an invalid guide → step 2).
        .onChange(of: model.flow.step) {
            // A field that left while focused leaves its request `true`
            // (`GlassTextField` writes no `false` on removal): cleared NOW, in
            // its own update — a `false` then `true` written in the same
            // update reads as no change, and the next field never took the
            // focus (seen: back on step 2, the focus fell on « ‹ TV en direct »).
            addressFocusRequest = false
            focusStep()
        }
        // Every way out — Menu, « Terminé », the « ‹ TV en direct » row, an
        // account change, another category, another tab: the list read stops.
        .onDisappear {
            settingsNav.clearLiveTvSetupBack(backToken)
            model.cancel()
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.flow.step {
        case .channels: channelsPage
        case .guide: guidePage
        case .summary: summaryPage
        case .done: donePage
        }
    }

    // MARK: - Step 1: the list

    private var channelsPage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            pageTitle("admin.liveTv.setup.channels.title", body: "admin.liveTv.setup.channels.body.tv")

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                GlassTextField(
                    label: loc.localized("admin.liveTv.add.address"),
                    text: Binding(
                        get: { model.flow.address },
                        // A same-value write would drop the verdict and the
                        // error; none while the list is read (its verdict
                        // would land on another address).
                        set: { if !model.isChecking, $0 != model.flow.address { model.setAddress($0) } }
                    ),
                    placeholder: loc.localized("admin.liveTv.add.addressPlaceholder"),
                    focusRequest: $addressFocusRequest
                )
                if let problem = model.addressProblem {
                    errorText(loc.localized(problem == .empty ? "admin.liveTv.add.addressEmpty"
                                                             : "admin.liveTv.add.addressInvalid"))
                } else if let error = model.listError {
                    // Already user-facing: « pas une liste », « liste illisible ».
                    errorText(error)
                } else {
                    hint(loc.localized("admin.liveTv.add.addressHint"))
                }
            }

            actionRow(field: .advanced, icon: showsAdvanced ? "chevron.up" : "chevron.down",
                      label: loc.localized("admin.liveTv.setup.advanced")) {
                showsAdvanced.toggle()
            }
            if showsAdvanced {
                GlassTextField(
                    label: loc.localized("admin.liveTv.add.name"),
                    text: Binding(
                        get: { model.flow.name },
                        set: { if $0 != model.flow.name { model.setName($0) } }
                    ),
                    placeholder: loc.localized("admin.liveTv.add.namePlaceholder")
                )
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                    streamsRow
                    hint(loc.localized("admin.liveTv.add.streamsHint"))
                }
            }

            // A full-width focus section: Down from − / + (far right) finds
            // the button (the sources form's lesson).
            HStack {
                CinemaButton(
                    title: loc.localized(model.isChecking ? "admin.liveTv.setup.checking" : "admin.liveTv.setup.continue"),
                    style: .accent
                ) {
                    // Ignored while the list is read (`continueFromChannels`).
                    model.continueFromChannels(loc: loc)
                }
                .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                .focused($focus, equals: .channelsContinue)
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// « Flux simultanés »: the value between − and +, clamped at 0
    /// (« Illimité ») / 99 instead of disabling (a disabled button would drop
    /// the focus).
    private var streamsRow: some View {
        HStack(spacing: CinemaSpacing.spacing4) {
            Text(loc.localized("admin.liveTv.add.streams"))
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            Spacer(minLength: CinemaSpacing.spacing3)
            stepButton(field: .decrease, systemImage: "minus", delta: -1,
                       label: loc.localized("admin.liveTv.add.streams.decrease"))
            Text(streamsValue)
                .font(.system(size: CinemaScale.pt(20), weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface)
                .monospacedDigit()
                .fixedSize()
                .frame(minWidth: CinemaScale.pt(120))
                .accessibilityLabel(loc.localized("admin.liveTv.add.streams"))
                .accessibilityValue(streamsValue)
            stepButton(field: .increase, systemImage: "plus", delta: 1,
                       label: loc.localized("admin.liveTv.add.streams.increase"))
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
    }

    private func stepButton(field: Field, systemImage: String, delta: Int, label: String) -> some View {
        Button {
            model.setTunerCount(AdminLiveTvViewModel.steppedTunerCount(model.flow.tunerCount, by: delta))
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: CinemaScale.pt(22), weight: .bold))
                .foregroundStyle(CinemaColor.onSurface)
                .frame(width: CinemaScale.pt(64), height: CinemaScale.pt(56))
        }
        .buttonStyle(CinemaTVButtonStyle(cinemaStyle: .ghost))
        .focused($focus, equals: field)
        .accessibilityLabel(label)
    }

    private var streamsValue: String {
        model.flow.tunerCount == 0
            ? loc.localized("admin.liveTv.add.streamsUnlimited")
            : "\(model.flow.tunerCount)"
    }

    // MARK: - Step 2: the guide

    private var guidePage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            if let verdict = verdictLine {
                note(verdict.text, icon: verdict.icon)
            }

            pageTitle("admin.liveTv.setup.guide.title", body: "admin.liveTv.setup.guide.body")

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                GlassTextField(
                    label: loc.localized("admin.liveTv.guide.add.address"),
                    text: Binding(
                        get: { model.flow.guideAddress },
                        // A same-value write would drop « Trouvé dans la liste ».
                        set: { if $0 != model.flow.guideAddress { model.setGuideAddress($0) } }
                    ),
                    placeholder: loc.localized("admin.liveTv.guide.add.addressPlaceholder"),
                    focusRequest: $addressFocusRequest
                )
                if model.flow.guideWasFoundInList {
                    HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: CinemaScale.pt(16)))
                            .foregroundStyle(themeManager.accent)
                            .accessibilityHidden(true)
                        hint(loc.localized("admin.liveTv.setup.guide.found"))
                    }
                }
                if let problem = model.guideAddressProblem {
                    errorText(loc.localized(problem == .empty ? "admin.liveTv.guide.add.addressEmpty"
                                                             : "admin.liveTv.add.addressInvalid"))
                } else {
                    hint(loc.localized("admin.liveTv.guide.add.addressHint"))
                }
            }

            HStack(spacing: CinemaSpacing.spacing4) {
                CinemaButton(title: loc.localized("admin.liveTv.setup.continue"), style: .accent) {
                    model.chooseGuide(.address)
                }
                .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                .focused($focus, equals: .guideContinue)
                CinemaButton(title: loc.localized("admin.liveTv.setup.guide.none"), style: .ghost) {
                    model.chooseGuide(.none)
                }
                .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                .focused($focus, equals: .noGuide)
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// What the device read of the list: a count only for a list read to its
    /// end, otherwise the server's check at the add.
    private var verdictLine: (text: String, icon: String)? {
        switch model.flow.verdict {
        case .read(let channels, _):
            (loc.counted("admin.liveTv.setup.found", channels), "checkmark.circle")
        case .serverWillCheck:
            (loc.localized("admin.liveTv.setup.serverWillCheck"), "info.circle")
        case .notAList, nil:
            nil
        }
    }

    // MARK: - Step 3: the summary

    private var summaryPage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            Text(loc.localized("admin.liveTv.setup.summary.title"))
                .font(CinemaFont.headline(.medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
                summaryRow(
                    icon: AdminLiveTvViewModel.icon(for: .m3u),
                    caption: loc.localized("admin.liveTv.setup.channels.title"),
                    value: model.flow.summaryAddress(),
                    detail: channelCount.map { loc.counted("admin.liveTv.setup.found", $0) }
                )
                summaryRow(
                    icon: "calendar",
                    caption: loc.localized("admin.liveTv.setup.guide.title"),
                    value: model.flow.summaryGuideAddress() ?? loc.localized("admin.liveTv.setup.summary.noGuide"),
                    detail: nil
                )
            }

            if let partial = partialMessage {
                // « Chaînes ajoutées, guide non ajouté »: the list stays, the
                // guide can be retried — or changed through Menu — or left out.
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                    Text(loc.localized("admin.liveTv.setup.partial.title"))
                        .font(.system(size: CinemaScale.pt(22), weight: .semibold))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(partial)
                        .font(.system(size: CinemaScale.pt(18), weight: .medium))
                        .foregroundStyle(CinemaColor.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // ONE main button through every state (its title follows): the
            // focus never loses its control when the add starts, fails half-way
            // (« Réessayer ») or is retried.
            HStack(spacing: CinemaSpacing.spacing4) {
                CinemaButton(title: mainButtonTitle, style: .accent) {
                    // Ignored while the add runs (`addEverything` refuses too).
                    guard !model.isAdding else { return }
                    Task { await model.addEverything(viewModel: viewModel, using: appState.apiClient, loc: loc) }
                }
                .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                .focused($focus, equals: .main)
                if partialMessage != nil {
                    CinemaButton(title: loc.localized("admin.liveTv.setup.partial.continue"), style: .ghost) {
                        model.continueWithoutGuide()
                    }
                    .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                    .focused($focus, equals: .withoutGuide)
                }
                if model.isAdding, let progress = AdminLiveTvViewModel.guideAddProgress(viewModel.guideAddStep, loc: loc) {
                    Text(progress)
                        .font(.system(size: CinemaScale.pt(18), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    /// The partial result's message, hidden while a retry runs.
    private var partialMessage: String? {
        guard !model.isAdding, case .guideFailed(let message) = model.flow.result else { return nil }
        return message
    }

    private var mainButtonTitle: String {
        if model.isAdding { return loc.localized("admin.liveTv.setup.adding") }
        if partialMessage != nil { return loc.localized("action.retry") }
        return loc.localized(LiveTvSetupFlow.summaryButtonKey(model.flow.pendingWork))
    }

    private var channelCount: Int? {
        if case .read(let channels, _) = model.flow.verdict { return channels }
        return nil
    }

    /// One line of the summary (not focusable): the SHOWN address
    /// (`LiveTvSourceAddress.displayed`), whole and wrapped.
    private func summaryRow(icon: String, caption: String, value: String, detail: String?) -> some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: icon)
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(themeManager.accent)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(caption)
                    .font(.system(size: CinemaScale.pt(16), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                Text(value)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                if let detail {
                    Text(detail)
                        .font(.system(size: CinemaScale.pt(16), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
        .padding(.vertical, CinemaSpacing.spacing3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - Done

    private var donePage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: CinemaScale.pt(56)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            pageTitle("admin.liveTv.setup.done.title", body: "admin.liveTv.setup.done.body")

            if model.flow.result == .complete {
                if viewModel.showsGuideRefresh, let phase = viewModel.guideRefresh {
                    HStack(spacing: CinemaSpacing.spacing3) {
                        ProgressView()
                        Text(AdminLiveTvViewModel.guideRefreshLabel(phase, loc: loc))
                            .font(.system(size: CinemaScale.pt(18), weight: .regular))
                            .foregroundStyle(CinemaColor.onSurface)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let coverage = AdminLiveTvViewModel.guideCoverageMessage(
                    hasGuide: viewModel.showsGuideCoverage,
                    coverage: LiveTvGuideCoverage.read(channels: liveTv.channels, airing: liveTv.airing),
                    loc: loc
                ) {
                    HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                        Image(systemName: "tv")
                            .font(.system(size: CinemaScale.pt(18), weight: .regular))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .accessibilityHidden(true)
                        hint(coverage)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if case .guideStillListed(let message) = model.flow.result {
                // No retry: the unreadable guide is still on the server, the
                // sources list is where it can be removed.
                note(message, icon: "exclamationmark.triangle")
            }

            HStack {
                CinemaButton(title: loc.localized("admin.liveTv.setup.done.close"), style: .accent) {
                    onClose()
                }
                .frame(width: CinemaTVLayout.ctaWidth * 1.5)
                .focused($focus, equals: .close)
                Spacer(minLength: 0)
            }
            .focusSection()
            .padding(.top, CinemaSpacing.spacing2)
        }
    }

    // MARK: - Focus

    /// Deferred one turn, like the sources page's `focusPage`: the step's
    /// controls must be drawn before the focus can land on them.
    private func focusStep() {
        let step = model.flow.step
        Task { @MainActor in
            switch step {
            case .channels:
                if model.flow.address.isEmpty || model.addressProblem != nil || model.listError != nil {
                    requestAddressFocus()
                } else {
                    focus = .channelsContinue
                }
            case .guide:
                if model.flow.guideAddress.isEmpty || model.guideAddressProblem != nil {
                    requestAddressFocus()
                } else {
                    focus = .guideContinue
                }
            case .summary: focus = .main
            case .done: focus = .close
            }
        }
    }

    /// Runs a turn after the request was cleared (on appear: a fresh `false`;
    /// on a step change: `onChange`), so the field sees false → true.
    private func requestAddressFocus() {
        addressFocusRequest = true
    }

    // MARK: - Pieces

    private var colorScheme: ColorScheme {
        themeManager.darkModeEnabled ? .dark : .light
    }

    private func pageTitle(_ titleKey: String, body bodyKey: String) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Text(loc.localized(titleKey))
                .font(CinemaFont.headline(.medium))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(loc.localized(bodyKey))
                .font(.system(size: CinemaScale.pt(20), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A focusable row in the settings style (`tvActionRow`'s look).
    private func actionRow(field: Field, icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing3) {
                Text(label)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: focus == field, accent: themeManager.accent, colorScheme: colorScheme)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focus, equals: field)
    }

    /// An accent-tinted information block (not focusable).
    private func note(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: icon)
                .font(.system(size: CinemaScale.pt(20)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: CinemaScale.pt(18), weight: .regular))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(CinemaSpacing.spacing4)
        .background(themeManager.accent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: CinemaRadius.large))
        .accessibilityElement(children: .combine)
    }

    private func errorText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(18), weight: .medium))
            .foregroundStyle(CinemaColor.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: CinemaScale.pt(16), weight: .regular))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
