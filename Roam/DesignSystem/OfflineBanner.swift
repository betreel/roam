import SwiftUI

/// A small glass capsule just above the tab bar while the phone has no connection. It goes by itself when the
/// connection comes back; nothing to tap.
struct OfflineBanner: View {
    var body: some View {
        Label("Offline", systemImage: "wifi.slash")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Roam.ink)
            .padding(.horizontal, Theme.Spacing.l)
            .frame(height: 36)
            .floatingBubble(Capsule())
            .accessibilityLabel("You're offline")
            .accessibilityIdentifier("offline-banner")
    }
}
