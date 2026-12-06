import SwiftUI

/// A 48pt glass circle with `wifi.slash`, at the top right beside the bug button on every page, while the phone has no
/// connection. Nothing to tap; it goes when the connection comes back.
struct OfflineIndicator: View {
    /// As tall as the search bar beside it (Discover's and Friends' floating rows are 48pt).
    static let size: CGFloat = 48

    @Environment(ConnectionMonitor.self) private var connection
    @State private var pulsing = false

    var body: some View {
        if !connection.isOnline {
            Image(systemName: "wifi.slash")
                // Fixed, so a navigation bar's larger symbol scale doesn't blow it up.
                .font(.system(size: 15))
                .imageScale(.medium)
                .foregroundStyle(Roam.ink)
                .frame(width: Self.size, height: Self.size)
                .floatingBubble(Circle())
                .accessibilityElement()
                .accessibilityLabel("You're offline")
                .accessibilityIdentifier("offline-indicator")
                // A quick red glow when something was tried that needs the connection (dragging the saved map).
                .shadow(color: Roam.signal.opacity(pulsing ? 0.85 : 0), radius: pulsing ? 14 : 0)
                .roamHaptic(.impact(weight: .light), trigger: connection.nudges)
                .onChange(of: connection.nudges) {
                    withAnimation(.easeOut(duration: 0.15)) { pulsing = true }
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        withAnimation(.easeIn(duration: 0.5)) { pulsing = false }
                    }
                }
                .transition(.scale.combined(with: .opacity))
        }
    }
}
