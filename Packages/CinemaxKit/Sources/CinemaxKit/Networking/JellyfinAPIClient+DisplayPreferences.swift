import Foundation
import JellyfinAPI

extension JellyfinAPIClient: UserPreferencesAPI {
    /// Read through `DisplayPreferencesDecoding`, never the SDK's own decoding:
    /// a real server's body does not fit the SDK's type (see there).
    public func getDisplayPreferences(id: String, client: String, userId: String?) async throws -> DisplayPreferencesDto {
        guard let jf = getClient() else { throw JellyfinError.notConnected }
        do {
            let response = try await jf.data(for: Paths.getDisplayPreferences(displayPreferencesID: id, userID: userId, client: client))
            return try DisplayPreferencesDecoding.decode(response.data)
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }

    public func updateDisplayPreferences(_ prefs: DisplayPreferencesDto, id: String, client: String, userId: String?) async throws {
        guard let jf = getClient() else { throw JellyfinError.notConnected }
        do {
            _ = try await jf.send(Paths.updateDisplayPreferences(displayPreferencesID: id, userID: userId, client: client, prefs))
        } catch {
            notifyIfUnauthorized(error)
            throw error
        }
    }
}

/// One JSON value of the app's own, in an entity of its own: a write replaces
/// the whole entity, so two features never share one. Silent — a failed read
/// or write changes nothing.
public extension UserPreferencesAPI {
    /// `nil`: absent, refused, or not answered within `timeout`.
    func customPreference(_ key: String, id: String, client: String, userId: String, timeout: Duration) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask {
                (try? await getDisplayPreferences(id: id, client: client, userId: userId))?.customPrefs?[key]
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = (await group.next()).flatMap { $0 }
            group.cancelAll()
            return first
        }
    }

    /// Reads the value back, lets `merge` build the new one — `nil` writes
    /// nothing — and writes the entity with every other key kept.
    func mergeCustomPreference(
        _ key: String, id: String, client: String, userId: String,
        isolation: isolated (any Actor)? = #isolation, _ merge: (String?) -> String?
    ) async {
        guard let dto = try? await getDisplayPreferences(id: id, client: client, userId: userId),
              let value = merge(dto.customPrefs?[key]) else { return }
        var next = dto
        next.customPrefs = (dto.customPrefs ?? [:]).merging([key: value]) { $1 }
        next.id = id
        next.client = client
        try? await updateDisplayPreferences(next, id: id, client: client, userId: userId)
    }
}

/// A DisplayPreferences body as servers send it. Jellyfin injects legacy keys
/// into the `CustomPrefs` of EVERY entity, two of them `null` (`tvhome`,
/// `dashboardTheme` — body measured on 10.11.0 on 2026-11-07, and the same
/// read failure logged against a 12.2.0 server); the SDK
/// types `customPrefs` as `[String: String]`, which cannot hold a `null`, so
/// its decoding threw and no preference was ever read. The `null` values are
/// dropped before decoding: a write omits them, and Jellyfin resets an omitted
/// legacy key itself — scoped to the entity written (spec, Spike findings 8).
enum DisplayPreferencesDecoding {
    static func decode(_ data: Data) throws -> DisplayPreferencesDto {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a JSON object"))
        }
        if let prefs = object["CustomPrefs"] as? [String: Any] {
            object["CustomPrefs"] = prefs.filter { !($0.value is NSNull) }
        }
        return try JSONDecoder().decode(DisplayPreferencesDto.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
