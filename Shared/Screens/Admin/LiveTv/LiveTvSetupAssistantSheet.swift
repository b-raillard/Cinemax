#if os(iOS)
import SwiftUI
import UIKit
import CinemaxKit

/// « Configurer la TV » on iPhone and iPad: the setup assistant's three
/// steps (channels → guide → summary) and its end page, one page per
/// `LiveTvSetupFlow.Step` in a sheet. Offered only while nothing is
/// configured (`AdminLiveTvViewModel.beginSetup`): the sources screen's empty
/// state, and « Configurer » on the « TV » tab (`LiveTvSetupArrival`). The logic is
/// `LiveTvSetupModel`; the adds are the view model's own entry points. An
/// address is SHOWN only through the flow's masked summary lines — never in
/// a label, a log or an accessibility string.
struct LiveTvSetupAssistantSheet: View {
    let viewModel: AdminLiveTvViewModel

    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    /// The status line of the end page (« N chaînes sur M ont un programme »).
    @Environment(LiveTvStore.self) private var liveTv
    @Environment(SettingsNavCoordinator.self) private var settingsNav
    @Environment(\.dismiss) private var dismiss

    /// An add's outcome once the sheet is gone (`announceOutcome`).
    @Environment(ToastCenter.self) private var toasts

    @State private var model = LiveTvSetupModel()
    @State private var showsAdvanced = false
    @State private var presence = Presence()

    init(viewModel: AdminLiveTvViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                    if let number = model.flow.step.number {
                        Text(loc.localized("admin.liveTv.setup.step", number))
                            .font(CinemaFont.dynamicLabel(.small))
                            .foregroundStyle(themeManager.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    page
                }
                .padding(CinemaSpacing.spacing4)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(CinemaColor.surface.ignoresSafeArea())
            .navigationTitle(loc.localized("admin.liveTv.setup.start"))
            .navigationBarTitleDisplayMode(.inline)
            // Back on the leading side, « Annuler » on the trailing one: both
            // leading, iOS 26 drew them in ONE capsule, « Annuler < ».
            .toolbar {
                if model.flow.canGoBack && !model.isAdding {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            model.back()
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .tint(themeManager.accent)
                        .accessibilityLabel(loc.localized("action.back"))
                    }
                }
                if model.flow.step != .done {
                    ToolbarItem(placement: .topBarTrailing) {
                        // Disabled, not hidden, while the add runs: the bar
                        // does not jump, and the assistant cannot be left
                        // mid-add (its outcome would land nowhere).
                        // The explicit colour hides the system's disabled
                        // dimming (seen on device): dim it by hand.
                        Button(loc.localized("action.cancel")) { dismiss() }
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .opacity(model.isAdding ? 0.4 : 1)
                            .disabled(model.isAdding)
                    }
                }
            }
        }
        .presentationDetents([.large])
        // As the sibling forms: a swipe never throws away what was typed, nor
        // leaves an add running.
        .interactiveDismissDisabled(model.flow.refusesSwipeDismiss(isAdding: model.isAdding))
        // A second scan of the Apple TV's code finds the assistant open.
        .onAppear { settingsNav.isLiveTvSetupSheetUp = true }
        // Every way out (« Annuler », « Terminé », a swipe): the list read stops.
        .onDisappear {
            settingsNav.isLiveTvSetupSheetUp = false
            model.cancel()
            presence.isUp = false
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
            pageTitle("admin.liveTv.setup.channels.title", body: "admin.liveTv.setup.channels.body")

            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                GlassTextField(
                    label: loc.localized("admin.liveTv.add.address"),
                    text: Binding(
                        get: { model.flow.address },
                        // A same-value write would drop the verdict and the error.
                        set: { if $0 != model.flow.address { model.setAddress($0) } }
                    ),
                    placeholder: loc.localized("admin.liveTv.add.addressPlaceholder"),
                    keyboardType: .URL
                )
                .disabled(model.isChecking)

                CinemaButton(title: loc.localized("admin.liveTv.setup.paste"), style: .ghost, icon: "doc.on.clipboard") {
                    paste()
                }
                .fixedSize()
                .disabled(model.isChecking)

                if let problem = model.addressProblem {
                    errorText(loc.localized(problem == .empty ? "admin.liveTv.add.addressEmpty"
                                                             : "admin.liveTv.add.addressInvalid"))
                } else if let error = model.listError {
                    // Already user-facing: « liste illisible », or « aucune
                    // chaîne trouvée » once the server took the list (the
                    // tuner taken back, `LiveTvSetupChannelCheck`).
                    errorText(error)
                } else {
                    hint(loc.localized("admin.liveTv.add.addressHint"))
                }
            }

