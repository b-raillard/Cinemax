# Shared/Screens — where each screen's rules live

This folder is flat, so its features cannot each have a `CLAUDE.md`. **Before editing a screen, open the rules file for it** (they are not loaded automatically):

| Screen / feature | Rules |
|---|---|
| `ServerSetupScreen`, `LoginScreen`, `PreAuthChrome`, `QuickConnect*`, `ServerHelpSheet`, `ServerDiscoverySheet`, `ServersScreen`, `ServerEntryEditing`, `UserSwitchSheet`, `OnboardingScreen` | `docs/rules/server-setup-and-multi-server.md` |
| `MovieLibraryScreen.swift` (`MediaLibraryScreen`), `Library*`, `MediaCardContextMenu`, `CardActionPresenter` | `docs/rules/media-library.md` |
| `LibraryHubScreen` (the « Bibliothèque » hub tab) | `docs/rules/media-library.md` (+ the hub RULE in `Shared/Navigation/CLAUDE.md`) |
| `MediaDetailScreen`, `MediaDetail*`, `SubtitleSearchSheet`, `PersonDetailScreen` | `docs/rules/media-detail.md` |
| `MediaDetailRemotePlay`, `RemoteControlListener` | `docs/rules/remote-control.md` |
| `HomeScreen`, `FavoritesScreen`, `WatchedHistoryScreen`, `SeasonCollectionScreen`, `SeasonRequestsScreen` | `docs/rules/home.md` (+ the season request row RULE in `Shared/Seerr/CLAUDE.md`) (+ the Watch History bullet in `Settings/CLAUDE.md`) |
| `SearchScreen` | `docs/rules/search.md` |
| `AddToPlaylistSheet`, `PlaylistAddTitlesSheet`, `PlaylistDetailScreen`, `PlaylistCard`, `PlaylistManagement`, `LibraryFolderBrowseScreen` | `docs/rules/playlists.md` (+ the Collections / Playlists RULE in `Shared/Navigation/CLAUDE.md`) |
| `WatchTogetherLobby`, `MediaDetailWatchTogether` | `VideoPlayer/CLAUDE.md` → SyncPlay / Watch Together |
| `PrivacySecurityScreen`, `PrivacySecurityConnectedDevicesList`, `ProfileScreen`, `LicensesView` | `Settings/CLAUDE.md` |
| `Accounts/` (switcher, « Qui regarde ? », account management) | `docs/rules/server-setup-and-multi-server.md` → Multi-account |
| `Pro/` (`ProScreen`, `ProPurchaseBlock`, `ProUpsellSheet`) | `Shared/Entitlements/CLAUDE.md` |
| `LiveTvScreen`, `LiveTvHeroSection`, `LiveTvPage`, `LiveChannelListScreen`, `LiveChannelScheduleScreen`, `LiveChannelContextMenu` (the « TV » tab), the channel branch of `MediaDetailScreen` (inbound « Lire sur… » of a channel) | `docs/rules/live-tv.md` (+ `docs/rules/remote-control.md` for the inbound request) |
| `VideoPlayerView`, `PlayLink` | `VideoPlayer/CLAUDE.md` |

Any UI change also reads `Shared/DesignSystem/CLAUDE.md`. The sub-folders `VideoPlayer/`, `Settings/` and `Admin/` carry their own `CLAUDE.md`, loaded automatically.
