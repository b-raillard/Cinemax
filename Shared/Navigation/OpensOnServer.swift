import SwiftUI

extension View {
    /// On a `NavigationLink` whose page needs the server (a title, a person, a
    /// player), BEFORE its own `.buttonStyle`: while the server is away the
    /// press asks it first, and nothing opens without an answer
    /// (`ServerAbsence.open`). The link stays the same view, server there or
    /// not — swapped for another, it lost the focus of Apple TV.
    func opensOnServer() -> some View { buttonStyle(OpensOnServerStyle()) }
}

/// Draws nothing itself: the style set after it does.
private struct OpensOnServerStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            ServerAbsence.shared.open { configuration.trigger() }
        } label: {
            configuration.label
        }
    }
}
