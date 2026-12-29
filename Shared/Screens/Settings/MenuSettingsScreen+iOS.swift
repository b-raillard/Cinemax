import SwiftUI
import CinemaxKit

#if os(iOS)
extension MenuSettingsScreen {

    var iOSBody: some View {
        // Native `List` so iOS provides:
        //  • `Picker(.segmented)` row chrome inside Section rows
        //  • `EditButton` + `.onMove` for drag-reorder with the standard
        //    3-bar handle on the right of each row in edit mode
        // The per-row toggle uses `CinemaToggleIndicator` (design-system
        // mandate — `Never system Toggle in settings`) inside a Button with
        // `.buttonStyle(.borderless)`, which is the documented SwiftUI
        // escape hatch to stop the List cell from stealing the inner tap.
        List {
            hubSection.settingsListRowBackground()
            modeSection
            if store.mode == .custom {
                kindSection
                if store.customKind == .library {
                    refreshSection.settingsListRowBackground()
                }
                entriesSection.settingsListRowBackground()
                resetSection.settingsListRowBackground()
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .settingsPageBackground()
        // Permanent edit mode → the native ≡ drag handle is always visible
        // on the right edge of each row that has `.onMove`. Pickers and
        // action rows (no `.onMove`) stay fully interactive because edit
        // mode only affects rows that opted in to moving — and we never
        // declared `.onDelete`, so no destructive UI appears either.
        .environment(\.editMode, .constant(.active))
        .navigationTitle(loc.localized("settings.interface.menu"))
        .navigationBarTitleDisplayMode(.large)
        .task {
            if store.mode == .custom && store.customKind == .library && store.availableViews.isEmpty {
                await store.refreshAvailableViews()
            }
        }
    }

    // MARK: - Library hub section

    /// The « Bibliothèque » hub switch (`MenuConfigStore.setLibraryHub`). The
    /// whole row is the button, the indicator plain content (design-system
    /// toggle rows). In `.custom + .library` the hub does not apply
    /// (`libraryHubApplies`): the row is dimmed and disabled, and the footer
    /// says why instead of describing the hub.
    @ViewBuilder
    private var hubSection: some View {
        let applies = store.libraryHubApplies
        let isOn = store.libraryHub
        let label = loc.localized("menu.libraryHub")
        Section {
            Button {
                store.setLibraryHub(!isOn)
            } label: {
                SettingsRowAdaptiveLayout {
                    HStack(spacing: 0) {
                        iOSRowIcon(systemName: "books.vertical.fill", color: themeManager.accent)
                        Text(label)
                            .font(CinemaFont.dynamicLabel(.large))
                            .foregroundStyle(CinemaColor.onSurface)
                            // A Button label centres wrapped lines by default.
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } control: {
                    CinemaToggleIndicator(isOn: isOn, accent: themeManager.accent, animated: motionEffects)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            // `.borderless` keeps the Button reachable inside the List row,
            // which is permanently in edit mode here.
            .buttonStyle(.borderless)
            .disabled(!applies)
            // Explicit foreground styles do not dim on `.disabled`.
            .opacity(applies ? 1 : 0.5)
            .sensoryFeedback(.selection, trigger: isOn)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(loc.localized(isOn ? "a11y.toggle.on" : "a11y.toggle.off"))
            .accessibilityAddTraits(.isToggle)
            .accessibilityAction {
                guard applies else { return }
                store.setLibraryHub(!isOn)
            }

            if offersLiveTvInBar {
                liveTvInBarRow
            }
        } footer: {
            VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
                Text(loc.localized(applies ? "menu.libraryHub.footer" : "menu.libraryHub.libraryMode"))
                if offersLiveTvInBar {
                    Text(loc.localized("menu.liveTvInBar.footer"))
                }
            }
            .font(CinemaFont.dynamicLabel(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
    }

    /// « Afficher l'onglet TV » (`MenuTabPolicy.offersLiveTvInBar`): the
    /// default bar of an iPhone / iPad, the hub on (it frees the slot), never
    /// a capped profile; while Live TV is available, while « TV » is already
    /// asked for (to take it back out), or to a manager without it (owner,
    /// 01/12). Availability is the store's: a confirmed yes survives a failed
    /// read, so the row never leaves on a flaky foreground; while it is not
    /// known yet (launch, an account change) a non-manager's row waits for
    /// the answer.
    private var offersLiveTvInBar: Bool {
        MenuTabPolicy.offersLiveTvInBar(
            capacity: store.capacity, mode: store.mode, libraryHub: store.libraryHub, inBar: store.liveTvInBar,
            liveTv: LiveTvMenuInputs(available: store.liveTvAvailable, capped: store.liveTvCapped,
                                     canManage: store.liveTvCanManage))
    }

    /// The row itself (`MenuConfigStore.setLiveTvInBar`), in the hub row's
    /// shape: the whole row is the button, the indicator plain content.
    private var liveTvInBarRow: some View {
        let isOn = store.liveTvInBar
        let label = loc.localized("menu.liveTvInBar")
        return Button {
            store.setLiveTvInBar(!isOn)
        } label: {
            SettingsRowAdaptiveLayout {
                HStack(spacing: 0) {
                    iOSRowIcon(systemName: "antenna.radiowaves.left.and.right", color: themeManager.accent)
                    Text(label)
                        .font(CinemaFont.dynamicLabel(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } control: {
                CinemaToggleIndicator(isOn: isOn, accent: themeManager.accent, animated: motionEffects)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(loc.localized(isOn ? "a11y.toggle.on" : "a11y.toggle.off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { store.setLiveTvInBar(!isOn) }
    }

    // MARK: - Mode section (native segmented picker)

    @ViewBuilder
    private var modeSection: some View {
        Section {
            // Custom `Binding` so `setMode` runs on every selection — that's
            // where persistence + downstream side effects (`ensureLibraryEntriesPopulated`)
            // live. The `$store.mode` projection from `@Bindable` skips them.
            Picker(loc.localized("menu.mode"), selection: Binding(
                get: { store.mode },
                set: { store.setMode($0) }
            )) {
                Text(loc.localized("menu.mode.default")).tag(MenuConfigStore.Mode.default)
                Text(loc.localized("menu.mode.custom")).tag(MenuConfigStore.Mode.custom)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .padding(.vertical, CinemaSpacing.spacing2)
        } header: {
            Text(loc.localized("menu.mode"))
        } footer: {
            Text(loc.localized("menu.mode.footer"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
    }

    // MARK: - Kind section (native segmented picker)

    @ViewBuilder
    private var kindSection: some View {
        Section {
            Picker(loc.localized("menu.kind"), selection: Binding(
                get: { store.customKind },
                set: { store.setCustomKind($0) }
            )) {
                Text(loc.localized("menu.kind.contentType")).tag(MenuConfigStore.CustomKind.contentType)
                Text(loc.localized("menu.kind.library")).tag(MenuConfigStore.CustomKind.library)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .padding(.vertical, CinemaSpacing.spacing2)
        } header: {
            Text(loc.localized("menu.kind"))
        }
    }

    // MARK: - Refresh section

    @ViewBuilder
    private var refreshSection: some View {
        Section {
            Button {
                Task { await store.refreshAvailableViews() }
            } label: {
                HStack(spacing: CinemaSpacing.spacing3) {
                    if store.isLoadingViews {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                    }
                    Text(loc.localized("menu.refreshViews"))
                        .font(CinemaFont.dynamicLabel(.large))
                    Spacer()
                }
                .foregroundStyle(store.isLoadingViews ? CinemaColor.onSurfaceVariant : themeManager.accent)
            }
            .buttonStyle(.borderless)
            .disabled(store.isLoadingViews)

            // `lastFetchError` holds the raw `Error`; map it here — never render
            // an error description verbatim (CLAUDE.md localization RULE).
            if let error = store.lastFetchError {
                HStack(spacing: CinemaSpacing.spacing2) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(CinemaColor.error)
                    Text(loc.userFacingMessage(for: error))
                        .font(CinemaFont.dynamicLabel(.medium))
                        .foregroundStyle(CinemaColor.error)
                }
            }
        }
    }

    // MARK: - Entries section (native drag-reorder)

    @ViewBuilder
    private var entriesSection: some View {
        Section {
            if store.customKind == .library && store.availableViews.isEmpty && !store.isLoadingViews {
                emptyLibraryRow
            } else {
                let entries = activeEntries
                ForEach(entries) { entry in
                    entryRow(entry)
                }
                .onMove { offsets, target in
                    store.move(fromOffsets: offsets, toOffset: target)
                }
                // Intentionally no `.onDelete` — only drag-reorder, no
                // swipe-to-delete in edit mode.
            }
        } header: {
            Text(loc.localized("menu.entries.title"))
        } footer: {
            Text(loc.localized(
                store.customKind == .contentType
                    ? (store.libraryHub ? "menu.entries.footer.contentType.hub" : "menu.entries.footer.contentType")
                    : "menu.entries.footer.library"
            ))
            .font(CinemaFont.dynamicLabel(.medium))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: MenuEntry) -> some View {
        HStack(spacing: 0) {
            iOSRowIcon(systemName: entryIcon(entry), color: themeManager.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(entryLabel(entry))
                    .font(CinemaFont.dynamicLabel(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                if entry.isMandatory {
                    Text(loc.localized("menu.entry.required"))
                        .font(CinemaFont.dynamicLabel(.small))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }

            Spacer()

            if entry.isMandatory {
                Image(systemName: "lock.fill")
                    .font(.system(size: CinemaScale.pt(14), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            } else {
                Button {
                    let result = store.toggle(entry.id)
                    if result == .refusedCapReached {
                        toasts.info(String(format: loc.localized("menu.maxReached"), store.enableLimit(for: entry.id)))
                    }
                } label: {
                    CinemaToggleIndicator(isOn: entry.enabled, accent: themeManager.accent, animated: motionEffects)
                }
                // `.borderless` keeps the inner Button reachable inside the
                // List row — `.plain` lets the row's tap-handler swallow it.
                .buttonStyle(.borderless)
                .sensoryFeedback(.selection, trigger: entry.enabled)
                .accessibilityLabel(entryLabel(entry))
                .accessibilityValue(loc.localized(entry.enabled ? "a11y.toggle.on" : "a11y.toggle.off"))
                .accessibilityAddTraits(.isToggle)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var emptyLibraryRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(loc.localized("menu.library.empty"))
                .font(CinemaFont.dynamicLabel(.large))
                .foregroundStyle(CinemaColor.onSurface)
            Text(loc.localized("menu.library.empty.subtitle"))
                .font(CinemaFont.dynamicLabel(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Reset section

    @ViewBuilder
    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                store.reset()
                toasts.success(loc.localized("menu.reset.confirm"))
            } label: {
                HStack(spacing: CinemaSpacing.spacing3) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: CinemaScale.pt(16), weight: .semibold))
                    Text(loc.localized("menu.reset"))
                        .font(CinemaFont.dynamicLabel(.large))
                    Spacer()
                }
            }
            .buttonStyle(.borderless)
        }
    }
}
#endif
