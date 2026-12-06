import SwiftUI
import UIKit

/// Roam design tokens: ink on Apple's neutral greys (the grouped background with white cards, as in Maps and
/// Settings). Photos and place-state colours are the only colour.
enum Roam {
    /// Home cities: black (ink), apart from the green, blue and yellow of been, going and saved.
    static var home: Color { ink }
    static let paper = dynamic(light: 0xF2F2F7, dark: 0x000000)
    static let paperRaised = dynamic(light: 0xFCFCFD, dark: 0x1C1C1E)
    static let ink = dynamic(light: 0x111111, dark: 0xF2F2F7)
    static let inkMuted = dynamic(light: 0x6C6C70, dark: 0x98989F)
    static let inkFaint = dynamic(light: 0x8E8E93, dark: 0x636366)
    static let rule = dynamic(light: 0xD1D1D6, dark: 0x38383A)
    static let fill = dynamic(light: 0xE5E5EA, dark: 0x2C2C2E)
    /// The line between rows: Apple's own separator colour, drawn a hairline thick.
    static let separator = Color(uiColor: .separator)
    /// Friends, wherever they're marked (the Friends row, Add friends): orange, apart from the state colours.
    static let friends = Color.orange
    static let onInk = dynamic(light: 0xF2F2F7, dark: 0x000000)
    /// Errors and destructive actions. Dark mode uses Apple's red, a true red on black rather than a washed-out pink.
    static let signal = dynamic(light: 0xB3261E, dark: 0xFF453A)
    /// The raised pill showing the picked choice in a grey track (sliders, segmented choices): white in light mode, and in
    /// dark mode the lighter grey of Apple's own segmented control, since a card-coloured pill vanishes into the track.
    static let knob = dynamic(light: 0xFCFCFD, dark: 0x5A5A5E)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? uiColor(dark) : uiColor(light) })
    }

    private static func uiColor(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// App-facing names for the Roam tokens. Sentiment is carried by icons and words, never colour.
enum Theme {
    static let accent = Roam.ink
    static let liked = Roam.ink
    static let fine = Roam.ink
    /// Errors and destructive actions; sentiment itself is drawn in ink.
    static let disliked = Roam.signal
    static let destructive = Roam.signal

    static let likedFill = Roam.fill
    static let fineFill = Roam.fill
    static let dislikedFill = Roam.fill

    static let secondaryText = Roam.inkMuted

    static let canvas = Roam.paper
    static let groupedCanvas = Roam.paper
    static let card = Roam.paperRaised
    static let raisedCard = Roam.paperRaised
    static let hairline = Roam.rule
    static let subtleFill = Roam.fill
    static let accentFill = Roam.fill
    static let wantAccent = Roam.ink

    static func color(for sentiment: Sentiment) -> Color { Roam.ink }

    static func fill(for sentiment: Sentiment) -> Color { Roam.fill }

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Generous, continuous (squircle) corners like current iOS cards.
    static let cornerRadius: CGFloat = 26
    static let minimumHitTarget: CGFloat = 44
}

extension Font {
    /// Rounded display face used for place names and modal titles.
    static func roamDisplay(_ style: Font.TextStyle = .largeTitle) -> Font {
        .system(style, design: .rounded).weight(.bold)
    }

    static func roamTitle(_ style: Font.TextStyle = .title2) -> Font {
        .system(style, design: .rounded).weight(.bold)
    }
}

/// Primary filled call to action.
struct PrimaryButtonStyle: ButtonStyle {
    /// Destructive final actions pass `Theme.destructive`.
    var fill: Color = Roam.ink
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: 50)
            .padding(.horizontal, Theme.Spacing.xl)
            .foregroundStyle(isEnabled ? Roam.onInk : Roam.inkMuted)
            .background(Capsule().fill(isEnabled ? fill : Roam.fill))
            .opacity(configuration.isPressed ? 0.85 : 1)
            .contentShape(Capsule())
    }
}

/// Outlined secondary action.
struct SecondaryButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: 50)
            .padding(.horizontal, Theme.Spacing.xl)
            .foregroundStyle(isEnabled ? Roam.ink : Roam.inkFaint)
            .background(Capsule().fill(Roam.fill))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// Compact pill used for chips and inline actions; keeps a 44-point hit target and never
