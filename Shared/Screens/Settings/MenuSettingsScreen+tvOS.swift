import SwiftUI
import CinemaxKit

#if os(tvOS)
extension MenuSettingsScreen {

    var tvBody: some View {
        // tvOS has no native drag-reorder for lists. We render each entry as
        // a focusable row with three controls (toggle + up + down) and let
        // the user reorder via dedicated buttons. Matches the pattern used
        // for action rows elsewhere in Settings.
        VStack(alignment: .leading, spacing: SettingsTVMetrics.rowSpacing) {
            hubRow
            modeRow
            if store.mode == .custom {
                kindRow
                if store.customKind == .library {
                    refreshRow
                }
                entriesList
                    .padding(.top, CinemaSpacing.spacing3)
                resetRow
            }
        }
        // Opened from the Interface rows (never on a remount: the bar rebuilt
        // by a change here keeps the row being edited): its first row.
        .onAppear {
            guard guide?.startsOnFirstRow == true else { return }
            guide?.startsOnFirstRow = false
            let first = store.libraryHubApplies ? "menu.libraryHub.toggle" : "menu.mode"
            Task { @MainActor in focusedItem = .toggle(first) }
        }
    }

    // MARK: - Hub, mode, kind

    /// The « Bibliothèque » hub switch (`MenuConfigStore.setLibraryHub`). It
    /// rebuilds the bar like Mode / Kind (`MainTabView` refreshes on
    /// `libraryHub` even while this editor is open), hence the same toast.
    /// In `.custom + .library` the hub does not apply (`libraryHubApplies`):
    /// the row is dimmed and not focusable, its explanation line under it.
    private var hubRow: some View {
        let applies = store.libraryHubApplies
        let isOn = store.libraryHub
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            SettingsTVToggleRow(icon: "books.vertical", label: loc.localized("menu.libraryHub"),
                                help: SettingsHelp.text("menuHub", loc), isOn: isOn) {
                store.setLibraryHub(!isOn)
                toasts.success(loc.localized("menu.refresh.confirm"))
            }
            .focused($focusedItem, equals: .toggle("menu.libraryHub.toggle"))
            .disabled(!applies)
            .opacity(applies ? 1 : 0.5)

            if !applies {
                Text(loc.localized("menu.libraryHub.libraryMode"))
                    .font(.system(size: CinemaScale.pt(16), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.horizontal, SettingsTVMetrics.rowPadding)
            }
        }
    }

    // Both options always readable: as a switch whose label changed with its
    // state it read « Par défaut », OFF, while the default was on. The toast is
    // the one of a library refresh: both events rebuild the tab bar.
    private var modeRow: some View {
        SettingsTVChoiceRow(
            icon: "slider.horizontal.3", label: loc.localized("menu.mode"), help: SettingsHelp.text("menuMode", loc),
            options: [
                .init(id: .default, label: loc.localized("menu.mode.default")),
                .init(id: .custom, label: loc.localized("menu.mode.custom"))
            ],
            selected: store.mode
        ) { mode in
            store.setMode(mode)
            toasts.success(loc.localized("menu.refresh.confirm"))
        }
        .focused($focusedItem, equals: .toggle("menu.mode"))
    }

    private var kindRow: some View {
        SettingsTVChoiceRow(
            icon: "film.stack", label: loc.localized("menu.kind"), help: SettingsHelp.text("menuKind", loc),
            options: [
                .init(id: .contentType, label: loc.localized("menu.kind.contentType")),
                .init(id: .library, label: loc.localized("menu.kind.library"))
            ],
            selected: store.customKind
        ) { kind in
            store.setCustomKind(kind)
            toasts.success(loc.localized("menu.refresh.confirm"))
        }
        .focused($focusedItem, equals: .toggle("menu.kind"))
    }

    // MARK: - Refresh

    private var refreshRow: some View {
        // No toast on success here — the user explicitly triggered the
        // refresh, the row's loading symbol already conveys
        // status, and a confirmation pill on every tap would be noisy.
        // Errors still surface in the row via `lastFetchError` —
        // mapped through `userFacingMessage`, never rendered verbatim
        // (CLAUDE.md localization RULE).
        Button { Task { await store.refreshAvailableViews() } } label: {
            SettingsTVRow(icon: store.isLoadingViews ? "arrow.triangle.2.circlepath" : "arrow.clockwise",
                          label: loc.localized("menu.refreshViews"), help: SettingsHelp.text("menuRefresh", loc)) {
                if let error = store.lastFetchError { SettingsTVValueText(loc.userFacingMessage(for: error)) }
            }
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: .toggle("menu.refreshViews"))
        .disabled(store.isLoadingViews)
    }

    // MARK: - Entries list

