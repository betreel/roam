import SwiftUI

/// Distinct collection states (SPEC R00): loading, populated, genuinely empty, filtered empty,
/// recoverable error and pagination failure. Refresh failures keep current content.
enum LoadPhase<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    var primaryTitle: String?
    var primaryAction: (() -> Void)?
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accent)
                .padding(20)
                .background(Circle().fill(Theme.accentFill))
                .accessibilityHidden(true)
            VStack(spacing: Theme.Spacing.s) {
                Text(title)
                    .font(.roamTitle())
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.body)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: Theme.Spacing.s) {
                if let primaryTitle, let primaryAction {
                    Button(primaryTitle, action: primaryAction).tapID("empty-state.\(primaryTitle.lowercased().replacingOccurrences(of: " ", with: "-"))").buttonStyle(PrimaryButtonStyle(compact: true))
                }
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction).tapID("empty-state.\(secondaryTitle.lowercased().replacingOccurrences(of: " ", with: "-"))").buttonStyle(QuietButtonStyle())
                }
            }
            .frame(maxWidth: 320)
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("empty-state")
    }
}

/// Inline, non-blocking error with retry. Retry never clears filters or scroll.
/// While it's on screen, it tries again by itself when the connection comes back, unless it only dismisses or
/// would redo a change (`retriesOnReconnect: false`).
struct InlineRetryView: View {
    @Environment(ConnectionMonitor.self) private var connection
    let message: String
    var retryTitle = "Try again"
    var retriesOnReconnect: Bool?
    /// For extras someone wouldn't miss (friends who've been, suggestions, a refresh of what's already showing): offline
    /// they show nothing at all.
    var hidesWhenOffline = false
    /// The whole page (nothing else to show): offline, a big centred no-wifi state instead of the quiet line.
    var fillsPage = false
    let retry: () -> Void

    init(message: String, retryTitle: String = "Try again", retriesOnReconnect: Bool? = nil, hidesWhenOffline: Bool = false,
         fillsPage: Bool = false, retry: @escaping () -> Void) {
        self.fillsPage = fillsPage
        self.message = message
        self.retryTitle = retryTitle
        self.retriesOnReconnect = retriesOnReconnect
        self.hidesWhenOffline = hidesWhenOffline
        self.retry = retry
    }

    /// No connection: a quiet line instead of a warning card. The offline circle already says why, and it reloads by
    /// itself when the connection is back.
    private var isOffline: Bool { RoamError.offline.errorDescription.map(message.contains) ?? false }

    var body: some View {
        // Hidden, it's nothing at all (no gap in a spaced stack, no empty list row). What's on screen stays until the
        // page next refreshes.
        if isOffline, hidesWhenOffline { EmptyView() } else { visible }
    }

    private var visible: some View {
        Group {
            if isOffline, fillsPage { offlinePage } else if isOffline { offlineLine } else { card }
        }
        .onChange(of: connection.reconnects) {
            guard retriesOnReconnect ?? (retryTitle != "Dismiss") else { return }
            Log.action("connection.auto_retry")
            retry()
        }
    }

    private var offlinePage: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "wifi.slash").font(.system(size: 44, weight: .light)).foregroundStyle(Roam.inkMuted)
            Text("Not available offline").font(.headline).foregroundStyle(Roam.ink)
            Text("This opens once you're back online.").font(.subheadline).foregroundStyle(Roam.inkMuted)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        // Centred in the screen's height, not tucked at the top.
        .containerRelativeFrame(.vertical, alignment: .center) { height, _ in height * 0.75 }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inline-error")
    }

    private var offlineLine: some View {
        Label("Not available offline", systemImage: "wifi.slash")
            .font(.subheadline)
            .foregroundStyle(Roam.inkMuted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.l)
            .accessibilityIdentifier("inline-error")
    }

    private var card: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.fine)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Button(retryTitle, action: retry)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: Theme.minimumHitTarget)
                    .tapID("retry-button")
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.m)
        .background(RoundedRectangle(cornerRadius: Theme.cornerRadius).fill(Theme.fineFill.opacity(0.6)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inline-error")
    }
}

/// Placeholder rows shown while a collection first loads. Respects Reduce Motion.
struct SkeletonRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 4).frame(width: 180, height: 14)
                RoundedRectangle(cornerRadius: 4).frame(width: 120, height: 10)
                RoundedRectangle(cornerRadius: 4).frame(width: 90, height: 10)
            }
            Spacer()
            Circle().frame(width: 44, height: 44)
        }
        .foregroundStyle(Theme.subtleFill)
        .opacity(reduceMotion ? 0.8 : (pulse ? 0.5 : 1))
        .padding(.vertical, Theme.Spacing.s)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityHidden(true)
    }
}

