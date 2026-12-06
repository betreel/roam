import SwiftUI

/// A 40pt glass circle with `wifi.slash`, at the top right beside the bug button in the tab tops' floating rows (and
/// welcome, setup, friend search), while the phone has no connection. In a navigation bar the bar shows `symbol` in its
/// own glass instead (`bugReportToolbar`). Nothing to tap; it goes when the connection comes back.
struct OfflineIndicator: View {
    /// The same size as the bug button beside it.
    static let size: CGFloat = 40

    /// The symbol alone, sized like the bar's other symbols (back, recenter).
    static var symbol: some View {
        Image(systemName: "wifi.slash")
            .accessibilityLabel("You're offline")
            .accessibilityIdentifier("offline-indicator")
    }

    @Environment(ConnectionMonitor.self) private var connection

    var body: some View {
        if !connection.isOnline {
            Self.symbol
                .font(.subheadline)
                .foregroundStyle(Roam.ink)
                .frame(width: Self.size, height: Self.size)
                .floatingBubble(Circle())
                .transition(.scale.combined(with: .opacity))
        }
    }
}