    @ViewBuilder
    private var entriesList: some View {
        VStack(alignment: .leading, spacing: SettingsTVMetrics.rowSpacing) {
            SettingsTVSectionLabel(title: loc.localized("menu.entries.title"))

            if store.customKind == .library && store.availableViews.isEmpty && !store.isLoadingViews {
                tvEmptyCollectionRow
            } else {
                let entries = activeEntries
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    tvEntryRow(entry, index: idx, total: entries.count)
                }
            }
        }
    }

    @ViewBuilder
    private func tvEntryRow(_ entry: MenuEntry, index: Int, total: Int) -> some View {
        let key = "menu.entry.\(entry.id)"
        let toggleKey = "menu.toggle.\(entry.id)"
        let upKey = "menu.up.\(entry.id)"
        let downKey = "menu.down.\(entry.id)"

        HStack(spacing: CinemaSpacing.spacing3) {
            Image(systemName: entryIcon(entry))
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(themeManager.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(entryLabel(entry))
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)
                if entry.isMandatory {
                    Text(loc.localized("menu.entry.required"))
                        .font(.system(size: CinemaScale.pt(15), weight: .regular))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                }
            }

            Spacer()

            // Toggle
            if entry.isMandatory {
                Image(systemName: "lock.fill")
                    .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.trailing, CinemaSpacing.spacing3)
            } else {
                Button {
                    let neighbour = neighbourFocus(of: entry)
                    let result = store.toggle(entry.id)
                    if result == .refusedCapReached {
                        toasts.info(String(format: loc.localized("menu.maxReached"), store.enableLimit(for: entry.id)))
                    }
                    // The row can leave the list under the focus (« TV »
                    // switched off by a non-manager on a server without Live
                    // TV, `MenuTabPolicy.hiddenEntryIDs`): focus its
                    // neighbour, never the top of the page.
                    if let neighbour, !activeEntries.contains(where: { $0.id == entry.id }) {
                        focusedItem = neighbour
                    }
                } label: {
                    CinemaToggleIndicator(isOn: entry.enabled, accent: themeManager.accent, animated: motionEffects)
                        .padding(.horizontal, CinemaSpacing.spacing3)
                        .frame(height: 56)
                        .modifier(SettingsTVControlSurface())
                        .settingsTVNote(note(entry, "menuEntry"))
                }
                .settingsTVRowButton()
                .focused($focusedItem, equals: .toggle(toggleKey))
            }

            // Move up
            tvMoveButton(entry, key: upKey, up: true, enabled: index > 0)

            // Move down
            tvMoveButton(entry, key: downKey, up: false, enabled: index < total - 1)
        }
        .padding(.horizontal, SettingsTVMetrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: SettingsTVMetrics.rowHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: SettingsTVMetrics.rowRadius)
                .fill(CinemaColor.surfaceContainerHigh.opacity(0.85))
        )
        .accessibilityLabel(entryLabel(entry))
        .accessibilityIdentifier(key)
    }

    /// The first focusable of the row after `entry` (else before it) in the
    /// visible list: its toggle, or — a mandatory row has none — its enabled
    /// move button.
    private func neighbourFocus(of entry: MenuEntry) -> SettingsFocus? {
        let entries = activeEntries
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return nil }
        let at = index + 1 < entries.count ? index + 1 : index - 1
        guard entries.indices.contains(at) else { return nil }
        let neighbour = entries[at]
        // Its index once `entry` has left the list.
        let newIndex = at > index ? at - 1 : at
        if !neighbour.isMandatory { return .toggle("menu.toggle.\(neighbour.id)") }
        return .toggle(newIndex > 0 ? "menu.up.\(neighbour.id)" : "menu.down.\(neighbour.id)")
    }

    /// The left half names the TAB the focused control acts on.
    private func note(_ entry: MenuEntry, _ help: String) -> SettingsTVNote {
        SettingsTVNote(icon: entryIcon(entry), title: entryLabel(entry), text: SettingsHelp.text(help, loc))
    }

    private func tvMoveButton(_ entry: MenuEntry, key: String, up: Bool, enabled: Bool) -> some View {
        Button { store.moveBy(entry.id, delta: up ? -1 : 1) } label: {
            Image(systemName: up ? "arrow.up" : "arrow.down")
                .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                .foregroundStyle(CinemaColor.onSurface.opacity(enabled ? 1 : 0.3))
                .frame(width: 56, height: 56)
                .modifier(SettingsTVControlSurface())
                .settingsTVNote(note(entry, up ? "menuUp" : "menuDown"))
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: .toggle(key))
        .disabled(!enabled)
        .accessibilityLabel(loc.localized(up ? "menu.entry.reorder.up" : "menu.entry.reorder.down"))
    }

    @ViewBuilder
    private var tvEmptyCollectionRow: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            Text(loc.localized("menu.library.empty"))
                .font(.system(size: CinemaScale.pt(20), weight: .medium))
                .foregroundStyle(CinemaColor.onSurface)
            Text(loc.localized("menu.library.empty.subtitle"))
                .font(.system(size: CinemaScale.pt(16), weight: .regular))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
        }
        .padding(.horizontal, SettingsTVMetrics.rowPadding)
        .frame(maxWidth: .infinity, minHeight: SettingsTVMetrics.rowHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: SettingsTVMetrics.rowRadius)
                .fill(CinemaColor.surfaceContainerHigh.opacity(0.85))
        )
    }

    // MARK: - Overflow banner + reset

    private var resetRow: some View {
        Button {
            store.reset()
            toasts.success(loc.localized("menu.reset.confirm"))
        } label: {
            SettingsTVRow(icon: "arrow.counterclockwise", label: loc.localized("menu.reset"),
                          help: SettingsHelp.text("menuReset", loc), tint: CinemaColor.error) { EmptyView() }
        }
        .settingsTVRowButton()
        .focused($focusedItem, equals: .toggle("menu.reset"))
    }
}

#endif
