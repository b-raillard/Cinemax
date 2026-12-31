import Foundation

/// User-selectable sleep timer duration. Stored as minutes via `@AppStorage("sleepTimerDefaultMinutes")`.
///
/// A value of `0` means disabled. Non-zero values schedule a timer at playback start that
/// pauses the player and prompts "Still watching?" when it fires.
enum SleepTimerOption: Int, CaseIterable, Identifiable {
    case disabled = 0
    case fifteen  = 15
    case thirty   = 30
    case fortyFive = 45
    case sixty    = 60
    case ninety   = 90

    var id: Int { rawValue }

    /// Duration in seconds. Zero for `.disabled`.
    var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    /// Localization key for the picker row label.
    var localizationKey: String {
        switch self {
        case .disabled:  return "sleep.disabled"
        case .fifteen:   return "sleep.15"
        case .thirty:    return "sleep.30"
        case .fortyFive: return "sleep.45"
        case .sixty:     return "sleep.60"
        case .ninety:    return "sleep.90"
        }
    }

    /// Look up the user's default sleep-timer setting. Writes made via `@AppStorage` are reflected.
    static var currentDefault: SleepTimerOption {
        let raw = UserDefaults.standard.integer(forKey: SettingsKey.sleepTimerDefaultMinutes)
        return SleepTimerOption(rawValue: raw) ?? .disabled
    }

    /// Effective duration in seconds for the next playback session. Honors a
    /// developer override (`debug.fastSleepTimer` → 15 s) so the prompt can be
    /// triggered quickly during testing without rewriting every option.
    /// Returns `0` when the timer is disabled and no debug override is active.
    static var currentDefaultSeconds: TimeInterval {
        let fastDebug = UserDefaults.standard.bool(forKey: SettingsKey.debugFastSleepTimer)
        if fastDebug { return 15 }
        return currentDefault.seconds
    }
}

/// When the player's sleep timer starts over, and when it may fire.
enum SleepTimerPolicy {
    /// Whether the count starts over when the player moves to another item.
    ///
    /// Only an episode the viewer CHOSE (previous / next, « Lire maintenant »,
    /// a remote command) proves somebody is awake. One that starts by itself
    /// keeps the count: 30 min over 22 min episodes never fired otherwise. A
    /// channel zap keeps it too (`docs/rules/live-tv.md`). A timer that has
    /// already fired (`isRunning` false) is armed again by an automatic change:
    /// playback only got there because somebody resumed it.
    static func rearmsOnItemChange(isAutomatic: Bool, leavingLive: Bool, isRunning: Bool) -> Bool {
        guard !leavingLive else { return false }
        return !isAutomatic || !isRunning
    }

    /// Out of time while a media is opening, the timer waits for it: a pause
    /// sent then is lost (the open plays), and the prompt would sit over an
    /// episode playing on its own.
    static func fires(remaining: TimeInterval, isOpening: Bool) -> Bool {
        remaining <= 0 && !isOpening
    }

    /// Back in the app after leaving it mid-playback: whether the player is
    /// rebuilt where it was left. A stopped engine is a dead stream — unless
    /// the media ENDED behind the timer's pause (`EpisodeEndAction.hold`):
    /// a rebuild would replay it and forget the end the next play press owes.
    static func rebuildsOnReturn(engineStopped: Bool, sleptLong: Bool, endHeld: Bool) -> Bool {
        !endHeld && (engineStopped || sleptLong)
    }
}