            DisclosureGroup(isExpanded: $showsAdvanced) {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
                    GlassTextField(
                        label: loc.localized("admin.liveTv.add.name"),
                        text: Binding(
                            get: { model.flow.name },
                            set: { if $0 != model.flow.name { model.setName($0) } }
                        ),
                        placeholder: loc.localized("admin.liveTv.add.namePlaceholder")
                    )
                    VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                        AdminLiveTvStreamsStepper(value: Binding(
                            get: { model.flow.tunerCount },
                            set: { if $0 != model.flow.tunerCount { model.setTunerCount($0) } }
                        ))
                        hint(loc.localized("admin.liveTv.add.streamsHint"))
                    }
                }
                .padding(.top, CinemaSpacing.spacing3)
            } label: {
                Text(loc.localized("admin.liveTv.setup.advanced"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(themeManager.accent)

            CinemaButton(
                title: loc.localized(model.isChecking ? "admin.liveTv.setup.checking" : "admin.liveTv.setup.continue"),
                style: .accent
            ) {
                model.continueFromChannels(loc: loc)
            }
            .disabled(model.isChecking)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, CinemaSpacing.spacing3)
        }
    }

    /// « Coller »: the clipboard's text, trimmed, into the address field.
    private func paste() {
        guard let text = UIPasteboard.general.string else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.setAddress(trimmed)
    }

    // MARK: - Step 2: the guide

    private var guidePage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            if let verdict = verdictLine {
                notePanel(verdict.text, icon: verdict.icon)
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
                    keyboardType: .URL
                )
                if model.flow.guideWasFoundInList {
                    HStack(alignment: .firstTextBaseline, spacing: CinemaSpacing.spacing2) {
                        Image(systemName: "checkmark.circle")
                            .font(CinemaFont.dynamicLabel(.small))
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

            VStack(spacing: CinemaSpacing.spacing3) {
                CinemaButton(title: loc.localized("admin.liveTv.setup.continue"), style: .accent) {
                    model.chooseGuide(.address)
                }
                .fixedSize(horizontal: false, vertical: true)
                CinemaButton(title: loc.localized("admin.liveTv.setup.guide.none"), style: .ghost) {
                    model.chooseGuide(.none)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, CinemaSpacing.spacing3)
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
        case nil:
            nil
        }
    }

    // MARK: - Step 3: the summary

    private var summaryPage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            Text(loc.localized("admin.liveTv.setup.summary.title"))
                .font(CinemaFont.dynamicHeadline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 0) {
                summaryRow(
                    icon: AdminLiveTvViewModel.icon(for: .m3u),
                    caption: loc.localized("admin.liveTv.setup.channels.title"),
                    value: model.flow.summaryAddress(),
                    detail: channelCount.map { loc.counted("admin.liveTv.setup.found", $0) }
                )
                iOSSettingsDivider
                summaryRow(
                    icon: "calendar",
                    caption: loc.localized("admin.liveTv.setup.guide.title"),
                    value: model.flow.summaryGuideAddress() ?? loc.localized("admin.liveTv.setup.summary.noGuide"),
                    detail: nil
                )
            }
            .glassPanel(cornerRadius: CinemaRadius.large)

            if case .guideFailed(let message) = model.flow.result, !model.isAdding {
                partialBlock(message)
            } else {
                CinemaButton(
                    title: loc.localized(model.isAdding ? "admin.liveTv.setup.adding"
                                                        : LiveTvSetupFlow.summaryButtonKey(model.flow.pendingWork)),
                    style: .accent
                ) {
                    addEverything()
                }
                .disabled(model.isAdding)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, CinemaSpacing.spacing3)

                if model.isAdding, let progress = addProgress {
                    Text(progress)
                        .font(CinemaFont.dynamicLabel(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var channelCount: Int? {
        if case .read(let channels, _) = model.flow.verdict { return channels }
        return nil
    }

    /// Under « Ajout en cours… »: the wait for the server's channels, then
    /// the guide's linking progress.
    private var addProgress: String? {
        if model.isCheckingChannels { return loc.localized("admin.liveTv.setup.checkingChannels") }
        return AdminLiveTvViewModel.guideAddProgress(viewModel.guideAddStep, loc: loc)
    }

    private func summaryRow(icon: String, caption: String, value: String, detail: String?) -> some View {
        iOSSettingsRow {
            HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
                iOSRowIcon(systemName: icon, color: themeManager.accent)
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing1) {
                    Text(caption)
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                    // The SHOWN address (`LiveTvSourceAddress.displayed`), wrapped.
                    Text(value)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(CinemaFont.dynamicLabel(.small))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// « Chaînes ajoutées, guide non ajouté »: the list stays, the guide can
    /// be retried — or changed through « Retour » — or left out.
    private func partialBlock(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                Text(loc.localized("admin.liveTv.setup.partial.title"))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(CinemaFont.dynamicLabel(.medium))
                    .foregroundStyle(CinemaColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            CinemaButton(title: loc.localized("action.retry"), style: .accent) {
                addEverything()
            }
            .fixedSize(horizontal: false, vertical: true)
            CinemaButton(title: loc.localized("admin.liveTv.setup.partial.continue"), style: .ghost) {
                model.continueWithoutGuide()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, CinemaSpacing.spacing3)
    }

    private func addEverything() {
        let counter = LiveTvSetupModel.channelCounter(appState: appState)
        let session = appState.activeAccountKey
        Task { [model, viewModel, appState, toasts, loc, presence] in
            await model.addEverything(viewModel: viewModel, using: appState.apiClient, countChannels: counter, loc: loc)
            // Dismissed meanwhile (« Voir » of a Seerr arrival closes what is
            // presented): the outcome as a toast — never in another session.
            if !presence.isUp, appState.activeAccountKey == session {
                model.announceOutcome(toasts: toasts, loc: loc)
            }
        }
    }

    /// Whether this sheet is still on screen, for an add that ends after it
    /// was dismissed (read by the add's task, after its awaits).
    @MainActor private final class Presence {
        var isUp = true
    }

    // MARK: - Done

    private var donePage: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing4) {
            Image(systemName: model.flow.doneIconName)
                .font(.system(size: CinemaScale.pt(44)))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            if case .noChannels(let message) = model.flow.result {
                // The list stays on the server with no channel: never « La TV
                // est prête »; « Terminé » leads to the sources list.
                pageTitle(text: loc.localized(model.flow.doneTitleKey), body: message)
            } else {
                // « La TV est prête » only once the server listed a channel.
                pageTitle(model.flow.doneTitleKey, body: model.flow.doneBodyKey)
            }

            if model.flow.result == .complete {
                if viewModel.showsGuideRefresh, let phase = viewModel.guideRefresh {
                    HStack(spacing: CinemaSpacing.spacing3) {
                        ProgressView()
                            .tint(themeManager.accent)
                        Text(AdminLiveTvViewModel.guideRefreshLabel(phase, loc: loc))
                            .font(CinemaFont.dynamicLabel(.medium))
                            .foregroundStyle(CinemaColor.onSurface)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let coverage = AdminLiveTvViewModel.guideCoverageMessage(
                    hasGuide: viewModel.showsGuideCoverage,
                    coverage: LiveTvGuideCoverage.read(channels: liveTv.channels, airing: liveTv.airing),
                    loc: loc
                ) {
                    HStack(alignment: .top, spacing: CinemaSpacing.spacing2) {
                        Image(systemName: "tv")
                            .font(CinemaFont.dynamicLabel(.small))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .accessibilityHidden(true)
                        hint(coverage)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if case .guideStillListed(let message) = model.flow.result {
                // No retry: the unreadable guide is still on the server, the
                // sources list is where it can be removed.
                notePanel(message, icon: "exclamationmark.triangle")
            }

            CinemaButton(title: loc.localized("admin.liveTv.setup.done.close"), style: .accent) {
                dismiss()
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, CinemaSpacing.spacing3)
        }
    }

    // MARK: - Pieces

    private func pageTitle(_ titleKey: String, body bodyKey: String) -> some View {
        pageTitle(text: loc.localized(titleKey), body: loc.localized(bodyKey))
    }

    private func pageTitle(text title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Text(title)
                .font(CinemaFont.dynamicHeadline(.small))
                .foregroundStyle(CinemaColor.onSurface)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(body)
                .font(CinemaFont.dynamicBody)
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func notePanel(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: CinemaSpacing.spacing3) {
            Image(systemName: icon)
                .font(CinemaFont.dynamicLabel(.large))
                .foregroundStyle(themeManager.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(CinemaFont.dynamicLabel(.medium))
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
            .font(CinemaFont.dynamicLabel(.medium))
            .foregroundStyle(CinemaColor.error)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
