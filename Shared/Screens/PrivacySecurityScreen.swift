import SwiftUI
import CinemaxKit
import JellyfinAPI
import Nuke

/// Settings → Account → Privacy & Security.
///
/// Presented as a `.sheet` on iOS and a `.fullScreenCover` on tvOS (tvOS
/// `.sheet` renders a cramped modal). Chrome is platform-branched like
/// `ServerHelpSheet`: iOS uses `NavigationStack` + toolbar; tvOS uses a custom
/// header + accent Done button because tvOS `.toolbar` on a modal clips the
/// title and renders the trailing button as an empty pill. Contents:
///   - Parental controls: age cap routed through `apiClient.applyContentRatingLimit`
///     and the `privacyMaxContentAge` `@AppStorage` key.
///   - Connected devices: lists server-registered devices (non-admin users see
///     only their own). The current device is excluded from the "sign out"
///     control to avoid the user locking themselves out mid-session — for that
///     they should use Log Out.
///   - Clear Continue Watching: iterates the current resume list and calls
///     `markItemUnplayed`, which wipes progress on the server.
///   - Clear Image Cache: drops the Nuke disk cache (500 MB) without touching
///     the server.
struct PrivacySecurityScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(ThemeManager.self) private var themeManager
    @Environment(LocalizationManager.self) private var loc
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    @AppStorage(SettingsKey.privacyMaxContentAge) private var maxContentAge: Int = SettingsKey.Default.privacyMaxContentAge
    @AppStorage(SettingsKey.searchSaveHistory) private var saveSearchHistory: Bool = SettingsKey.Default.searchSaveHistory
    @Environment(\.motionEffectsEnabled) private var motionEffects

    /// Non-optional on purpose — see the RULE on `ParentalLockGate`.
    @Environment(ParentalLockController.self) private var parentalLock

    @State private var showClearContinueWatchingAlert = false
    @State private var showClearImageCacheAlert = false
    @State private var isClearingContinueWatching = false
    /// Drives the in-place two-step PIN enrolment (set a PIN, or change it).
    @State private var isEnrollingLock = false
    #if os(tvOS)
    @State private var scrollPosition = ScrollPosition()
    #endif

    #if os(tvOS)
    /// One case per focusable row so `.tvSettingsFocusable` can paint the
    /// accent border on the focused row instead of the system white platter.
    private enum FocusTarget: Hashable {
        case age(Int)
        case lockEnable
        case lockBiometrics
        case lockChange
        case searchHistory
        case devices
        case clearContinueWatching
        case clearImageCache
    }
    @FocusState private var focusedRow: FocusTarget?
    #endif

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            tvOSChrome
            #else
            iOSChrome
            #endif
        }
        .alert(loc.localized("privacy.clearContinueWatching"), isPresented: $showClearContinueWatchingAlert) {
            Button(loc.localized("action.clear"), role: .destructive) {
                Task { await clearContinueWatching() }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("privacy.clearContinueWatching.confirm"))
        }
        .alert(loc.localized("privacy.clearImageCache"), isPresented: $showClearImageCacheAlert) {
            Button(loc.localized("action.clear"), role: .destructive) {
                clearImageCache()
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: {
            Text(loc.localized("privacy.clearImageCache.confirm"))
        }
    }

    // MARK: - Chrome

    /// Everything on this screen sits behind the parental lock, not just the age
    /// row — one prompt instead of one per tap, and the rest of the screen
    /// (connected devices, clearing Reprendre, the search-history switch) is not
    /// a child's business either. The chrome stays OUTSIDE the gate so Done is
    /// always reachable: a challenge nobody can dismiss would be a trap.
    private var sectionsBody: some View {
        ParentalLockGate {
            if isEnrollingLock {
                // Replaces the page rather than stacking under it: the pad is
                // tall, and on tvOS a page mixing it with a dozen other
                // focusables is a focus maze for a two-step task.
                ParentalLockEnrollView { didEnroll in
                    isEnrollingLock = false
                    if didEnroll { toasts.success(loc.localized("privacy.lock.enabled")) }
                }
            } else {
                VStack(alignment: .leading, spacing: CinemaSpacing.spacing5) {
                    parentalControlsSection
                    lockSection
                    searchHistorySection
                    connectedDevicesLink
                    maintenanceSection
                }
                #if os(tvOS)
                // On the list alone: the code pad must fit without scrolling.
                .padding(.bottom, CinemaSpacing.spacing10)
                #endif
            }
        }
    }

    #if !os(tvOS)
    private var iOSChrome: some View {
        ScrollView(showsIndicators: false) {
            sectionsBody
                .padding(CinemaSpacing.spacing3)
                .settingsReadableWidth()
        }
        .settingsPageBackground()
        .navigationTitle(loc.localized("settings.privacySecurity"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(loc.localized("action.done")) { dismiss() }
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
            }
        }
    }
    #endif

    #if os(tvOS)
    private var tvOSChrome: some View {
        ZStack {
            CinemaColor.surface.ignoresSafeArea()

            VStack(spacing: 0) {
                tvHeader

                ScrollView(showsIndicators: false) {
                    sectionsBody
                        .padding(.horizontal, CinemaTVLayout.pagePadding)
                        .frame(maxWidth: CinemaTVLayout.formMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollPosition($scrollPosition)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .tvCoverColorScheme()
        // Back from the code pad: not on the top row, an age limit.
        .onChange(of: isEnrollingLock) { _, isOpen in
            // The pad fits, so no focus move would undo the list's own offset:
            // the step's title stayed above the page.
            if isOpen { scrollPosition.scrollTo(edge: .top) }
            if !isOpen { Task { @MainActor in focusedRow = .lockEnable } }
        }
        // On the stack's ROOT content: a pushed page pops by itself. The code
        // pad is this page's own sub-level, not a pushed one.
        .onExitCommand { if isEnrollingLock { isEnrollingLock = false } else { dismiss() } }
    }

    private var tvHeader: some View {
        HStack(alignment: .center) {
            Text(loc.localized("settings.privacySecurity"))
                .font(CinemaFont.headline(.large))
                .foregroundStyle(CinemaColor.onSurface)

            Spacer(minLength: CinemaSpacing.spacing6)

            CinemaButton(
                title: loc.localized("action.done"),
                style: .accent
            ) {
                dismiss()
            }
            .frame(width: CinemaTVLayout.ctaWidth)
        }
        .padding(.horizontal, CinemaTVLayout.pagePadding)
        .padding(.top, CinemaSpacing.spacing8)
        .padding(.bottom, CinemaSpacing.spacing5)
        // Without this, up-presses from the first row inside the ScrollView
        // never reach the Done button (separate container — same rule as the
        // Home/Library hero `.focusSection()` requirement).
        .focusSection()
    }

    private var tvFocusColorScheme: ColorScheme {
        themeManager.darkModeEnabled ? .dark : .light
    }
    #endif

    // MARK: - Parental Controls

    private var parentalControlsSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            sectionHeader(loc.localized("privacy.parentalControls"))

            #if os(tvOS)
            VStack(spacing: CinemaSpacing.spacing2) {
                ForEach(ParentalAgeOption.allCases) { option in
                    ageRow(option)
                }
            }
            #else
            VStack(spacing: 0) {
                ForEach(Array(ParentalAgeOption.allCases.enumerated()), id: \.element.id) { index, option in
                    ageRow(option)
                    if index < ParentalAgeOption.allCases.count - 1 {
                        SettingsRowDivider(pastIcon: false)
                    }
                }
            }
            .settingsGroup()
            #endif

            Text(loc.localized("privacy.parentalControls.footer"))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing2)
                .padding(.top, CinemaSpacing.spacing1)
        }
    }

    @ViewBuilder
    private func ageRow(_ option: ParentalAgeOption) -> some View {
        let isSelected = maxContentAge == option.age
        Button {
            if let key = appState.activeAccountKey {
                // The same sequence as below, plus `onAgeCapChanged` (the Seerr
                // session comes back when the cap is lifted).
                appState.setAgeCap(option.age, forAccountKey: key)
            } else {
                maxContentAge = option.age
                appState.apiClient.applyContentRatingLimit(maxAge: option.age)
                // The widget and the Top Shelf read the cap from the shared session
                // blob, and nothing else republishes it on a settings change — so
                // without this the new ceiling would only reach them at the next
                // login or foreground (#230).
                appState.republishExtensionSession()
                NotificationCenter.default.post(name: .cinemaxShouldRefreshCatalogue, object: nil)
            }
        } label: {
            HStack {
                Text(loc.localized(option.localizationKey))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurface)

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: CinemaScale.pt(16), weight: .bold))
                        .foregroundStyle(themeManager.accent)
                }
            }
            .padding(.horizontal, Self.rowPadding)
            #if os(tvOS)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(
                isFocused: focusedRow == .age(option.age),
                accent: themeManager.accent,
                animated: motionEffects,
                colorScheme: tvFocusColorScheme
            )
            #else
            .padding(.vertical, CinemaSpacing.spacing3)
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        #if os(tvOS)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedRow, equals: .age(option.age))
        #endif
    }

    // MARK: - Lock

    /// Turns the age cap above from a suggestion into a control: without it
    /// anybody holding the device can set it back to « Sans restriction » in
    /// three taps.
    ///
    /// The footer points at the server's own per-user `maxParentalRating`
    /// deliberately. This lock covers the app on this device; deleting and
    /// reinstalling drops both the cap and the stored session (so signing back
    /// in costs the Jellyfin password), but a limit that no client can lift at
    /// all is a server-side one, and saying so is more useful than implying this
    /// is airtight.
    private var lockSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            sectionHeader(loc.localized("privacy.lock"))

            #if os(tvOS)
            VStack(spacing: CinemaSpacing.spacing2) {
                lockRows
            }
            #else
            VStack(spacing: 0) {
                lockRows
            }
            .settingsGroup()
            #endif

            Text(loc.localized("privacy.lock.footer"))
                .font(CinemaFont.label(.medium))
                .foregroundStyle(CinemaColor.onSurfaceVariant)
                .padding(.horizontal, CinemaSpacing.spacing2)
                .padding(.top, CinemaSpacing.spacing1)
        }
    }

    @ViewBuilder
    private var lockRows: some View {
        lockToggleRow(
            icon: "lock.shield",
            label: loc.localized("privacy.lock.enable"),
            subtitle: loc.localized(parentalLock.isEnabled ? "privacy.lock.disable" : "privacy.lock.enable.subtitle"),
            isOn: parentalLock.isEnabled,
            focusTarget: .lockEnable
        ) {
            if parentalLock.isEnabled {
                parentalLock.disable()
                toasts.info(loc.localized("privacy.lock.disabled"))
            } else {
                isEnrollingLock = true
            }
        }

        if parentalLock.isEnabled {
            #if !os(tvOS)
            if ParentalLockController.biometricsAvailable {
                rowDivider
                lockToggleRow(
                    icon: "faceid",
                    label: loc.localized("privacy.lock.biometrics"),
                    // Says WHY the switch is off when the enrolled faces /
                    // fingers changed and the PIN unlock turned it off. A toast
                    // would be seen now (toasts have their own window) but would
                    // be gone by the time the parent looks; the reason belongs
                    // on the switch it explains.
                    subtitle: loc.localized(parentalLock.biometricSetChanged
                        ? "privacy.lock.biometrics.reset"
                        : "privacy.lock.biometrics.subtitle"),
                    isOn: parentalLock.biometricsEnabled,
                    focusTarget: .lockBiometrics
                ) {
                    parentalLock.acknowledgeBiometricSetChange()
                    parentalLock.setBiometricsEnabled(!parentalLock.biometricsEnabled)
                }
            }
            rowDivider
            #endif

            lockToggleRow(
                icon: "number.square",
                label: loc.localized("privacy.lock.change"),
                // A PIN enrolled with 4 or 5 digits before the minimum rose to
                // 6 still works; this is the one place that asks for a longer one.
                subtitle: parentalLock.suggestsLongerPIN ? loc.localized("privacy.lock.change.tooShort") : nil,
                isOn: nil,
                focusTarget: .lockChange
            ) {
                isEnrollingLock = true
            }
        }
    }

    /// One lock row. `isOn == nil` renders an action row (chevron) instead of a
    /// toggle — the two shapes differ only by their trailing accessory, and a
    /// second near-identical builder would drift from this one.
    @ViewBuilder
    private func lockToggleRow(
        icon: String,
        label: String,
        subtitle: String?,
        isOn: Bool?,
        focusTarget: FocusTargetAlias,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            Haptics.tap()
        } label: {
            HStack(spacing: Self.rowSpacing) {
                rowIcon(systemName: icon, color: themeManager.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                    if let subtitle {
                        Text(subtitle)
                            .font(CinemaFont.label(.medium))
                            .foregroundStyle(CinemaColor.onSurfaceVariant)
                            .multilineTextAlignment(.leading)
                    }
                }

                Spacer()

                if let isOn {
                    CinemaToggleIndicator(isOn: isOn, accent: themeManager.accent, animated: motionEffects)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                        .foregroundStyle(CinemaColor.outlineVariant)
                }
            }
            .padding(.horizontal, Self.rowPadding)
            .padding(.vertical, CinemaSpacing.spacing3)
            #if os(tvOS)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(
                isFocused: focusedRow == focusTarget,
                accent: themeManager.accent,
                animated: motionEffects,
                colorScheme: tvFocusColorScheme
            )
            #else
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        // Collapse to one VoiceOver element with toggle semantics — the bare
        // `CinemaToggleIndicator` is purely visual (same pattern as the search
        // history row above).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn.map { loc.localized($0 ? "a11y.toggle.on" : "a11y.toggle.off") } ?? "")
        .accessibilityAddTraits(isOn == nil ? [] : .isToggle)
        #if os(tvOS)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedRow, equals: focusTarget)
        #endif
    }

    // MARK: - Search history

    /// Privacy toggle for recent-search capture on the Search screen. Turning
    /// it OFF also wipes whatever was already stored — keeping stale queries
    /// around after the user opted out would defeat the point of the toggle.
    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            sectionHeader(loc.localized("privacy.search"))

            #if os(tvOS)
            // Whole-row toggle button (same shape as `tvGlassToggle`) — a
            // focusable inner control inside a non-focusable row would get the
            // system white platter around the bare pill.
            Button {
                toggleSearchHistory()
            } label: {
                searchHistoryRowContent
                    .padding(.horizontal, Self.rowPadding)
                    .padding(.vertical, CinemaSpacing.spacing3)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .tvSettingsFocusable(
                        isFocused: focusedRow == .searchHistory,
                        accent: themeManager.accent,
                        animated: motionEffects,
                        colorScheme: tvFocusColorScheme
                    )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .hoverEffectDisabled()
            .focused($focusedRow, equals: .searchHistory)
            // Collapse to one VoiceOver element with toggle semantics — the
            // bare `CinemaToggleIndicator` is purely visual (same pattern as
            // `SettingsRowHelpers`; activation is the Button itself here).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.localized("privacy.saveSearchHistory"))
            .accessibilityValue(loc.localized(saveSearchHistory ? "a11y.toggle.on" : "a11y.toggle.off"))
            .accessibilityAddTraits(.isToggle)
            #else
            // The whole row toggles, not just the pill (same shape as `iOSToggleRow`).
            Button {
                toggleSearchHistory()
            } label: {
                searchHistoryRowContent
                    .padding(.horizontal, Self.rowPadding)
                    .padding(.vertical, CinemaSpacing.spacing3)
                    .settingsGroup()
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.selection, trigger: saveSearchHistory)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.localized("privacy.saveSearchHistory"))
            .accessibilityValue(loc.localized(saveSearchHistory ? "a11y.toggle.on" : "a11y.toggle.off"))
            .accessibilityAddTraits(.isToggle)
            .accessibilityAction {
                toggleSearchHistory()
                Haptics.tap()
            }
            #endif
        }
    }

    private var searchHistoryRowContent: some View {
        HStack(spacing: Self.rowSpacing) {
            rowIcon(systemName: "clock.arrow.circlepath", color: themeManager.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(loc.localized("privacy.saveSearchHistory"))
                    .font(CinemaFont.label(.large))
                    .foregroundStyle(CinemaColor.onSurface)
                Text(loc.localized("privacy.saveSearchHistory.subtitle"))
                    .font(CinemaFont.label(.medium))
                    .foregroundStyle(CinemaColor.onSurfaceVariant)
                    .multilineTextAlignment(.leading)
            }

            Spacer()

            CinemaToggleIndicator(isOn: saveSearchHistory, accent: themeManager.accent, animated: motionEffects)
        }
    }

    private func toggleSearchHistory() {
        saveSearchHistory.toggle()
        if !saveSearchHistory {
            // Every server's list, not just the active one: turning capture off
            // is a privacy promise, and history is per-server now.
            SearchHistoryStore.clearAll()
        }
    }

    // MARK: - Connected Devices entry

    private var connectedDevicesLink: some View {
        NavigationLink {
            ConnectedDevicesList()
        } label: {
            HStack(spacing: Self.rowSpacing) {
                rowIcon(systemName: "laptopcomputer.and.iphone", color: themeManager.accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.localized("privacy.activeSessions"))
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.onSurface)
                    Text(loc.localized("privacy.activeSessions.subtitle"))
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: CinemaScale.pt(15), weight: .semibold))
                    .foregroundStyle(CinemaColor.outlineVariant)
            }
            .padding(.horizontal, Self.rowPadding)
            .padding(.vertical, CinemaSpacing.spacing3)
            #if os(tvOS)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(
                isFocused: focusedRow == .devices,
                accent: themeManager.accent,
                animated: motionEffects,
                colorScheme: tvFocusColorScheme
            )
            #else
            .settingsGroup()
            #endif
        }
        .buttonStyle(.plain)
        #if os(tvOS)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedRow, equals: .devices)
        #endif
    }

    // MARK: - Maintenance (destructive)

    private var maintenanceSection: some View {
        VStack(alignment: .leading, spacing: CinemaSpacing.spacing2) {
            sectionHeader(loc.localized("privacy.maintenance"))

            #if os(tvOS)
            VStack(spacing: CinemaSpacing.spacing2) {
                clearContinueWatchingRow
                clearImageCacheRow
            }
            #else
            VStack(spacing: 0) {
                clearContinueWatchingRow
                rowDivider
                clearImageCacheRow
            }
            .settingsGroup()
            #endif
        }
    }

    private var clearContinueWatchingRow: some View {
        destructiveRow(
            icon: "play.slash",
            label: loc.localized("privacy.clearContinueWatching"),
            subtitle: loc.localized("privacy.clearContinueWatching.subtitle"),
            isBusy: isClearingContinueWatching,
            focusTarget: .clearContinueWatching
        ) {
            showClearContinueWatchingAlert = true
        }
    }

    private var clearImageCacheRow: some View {
        destructiveRow(
            icon: "photo.stack",
            label: loc.localized("privacy.clearImageCache"),
            subtitle: loc.localized("privacy.clearImageCache.subtitle"),
            isBusy: false,
            focusTarget: .clearImageCache
        ) {
            showClearImageCacheAlert = true
        }
    }

    /// Focus-target parameter type for the lock rows. On tvOS it is the real
    /// `FocusTarget`; on iOS there is no focus machinery, so the rows take the
    /// same shape and ignore it — one builder, one signature.
    #if os(tvOS)
    private typealias FocusTargetAlias = FocusTarget
    #else
    private enum FocusTargetAlias {
        case lockEnable
        case lockBiometrics
        case lockChange
    }
    #endif

    #if os(tvOS)
    private typealias RowFocusTarget = FocusTarget
    #else
    /// iOS has no focus machinery here — a stand-in so `destructiveRow` keeps
    /// one signature across platforms.
    private enum RowFocusTarget {
        case clearContinueWatching
        case clearImageCache
    }
    #endif

    @ViewBuilder
    private func destructiveRow(
        icon: String,
        label: String,
        subtitle: String,
        isBusy: Bool,
        focusTarget: RowFocusTarget,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Self.rowSpacing) {
                rowIcon(systemName: icon, color: CinemaColor.error)

                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(CinemaFont.label(.large))
                        .foregroundStyle(CinemaColor.error)
                    Text(subtitle)
                        .font(CinemaFont.label(.medium))
                        .foregroundStyle(CinemaColor.onSurfaceVariant)
                        .multilineTextAlignment(.leading)
                }

                Spacer()

                if isBusy {
                    ProgressView()
                        .tint(CinemaColor.error)
                }
            }
            .padding(.horizontal, Self.rowPadding)
            .padding(.vertical, CinemaSpacing.spacing3)
            #if os(tvOS)
            .frame(maxWidth: .infinity, minHeight: 80)
            .tvSettingsFocusable(
                isFocused: focusedRow == focusTarget,
                accent: themeManager.accent,
                animated: motionEffects,
                colorScheme: tvFocusColorScheme
            )
            #else
            .contentShape(Rectangle())
            #endif
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        #if os(tvOS)
        .focusEffectDisabled()
        .hoverEffectDisabled()
        .focused($focusedRow, equals: focusTarget)
        #endif
    }

    // MARK: - Shared row chrome

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(CinemaFont.dynamicLabel(.small))
            .foregroundStyle(CinemaColor.onSurfaceVariant)
            .tracking(1.2)
            .padding(.horizontal, CinemaSpacing.spacing2)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
    }

    /// The symbol, in the row's `HStack(spacing: Self.rowSpacing)`.
    private func rowIcon(systemName: String, color: Color) -> some View {
        #if os(iOS)
        iOSRowIcon(systemName: systemName, color: color)
        #else
        Image(systemName: systemName)
            .font(.system(size: CinemaScale.pt(20), weight: .medium))
            .foregroundStyle(color)
            .frame(width: 38)
        #endif
    }

    #if os(iOS)
    /// The symbol brings its own gap.
    private static let rowSpacing: CGFloat = 0
    private static let rowPadding = CinemaSpacing.spacing3

    private var rowDivider: some View { iOSSettingsDivider }
    #else
    private static let rowSpacing = CinemaSpacing.spacing3
    private static let rowPadding = CinemaSpacing.spacing4
    #endif

    // MARK: - Actions

    private func clearContinueWatching() async {
        guard let userId = appState.currentUserId else { return }
        isClearingContinueWatching = true
        defer { isClearingContinueWatching = false }
        // The resume list is a small window (~10 items) and the mutation is
        // idempotent, so iterate sequentially. Track per-item failures so a
        // partial failure is visible instead of pretending everything cleared.
        let resume: [BaseItemDto]
        do {
            resume = try await appState.apiClient.getResumeItems(userId: userId, limit: 50)
        } catch {
            toasts.error(loc.localized("toast.continueWatchingClearFailed"))
            return
        }
        var failures = 0
        for item in resume {
            guard let id = item.id else { continue }
            do {
                try await appState.apiClient.markItemUnplayed(itemId: id, userId: userId)
            } catch {
                failures += 1
            }
        }
        // Clearing Continue Watching only resets resume-position userData — it
        // changes no catalogue content — so it's a tier-2 event: Home refreshes
        // just its resume/next-up/favorites rails, not the genre fan-out.
        NotificationCenter.default.post(name: .cinemaxItemUserDataChanged, object: nil)
        if failures == 0 {
            toasts.success(loc.localized("toast.continueWatchingCleared"))
        } else {
            toasts.error(loc.localized("toast.continueWatchingClearPartial"))
        }
    }

    private func clearImageCache() {
        ImagePipeline.shared.cache.removeAll()
        toasts.success(loc.localized("toast.imageCacheCleared"))
    }
}

// MARK: - Age option

/// Selectable caps for the Parental Controls picker. Order matches the menu.
enum ParentalAgeOption: Int, CaseIterable, Identifiable {
    case all  = 0
    case age10 = 10
    case age12 = 12
    case age14 = 14
    case age16 = 16
    case age18 = 18

    var id: Int { rawValue }
    var age: Int { rawValue }
    var localizationKey: String {
        switch self {
        case .all:   return "privacy.age.all"
        case .age10: return "privacy.age.over10"
        case .age12: return "privacy.age.over12"
        case .age14: return "privacy.age.over14"
        case .age16: return "privacy.age.over16"
        case .age18: return "privacy.age.over18"
        }
    }
}

