import Foundation
#if canImport(UIKit)
import UIKit
#endif

public enum ImageType: String, Sendable {
    case primary = "Primary"
    case backdrop = "Backdrop"
    case thumb = "Thumb"
    case logo = "Logo"
    case banner = "Banner"
}

public struct ImageURLBuilder: Sendable {
    private let serverURL: URL

    public init(serverURL: URL) {
        self.serverURL = serverURL
    }

    /// - Parameter tag: the server's image tag (e.g. `item.imageTags["Primary"]`).
    ///   Passing it appends `&tag=` so the URL changes whenever the underlying
    ///   image does — without it the URL is identical across edits and Nuke
    ///   serves a stale poster/backdrop until the app is reinstalled.
    public func imageURL(itemId: String, imageType: ImageType, maxWidth: Int? = nil, tag: String? = nil) -> URL {
        imageURLRaw(itemId: itemId, imageTypeRaw: imageType.rawValue, maxWidth: maxWidth, tag: tag)
    }

    /// Raw-string overload for admin-only image types (Disc, Art, BoxRear,
    /// Screenshot, Menu, Chapter, Profile) that fall outside the narrower
    /// `CinemaxKit.ImageType`. Admin screens build URLs directly via this;
    /// standard media surfaces keep using the typed overload.
    public func imageURLRaw(itemId: String, imageTypeRaw: String, maxWidth: Int? = nil, tag: String? = nil) -> URL {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
            return serverURL
        }
        components.setEndpointPath("/Items/\(itemId)/Images/\(imageTypeRaw)", preservingBasePathOf: serverURL)

        var queryItems: [URLQueryItem] = []
        if let maxWidth {
            queryItems.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        if let tag, !tag.isEmpty {
            queryItems.append(URLQueryItem(name: "tag", value: tag))
        }
        queryItems.append(URLQueryItem(name: "quality", value: "90"))
        components.queryItems = queryItems.isEmpty ? nil : queryItems

        return components.url ?? serverURL
    }

    /// Returns `maxWidth` based on the device's native screen width in pixels.
    /// Falls back to 1920 when UIKit is unavailable or no scene is active.
    @MainActor
    public static var screenPixelWidth: Int {
        #if canImport(UIKit)
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let scene = windowScenes.first(where: { $0.activationState == .foregroundActive })
            ?? windowScenes.first
        guard let screen = scene?.screen else { return 1920 }
        return Int(screen.bounds.width * screen.scale)
        #else
        1920
        #endif
    }

    /// Pixel width for full-bleed hero backdrops. Capped at 1920 because the
    /// hero sits behind a dark gradient scrim — higher-resolution frames are
    /// invisible but the bytes (and decode memory) are real. Use for hero /
    /// detail / library-hero backdrops, not for foreground imagery.
    @MainActor
    public static var backdropPixelWidth: Int {
        min(screenPixelWidth, 1920)
    }

    // MARK: - Posters

    /// The width EVERY 2:3 poster is asked at — see `posterURL`.
    ///
    /// 540 on an Apple TV drawing at scale 2 (a 4K output): the six-column
    /// grids draw a poster 460 px wide, 486 focused, and 300 was enlarged.
    /// 300 everywhere else: an HD output (scale 1), iPhone and iPad.
    static func posterPixelWidth(isTV: Bool, screenScale: CGFloat) -> Int {
        isTV && screenScale >= 2 ? 540 : 300
    }

    /// Decided ONCE per process, from the first screen seen: a width that
    /// moved mid-session would download again everything already warm.
    @MainActor private static var decidedPosterWidth: Int?

    @MainActor
    public static var posterPixelWidth: Int {
        #if os(tvOS)
        if let decidedPosterWidth { return decidedPosterWidth }
        guard let screen = UIApplication.shared.connectedScenes
            .lazy.compactMap({ ($0 as? UIWindowScene)?.screen }).first else { return 300 }
        let width = posterPixelWidth(isTV: true, screenScale: screen.scale)
        decidedPosterWidth = width
        return width
        #else
        posterPixelWidth(isTV: false, screenScale: 1)
        #endif
    }