/// truncates or wraps its label mid-word.
struct PillButtonStyle: ButtonStyle {
    var isSelected = false
    /// A place-state colour (planned blue, been-there green) for actions that move a place into that state.
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .foregroundStyle(isSelected ? (tint == nil ? Roam.onInk : .white) : (tint ?? Roam.ink))
            .background(Capsule().fill(isSelected ? (tint ?? Roam.ink) : (tint?.opacity(0.14) ?? Roam.fill)))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .frame(minHeight: Theme.minimumHitTarget)
            .contentShape(Rectangle())
    }
}

/// Icon + title for pills (a plain HStack; `Label` drops its title under fixed sizing).
struct PillLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
            Text(title)
        }
    }
}

/// The full-width bubble button's label (+ New trip, + Add visit, Invite a friend, Leave trip): a 44pt capsule filled
/// with the colour at 0.15 opacity, the icon and words in that colour, in the middle. Put it in a plain button (borderless
/// inside a List, so only the bubble takes the tap).
struct BubbleLabel: View {
    let title: String
    let systemImage: String
    let color: Color
    /// Wider glyphs than a + (a person with a badge, say) are drawn a size down so they sit at the +'s size.
    var smallIcon = false

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).font(smallIcon ? .footnote.weight(.semibold) : .headline)
        }
            .font(.headline)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(Capsule().fill(color.opacity(0.15)))
            .contentShape(Capsule())
    }
}

extension EnvironmentValues {
    /// Inside a swipe-up card that isn't fully up, cards are a see-through grey rather than white.
    @Entry var onGlass = false
    /// A swipe-up card resting minimised as dark glass over the globe: text on it goes white. False the moment it's
    /// dragged, when it turns into the ordinary light card glass.
    @Entry var onDarkBubble = false
}

extension View {
    /// Rounded card surface used across lists, sheets and detail sections.
    func roamCard(padding: CGFloat = Theme.Spacing.l) -> some View {
        self.padding(padding).modifier(RoamCardSurface())
    }
}

private struct RoamCardSurface: ViewModifier {
    @Environment(\.onGlass) private var onGlass

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                // On a see-through swipe-up card, nearly solid (white, or the dark card colour) so rows stay readable
                // over the map behind.
                .fill(onGlass ? Theme.raisedCard.opacity(0.85) : Theme.raisedCard))
            // Set apart from the grey background the way Apple does: no border, just a soft shadow all round.
            .shadow(color: .black.opacity(onGlass ? 0 : 0.07), radius: 10, y: 2)
            .animation(.easeInOut(duration: 0.25), value: onGlass)
    }
}

/// A quiet text action beneath a page's main button.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Roam.ink)
            .frame(maxWidth: .infinity, minHeight: Theme.minimumHitTarget)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// The shared look for every sheet: paper behind, with lists and forms showing through.
    func roamSheetStyle() -> some View {
        scrollContentBackground(.hidden)
            .background(Roam.paper)
            .presentationBackground(Roam.paper)
    }
}

/// A titled block of content. Every page section uses this, so headings and spacing match.
struct RoamSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(title).font(.roamTitle(.title3)).foregroundStyle(Roam.ink).accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Identifies a whole screen for UI tests without overwriting child identifiers
    /// (a bare identifier on a container propagates to every child).
    /// Names the screen for UI tests and the beta's event trail: each time it shows, a `screen` event is logged. Pass
    /// `sheet: true` for a sheet or full-screen cover, so it counts as the current screen until it closes (pages pushed
    /// on a tab take their place from AppRouter instead).
    func screenIdentifier(_ identifier: String, sheet: Bool = false) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
            .onAppear {
                let sinceTap = Telemetry.shared.lastTapAt?.elapsedMilliseconds
                if sheet { Telemetry.shared.overlayShown(identifier) }
                Telemetry.shared.record(.screen, identifier, screen: identifier,
                                        props: sinceTap.map { $0 < 10_000 ? ["since_tap_ms": "\($0)"] : [:] } ?? [:])
            }
            .onDisappear { if sheet { Telemetry.shared.overlayClosed(identifier) } }
    }

}

extension View {
    /// Content scrolling under a see-through bar (or the clock) fades out firmly, so it never collides with the title
    /// or the time. iOS 18's bars get their own background on scroll and need nothing.
    @ViewBuilder func solidTopEdge() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectStyle(.hard, for: .top) } else { self }
    }

    /// No system blur where the navigation bar meets this scroll view. A card over a map never scrolls under the bar
    /// (it has its own fade), but iOS 27 draws a hard, frosted band over the top of the screen unless it's turned off.
    @ViewBuilder func noTopEdgeEffect() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}