struct SkeletonList: View {
    var rows = 5

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                SkeletonRow()
                Divider()
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading")
        .accessibilityIdentifier("loading-skeleton")
    }
}

/// Placeholder search results, the shape of the real ones inside the same card: a small icon (places) or an avatar and
/// button (people), the name, and the line under it. Respects Reduce Motion.
struct SkeletonResults: View {
    enum Kind { case places, people }
    var kind: Kind = .places
    var rows = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                HStack(spacing: Theme.Spacing.m) {
                    if kind == .places {
                        RoundedRectangle(cornerRadius: 6).frame(width: 24, height: 24)
                    } else {
                        Circle().frame(width: 48, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        RoundedRectangle(cornerRadius: 4).frame(width: [170, 130, 150, 115][index % 4], height: 15)
                        RoundedRectangle(cornerRadius: 4).frame(width: [110, 90, 120, 80][index % 4], height: 11)
                    }
                    Spacer(minLength: 0)
                    if kind == .people { Capsule().frame(width: 86, height: 34) }
                }
                .frame(minHeight: Theme.minimumHitTarget)
                .padding(.vertical, kind == .places ? Theme.Spacing.xs : Theme.Spacing.s)
                if index < rows - 1 { RowSeparator(inset: (kind == .places ? 24 : 48) + Theme.Spacing.m) }
            }
        }
        .foregroundStyle(Theme.subtleFill)
        .roamCard(padding: Theme.Spacing.m)
        .opacity(reduceMotion ? 0.8 : (pulse ? 0.5 : 1))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading")
        .accessibilityIdentifier("loading-skeleton")
    }
}

/// Placeholder photo cards, the shape of the big photo cards (Discover's cities and places): a 210pt rounded block
/// with the title and subtitle bars at its bottom left. Respects Reduce Motion.
struct SkeletonCards: View {
    var count = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                    .fill(Theme.subtleFill)
                    .frame(height: 210)
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4).frame(width: 170, height: 18)
                            RoundedRectangle(cornerRadius: 4).frame(width: 110, height: 11)
                        }
                        .foregroundStyle(Theme.subtleFill)
                        .padding(Theme.Spacing.l)
                    }
            }
        }
        .opacity(reduceMotion ? 0.8 : (pulse ? 0.5 : 1))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading")
        .accessibilityIdentifier("loading-skeleton")
    }
}

/// Footer shown when the next page fails; existing rows stay visible.
struct PaginationFooter: View {
    let isLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    let loadMore: () -> Void

    var body: some View {
        Group {
            if let errorMessage {
                InlineRetryView(message: errorMessage, retryTitle: "Load more", hidesWhenOffline: true, retry: loadMore)
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
            } else if hasMore {
                Color.clear.frame(height: 1).onAppear(perform: loadMore)
            }
        }
        .padding(.vertical, Theme.Spacing.s)
    }
}

/// Floating List/Map switch.
struct MapListToggle: View {
    @Binding var showsMap: Bool

    var body: some View {
        Button {
            showsMap.toggle()
        } label: {
            Label(showsMap ? "View List" : "View Map", systemImage: showsMap ? "list.bullet" : "map")
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .foregroundStyle(Roam.ink)
                .background(Capsule().fill(Roam.paperRaised))
                .shadow(color: .black.opacity(0.10), radius: 9, y: 6)
        }
        .frame(minHeight: Theme.minimumHitTarget)
        .tapID("map-list-toggle")
    }
}

/// Card for the selected map pin; mirrors the same experience highlighted in the list.
struct SelectedPlaceCard: View {
    let summary: ExperienceSummary
    var onOpen: () -> Void
    var onSave: (() -> Void)?
    var onLog: (() -> Void)?
    var saveState: SaveActionState?
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(alignment: .top) {
                ExperienceRow(name: summary.name, category: summary.category, area: summary.areaLine,
                              score: summary.viewer.myScore, scoreSource: .you,
                              secondaryScore: summary.followingScore,
                              secondarySource: .following(count: summary.followingCount),
                              saveState: saveState, logTitle: summary.viewer.isRated ? "Add visit" : "Log",
                              onOpen: onOpen, onSave: onSave, onLog: onLog)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .frame(width: Theme.minimumHitTarget, height: Theme.minimumHitTarget)
                }.tapID("stateviews.xmark")
                .accessibilityLabel("Close selected place")
            }
        }
        .roamCard(padding: Theme.Spacing.m)
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .accessibilityIdentifier("selected-place-card")
    }
}

/// Destructive confirmation copy is always explicit about what is kept and what is removed.
struct DestructiveConfirmation: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
}
