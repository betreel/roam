import SwiftUI

/// A glass circle with `wifi.slash`, at the top right beside the bug button, while the phone has no connection.
/// Nothing to tap; it goes by itself when the connection comes back. Draws nothing while online.
struct OfflineIndicator: View {
    /// The same size as the bug button and profile picture beside it.
    static let size: CGFloat = 40

    @Environment(ConnectionMonitor.self) private var connection

    var body: some View {
        if !connection.isOnline {
            Image(systemName: "wifi.slash")
                .font(.body)
                .foregroundStyle(Roam.ink)
                .frame(width: Self.size, height: Self.size)
                .floatingBubble(Circle())
                .accessibilityElement()
                .accessibilityLabel("You're offline")
                .accessibilityIdentifier("offline-indicator")
                .transition(.scale.combined(with: .opacity))
        }
    }
}
