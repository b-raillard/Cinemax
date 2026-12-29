import Foundation
import Get
import JellyfinAPI

// Subtitle search on the server's providers — the contract is on
// `SubtitleSearchAPI`. Nothing here is cached or retried: a provider counts the
// requests (OpenSubtitles caps the downloads of a day).

extension JellyfinAPIClient: SubtitleSearchAPI {
    public func searchRemoteSubtitles(itemId: String, language: String) async throws -> [RemoteSubtitleInfo] {
        try await subtitleRequest(Paths.searchRemoteSubtitles(
            itemID: pathSegment(itemId), language: pathSegment(language)))
    }

    public func downloadRemoteSubtitle(itemId: String, subtitleId: String) async throws {
        try await subtitleRequest(Paths.downloadRemoteSubtitles(
            itemID: pathSegment(itemId), subtitleID: pathSegment(subtitleId)))
    }

    /// `value` when it stays inside the path segment it is put in, else a throw:
    /// the SDK writes these strings into the path as they are, Get escapes
    /// neither « / » nor « .. », and the request carries the account's token. A
    /// subtitle's id is `<provider's hash>_<whatever the provider chose>`.
    private func pathSegment(_ value: String) throws -> String {
        let leaving = CharacterSet(charactersIn: "/\\%?#").union(.controlCharacters)
        guard !value.isEmpty, value != ".", value != "..", value.rangeOfCharacter(from: leaving) == nil else {
            throw JellyfinError.malformedRecord
        }
        return value
    }

    public func getMediaSources(itemId: String, userId: String) async throws -> [MediaSourceInfo] {
        var params = Paths.GetItemsParameters(userID: userId)
        params.ids = [itemId]
        params.fields = [.mediaSources]
        params.enableUserData = false
        params.enableImages = false
        params.enableTotalRecordCount = false
        return try await subtitleRequest(Paths.getItems(parameters: params)).items?.first?.mediaSources ?? []
    }

    private func subtitleRequest<T: Decodable & Sendable>(_ request: Request<T>) async throws -> T {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        do {
            return try await client.send(request).value
        } catch Get.APIError.unacceptableStatusCode(403) {
            throw JellyfinError.forbidden
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    private func subtitleRequest(_ request: Request<Void>) async throws {
        guard let client = getClient() else { throw JellyfinError.notConnected }
        do {
            _ = try await client.send(request)
        } catch Get.APIError.unacceptableStatusCode(403) {
            throw JellyfinError.forbidden
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}