    /// A 2:3 poster (film, series, collection), the ONE way to ask for it:
    /// cards, prefetch, menu preview, poster stacks. Nuke keys on the URL, so
    /// a width written at a call site would download the same poster twice.
    /// Not for people, channel logos, stills or backdrops.
    @MainActor
    public func posterURL(itemId: String, tag: String?) -> URL {
        imageURL(itemId: itemId, imageType: .primary, maxWidth: Self.posterPixelWidth, tag: tag)
    }

    /// Builds the URL for a chapter thumbnail. Jellyfin exposes chapter images at
    /// `/Items/{id}/Images/Chapter/{index}` (0-based index into the chapter list).
    public func chapterImageURL(itemId: String, imageIndex: Int, tag: String? = nil, maxWidth: Int? = nil) -> URL {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
            return serverURL
        }
        components.setEndpointPath("/Items/\(itemId)/Images/Chapter/\(imageIndex)", preservingBasePathOf: serverURL)

        var queryItems: [URLQueryItem] = []
        if let maxWidth {
            queryItems.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        if let tag {
            queryItems.append(URLQueryItem(name: "tag", value: tag))
        }
        queryItems.append(URLQueryItem(name: "quality", value: "85"))
        components.queryItems = queryItems.isEmpty ? nil : queryItems

        return components.url ?? serverURL
    }

    /// Builds the URL for a trickplay tile sheet — a JPEG grid of scrub-preview
    /// thumbnails at `/Videos/{itemId}/Trickplay/{width}/{index}.jpg`. The
    /// manifest (`BaseItemDto.trickplay`) describes the grid geometry; tiles
    /// are deliberately tag-less (regenerating trickplay changes the manifest,
    /// and the player re-fetches per session anyway).
    public func trickplayTileURL(itemId: String, width: Int, index: Int, mediaSourceId: String? = nil) -> URL {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
            return serverURL
        }
        components.setEndpointPath("/Videos/\(itemId)/Trickplay/\(width)/\(index).jpg", preservingBasePathOf: serverURL)
        if let mediaSourceId, !mediaSourceId.isEmpty {
            components.queryItems = [URLQueryItem(name: "mediaSourceId", value: mediaSourceId)]
        }
        return components.url ?? serverURL
    }

    /// A user's avatar, at `GET /UserImage?userId=` — the route the 12.0 spec
    /// carries (and the only one jellyfin-sdk-swift generates,
    /// `Paths.getUserImage`). The old `/Users/{userId}/Images/Primary` is
    /// absent from that spec; it is still ROUTED on a 12.0 server (measured on
    /// 2026-09-10 against Jellyfin 12.0: it answers 400 for a bogus id, where
    /// an absent route answers 404), so this is hygiene, not a fix for a
    /// broken avatar. No `ServerVersion` gate: `/UserImage` exists from 10.9,
    /// which is the app's floor.
    ///
    /// Hand-built rather than routed through `Paths.getUserImage` for the two
    /// usual reasons: the URL is handed to Nuke rather than sent by the SDK's
    /// client, and it must keep the sub-path of a sub-path-hosted server
    /// (`setEndpointPath(_:preservingBasePathOf:)`). `maxWidth` / `quality`
    /// are kept — the server's image pipeline reads them here exactly as it did
    /// on the old route, even though the SDK's typed parameters model only
    /// `userId` / `tag` / `format`.
    public func userImageURL(userId: String, tag: String? = nil, maxWidth: Int? = nil) -> URL {
        guard var components = URLComponents(url: serverURL, resolvingAgainstBaseURL: false) else {
            return serverURL
        }
        components.setEndpointPath("/UserImage", preservingBasePathOf: serverURL)

        var queryItems: [URLQueryItem] = [URLQueryItem(name: "userId", value: userId)]
        if let maxWidth {
            queryItems.append(URLQueryItem(name: "maxWidth", value: String(maxWidth)))
        }
        if let tag {
            queryItems.append(URLQueryItem(name: "tag", value: tag))
        }
        queryItems.append(URLQueryItem(name: "quality", value: "90"))
        components.queryItems = queryItems

        return components.url ?? serverURL
    }
}
