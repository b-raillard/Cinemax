// Shared BY SOURCE with the Widget and the Top Shelf (listed in their `sources`
// in project.yml): keep this file free of any import.

/// « Masquer les spoilers », the one decision of the app, the Apple TV shelf
/// and the widgets: an episode not watched yet, started or not, shows neither
/// its own photo nor its synopsis. Its number and its title always stay.
public enum EpisodeSpoilerRule {
    public static func hides(isEpisode: Bool, isPlayed: Bool, enabled: Bool) -> Bool {
        enabled && isEpisode && !isPlayed
    }
}
