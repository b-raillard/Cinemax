import SwiftUI
import CinemaxKit

#if os(tvOS)
extension MenuSettingsScreen {

    var tvBody: some View {
        // tvOS has no native drag-reorder for lists. We render each entry as
        // a focusable row with three controls (toggle + up + down) and let
        // the user reorder via dedicated buttons. Matches the pattern used
        // for action rows elsewhere in Settings.
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
            hubRow
            modeRow
            if store.mode == .custom {
                kindRow
                if store.customKind == .library {
                    refreshRow
                }
                entriesList
                resetRow
            }
        }
    }

    // MARK: - Mode + kind toggles
    //
    // Single `CinemaToggleIndicator` row per section (mirrors the
    // "Effets de mouvement" / Dark Mode rows in Settings → Apparence —
    // see `SettingsScreen+tvOS.tvGlassToggle`). Two pills per section
    // are collapsed to one toggle: ON encodes the secondary value
    // (`.custom` for Mode, `.library` for Kind), OFF the default.

    /// The « Bibliothèque » hub switch (`MenuConfigStore.setLibraryHub`). It
    /// rebuilds the bar like Mode / Kind (`MainTabView` refreshes on
    /// `libraryHub` even while this editor is open), hence the same toast.
    /// In `.custom + .library` the hub does not apply (`libraryHubApplies`):
    /// the row is dimmed and not focusable, its explanation line under it.
    private var hubRow: some View {
        let applies = store.libraryHubApplies
        let isOn = store.libraryHub
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            tvMenuToggleRow(
                id: "menu.libraryHub.toggle",
                icon: "books.vertical.fill",
                label: loc.localized("menu.libraryHub"),
                isOn: isOn,
                onToggle: {
                    store.setLibraryHub(!isOn)
                    toasts.success(loc.localized("menu.refresh.confirm"))
                }
            )
            .disabled(!applies)
            .opacity(applies ? 1 : 0.5)

            if !applies {
                Text(loc.localized("menu.libraryHub.libraryMode"))
                    .font(.system(size: CinemaScale.pt(16), weight: .regular))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .padding(.horizontal, CinemaSpacing.spacing4)
            }
        }
    }

    private var modeRow: some View {
        let isCustom = store.mode == .custom
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("menu.mode").uppercased())
                .font(.system(size: CinemaScale.pt(17), weight: .bold))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .tracking(1.5)

            // Icon + label flip with state — mirrors the Dark/Light Mode
            // row in Apparence (moon/sun + "Mode sombre"/"Mode clair").
            // The success toast on toggle is the same one shown after a
            // library refresh — both events rebuild the tab bar, so the
            // pill confirms why the page just re-laid out and the focus
            // jumped.
            tvMenuToggleRow(
                id: "menu.mode.toggle",
                icon: isCustom ? "slider.horizontal.3" : "rectangle.stack.fill",
                label: loc.localized(isCustom ? "menu.mode.custom" : "menu.mode.default"),
                isOn: isCustom,
                onToggle: {
                    store.setMode(isCustom ? .default : .custom)
                    toasts.success(loc.localized("menu.refresh.confirm"))
                }
            )
        }
    }

    private var kindRow: some View {
        let isLibrary = store.customKind == .library
        return VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("menu.kind").uppercased())
                .font(.system(size: CinemaScale.pt(17), weight: .bold))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .tracking(1.5)

            tvMenuToggleRow(
                id: "menu.kind.toggle",
                icon: isLibrary ? "books.vertical.fill" : "film.stack",
                label: loc.localized(isLibrary ? "menu.kind.library" : "menu.kind.contentType"),
                isOn: isLibrary,
                onToggle: {
                    store.setCustomKind(isLibrary ? .contentType : .library)
                    toasts.success(loc.localized("menu.refresh.confirm"))
                }
            )
        }
    }

    /// Local equivalent of `SettingsScreen.tvGlassToggle` — the latter is an
    /// extension on `SettingsScreen` and reads its `@FocusState`, so it can't
    /// be invoked from another view. Same visual contract: focusable row with
    /// icon + label + `CinemaToggleIndicator` + `tvSettingsFocusable` styling.
    /// Uses a `(value, action)` pair rather than a `Binding` so the action
    /// routes through `store.setMode` / `store.setCustomKind`, which carry
    /// the persistence + `ensureLibraryEntriesPopulated` side effects that a
    /// raw `Bindable` projection would skip.
    @ViewBuilder
    private func tvMenuToggleRow(
        id: String,
        icon: String,
        label: String,
        isOn: Bool,
        onToggle: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedItem == .toggle(id)
        Button(action: onToggle) {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(themeManager.accent)
                    .frame(width: 24)

                Text(label)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(CinemaColor.onSurface)

                Spacer()

                CinemaToggleIndicator(isOn: isOn, accent: themeManager.accent, animated: motionEffects)
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle(id))
    }

    // MARK: - Refresh

    private var refreshRow: some View {
        // No toast on success here — the user explicitly triggered the
        // refresh, the row's loading spinner + subtitle already convey
        // status, and a confirmation pill on every tap would be noisy.
        // Errors still surface in the row's subtitle via `lastFetchError` —
        // mapped through `userFacingMessage`, never rendered verbatim
        // (CLAUDE.md localization RULE).
        tvMenuActionRow(
            id: "menu.refreshViews",
            icon: store.isLoadingViews ? "arrow.triangle.2.circlepath" : "arrow.clockwise",
            label: loc.localized("menu.refreshViews"),
            subtitle: store.lastFetchError.map { loc.userFacingMessage(for: $0) },
            action: { Task { await store.refreshAvailableViews() } }
        )
        .disabled(store.isLoadingViews)
    }

    /// Local equivalent of `SettingsScreen.tvActionRow` — the latter is an
    /// extension on `SettingsScreen` and reads its `@FocusState`, so it can't
    /// be invoked from another view. Same visual contract: focusable row with
    /// icon + label + optional subtitle + tvSettingsFocusable styling.
    @ViewBuilder
    private func tvMenuActionRow(
        id: String,
        icon: String,
        label: String,
        subtitle: String? = nil,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let isFocused = focusedItem == .toggle(id)
        let iconColor = tint ?? themeManager.accent
        let labelColor = tint ?? CinemaColor.onSurface
        Button(action: action) {
            HStack(spacing: CinemaSpacing.spacing3) {
                Image(systemName: icon)
                    .font(.system(size: CinemaScale.pt(20), weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 24)
                if let subtitle {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label)
                            .font(.system(size: CinemaScale.pt(20), weight: .medium))
                            .foregroundStyle(labelColor)
                        Text(subtitle)
                            .font(.system(size: CinemaScale.pt(16), weight: .regular))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                    }
                } else {
                    Text(label)
                        .font(.system(size: CinemaScale.pt(20), weight: .medium))
                        .foregroundStyle(labelColor)
                }
                Spacer()
            }
            .padding(.horizontal, CinemaSpacing.spacing4)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(isFocused: isFocused, accent: themeManager.accent, colorScheme: themeManager.darkModeEnabled ? .dark : .light)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle(id))
    }

    // MARK: - Entries list

    @ViewBuilder
    private var entriesList: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing3) {
            Text(loc.localized("menu.entries.title").uppercased())
                .font(.system(size: CinemaScale.pt(17), weight: .bold))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .tracking(1.5)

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
                let isFocused = focusedItem == .toggle(toggleKey)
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
                        .padding(.vertical, CinemaSpacing.spacing2)
                        .background(
                            RoundedRectangle(cornerRadius: CinemaRadius.medium)
                                .strokeBorder(themeManager.accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0), lineWidth: CinemaTVFocus.strokeWidth)
                        )
                        .brightness(isFocused ? CinemaTVFocus.rowBrightness : 0)
                        .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .hoverEffectDisabled()
                .focused($focusedItem, equals: .toggle(toggleKey))
            }

            // Move up
            tvMoveButton(
                key: upKey,
                systemImage: "arrow.up",
                accessibility: loc.localized("menu.entry.reorder.up"),
                enabled: index > 0,
                action: { store.moveBy(entry.id, delta: -1) }
            )

            // Move down
            tvMoveButton(
                key: downKey,
                systemImage: "arrow.down",
                accessibility: loc.localized("menu.entry.reorder.down"),
                enabled: index < total - 1,
                action: { store.moveBy(entry.id, delta: 1) }
            )
        }
        .padding(.horizontal, CinemaSpacing.spacing4)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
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

    @ViewBuilder
    private func tvMoveButton(key: String, systemImage: String, accessibility: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        let isFocused = focusedItem == .toggle(key)
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: CinemaScale.pt(18), weight: .semibold))
                .foregroundStyle(enabled ? themeManager.accent : CinemaColor.onSurfaceVariant.opacity(0.4))
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: CinemaRadius.medium)
                        .strokeBorder(themeManager.accent.opacity(isFocused ? CinemaTVFocus.strokeOpacity : 0), lineWidth: CinemaTVFocus.strokeWidth)
                )
                .brightness(isFocused ? CinemaTVFocus.rowBrightness : 0)
                .animation(motionEffects ? .easeOut(duration: CinemaTVFocus.rowDuration) : nil, value: isFocused)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedItem, equals: .toggle(key))
        .disabled(!enabled)
        .accessibilityLabel(accessibility)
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
        .padding(.horizontal, CinemaSpacing.spacing4)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CinemaRadius.large)
                .fill(CinemaColor.surfaceContainerHigh)
        )
    }

    // MARK: - Overflow banner + reset

    private var resetRow: some View {
        tvMenuActionRow(
            id: "menu.reset",
            icon: "arrow.counterclockwise",
            label: loc.localized("menu.reset"),
            tint: CinemaColor.error,
            action: {
                store.reset()
                toasts.success(loc.localized("menu.reset.confirm"))
            }
        )
    }
}

#endif
