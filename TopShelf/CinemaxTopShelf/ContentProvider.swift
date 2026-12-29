import TVServices
import Foundation
import os

private let logger = Logger(subsystem: "com.cinemax", category: "TopShelf")

// Apple TV Top Shelf: a full-screen carousel above the app icon when the app
// sits in the dock's top row — titles in progress, then next up, then recently
// added. `ShelfLoader` reads the session, runs the queries and composes the
// pages; what is shown and said is `TopShelfCarousel`'s; this file only hands it
// to tvOS. A page is a picture composed with all its text on it
// (`ShelfPicture`), or the Jellyfin image endpoint, which the system fetches
// itself; and both buttons of an item deep-link via cinemax://item/{id}: there is
// no play link, on purpose (`Shared/Intents/CLAUDE.md`).
/// Stable ObjC name: `NSExtensionPrincipalClass` resolution of Swift
/// module-qualified names ("CinemaxTopShelf.ContentProvider") proved flaky
/// here — the extension process launched and exited within ~60ms without
/// ever instantiating the provider. `@objc(ContentProvider)` + the plain
/// class name in Info.plist removes the demangling dependency entirely.
@objc(ContentProvider)
final class ContentProvider: TVTopShelfContentProvider {
    override init() {
        super.init()
        logger.info("TopShelf ▸ ContentProvider instantiated")
    }

    /// Wraps the framework's non-Sendable completion so it can cross into the
    /// fetch Task (`@unchecked Sendable` box around a once-called handler). Safe:
    /// the handler is invoked exactly once, and TVServices documents no queue
    /// affinity for it.
    private final class HandlerBox: @unchecked Sendable {
        let call: ((any TVTopShelfContent)?) -> Void
        init(call: @escaping ((any TVTopShelfContent)?) -> Void) {
            self.call = call
        }
    }

    // Completion-based override (not the async variant): `TVTopShelfContent`
    // isn't Sendable, so returning it from a nonisolated async override trips
    // strict concurrency. Content is built and handed off inside one Task region.
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        let handler = HandlerBox(call: completionHandler)
        Task { await ContentProvider.run(handler: handler) }
    }

    private static func run(handler: HandlerBox) async {
        logger.info("TopShelf ▸ loadTopShelfContent invoked")
        guard let shelf = await ShelfLoader.load(as: .extension) else {
            // No session snapshot visible from the extension. Either the app
            // hasn't been opened since install, or the shared
            // keychain-access-group isn't provisioned (each side then
            // writes/reads its own private items). A diagnostic tile beats a
            // silent static image.
            handler.call(diagnosticContent(
                fr: "Ouvrez JellyGlass pour activer cette rangée",
                en: "Open JellyGlass to enable this row",
                de: "Öffne JellyGlass, um diese Reihe zu aktivieren"
            ))
            return
        }
        deliver(shelf, handler: handler)
        shelf.cleanUp()
    }

    /// Synchronous tail: builds the (non-Sendable) shelf content and hands it
    /// to the framework callback in one region the isolation checker accepts.
    private static func deliver(_ shelf: ShelfLoader.Shelf, handler: HandlerBox) {
        switch shelf.outcome {
        case .unreachable:
            // Session OK but the server didn't answer (network / auth / TLS).
            handler.call(diagnosticContent(
                fr: "Serveur Jellyfin inaccessible",
                en: "Jellyfin server unreachable",
                de: "Jellyfin-Server nicht erreichbar"
            ))
        case .nothing:
            // Genuinely nothing to show — the static image is correct.
            handler.call(nil)
        case .titles(let entries):
            handler.call(makeContent(entries: entries, shelf: shelf))
        }
    }

    /// Single text-only tile naming the failing branch — selecting it opens
    /// the app. Visible only while the shelf is broken/un-activated.
    private static func diagnosticContent(fr: String, en: String, de: String) -> any TVTopShelfContent {
        let item = TVTopShelfSectionedItem(identifier: "cinemax.diagnostic")
        item.title = localized(fr: fr, en: en, de: de)
        item.imageShape = .square
        if let url = URL(string: "cinemax://home") {
            item.displayAction = TVTopShelfAction(url: url)
        }
        let section = TVTopShelfItemCollection(items: [item])
        section.title = "JellyGlass"
        return TVTopShelfSectionedContent(sections: [section])
    }

    private static func makeContent(entries: [TopShelfCarousel.Entry], shelf: ShelfLoader.Shelf) -> any TVTopShelfContent {
        let pages = shelf.pages, language = ShelfLoader.language
        let items = entries.map { entry -> TVTopShelfCarouselItem in
            let item = entry.item
            let page = TVTopShelfCarouselItem(identifier: item.id)
            // Not drawn by tvOS 27.2: VoiceOver's. The picture says them.
            page.contextTitle = TopShelfCarousel.contextTitle(entry, language)
            page.title = TopShelfCarousel.title(item)
            page.summary = TopShelfCarousel.summary(entry, language, isOnPicture: pages[item.id] != nil)
            page.genre = TopShelfCarousel.genre(item)
            page.duration = TopShelfCarousel.duration(item)
            page.creationDate = TopShelfCarousel.creationDate(item)
            page.mediaOptions = mediaOptions(TopShelfCarousel.quality(item))
            if let picture = pages[item.id] {
                page.setImageURL(picture, for: .screenScale1x)
                page.setImageURL(picture, for: .screenScale2x)
            } else if let artwork = TopShelfCarousel.artwork(for: item) {
                // `maxWidth` never enlarges: a 1920 px backdrop is served as it
                // is to both scales (measured, 10.11).
                for (traits, width) in [(TVTopShelfItem.ImageTraits.screenScale1x, 1920), (.screenScale2x, 3840)] {
                    page.setImageURL(ShelfLoader.imageURL(session: shelf.session, artwork: artwork, maxWidth: width), for: traits)
                }
            }
            if let deepLink = URL(string: "cinemax://item/\(item.id)") {
                page.displayAction = TVTopShelfAction(url: deepLink)
                page.playAction = TVTopShelfAction(url: deepLink)
            }
            return page
        }
        let style = TopShelfCarousel.style(pages: pages.count, entries: entries.count)
        return TVTopShelfCarouselContent(style: style == .buttonsAtOnce ? .actions : .details, items: items)
    }

    private static func mediaOptions(_ quality: TopShelfCarousel.Quality) -> TVTopShelfCarouselItem.MediaOptions {
        var options: TVTopShelfCarouselItem.MediaOptions = []
        switch quality.resolution {
        case .highDefinition: options.insert(.videoResolutionHD)
        case .ultraHD: options.insert(.videoResolution4K)
        case nil: break
        }
        switch quality.range {
        case .hdr: options.insert(.videoColorSpaceHDR)
        case .dolbyVision: options.insert(.videoColorSpaceDolbyVision)
        case nil: break
        }
        if quality.atmos { options.insert(.audioDolbyAtmos) }
        return options
    }

    private static func localized(fr: String, en: String, de: String) -> String {
        ShelfLoader.language.text(fr: fr, en: en, de: de)
    }
}
