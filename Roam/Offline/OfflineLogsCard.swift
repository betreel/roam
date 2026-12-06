import SwiftUI

/// On your Profile while you have logs saved offline: each place as the standard row. A log waiting to send says so; once
/// sent, a log saved with a feeling has Rank (its comparisons need the connection); one the server turned down says why
/// and has Remove. Tapping a row opens the place.
struct OfflineLogsCard: View {
    @Environment(OfflineLogs.self) private var offlineLogs
    @Environment(ConnectionMonitor.self) private var connection
    @Environment(AppRouter.self) private var router

    var body: some View {
        if !offlineLogs.logs.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(offlineLogs.logs.enumerated()), id: \.element.id) { index, log in
                    if index > 0 { RowSeparator() }
                    row(log)
                }
            }
            .roamCard(padding: Theme.Spacing.m)
            .accessibilityIdentifier("offline-logs")
        }
    }

    private func row(_ log: OfflineLog) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Button { router.push(.experience(log.experience.id)) } label: {
                HStack(spacing: Theme.Spacing.m) {
                    PlaceThumbnail(id: "offline-\(log.id)", url: log.experience.photoURL, coordinate: log.experience.coordinate,
                                   symbol: log.experience.iconName, size: 48)
                    VStack(alignment: .leading, spacing: -2) {
                        Text(log.experience.name).font(.headline).foregroundStyle(Roam.ink).lineLimit(1).truncationMode(.tail)
                        Text(subtitle(log)).font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tapID("offline-log-place")
            switch log.state {
            case .waiting:
                Image(systemName: "wifi.slash").font(.subheadline).foregroundStyle(Roam.inkMuted).accessibilityHidden(true)
                    // In from the edge, about where the Rank bubble's middle sits on a sent log.
                    .padding(.trailing, Theme.Spacing.l)
            case .needsRanking:
                Button("Rank") { rank(log) }
                    .buttonStyle(PillButtonStyle(tint: PlaceState.visited.markerColor))
                    // Ranking compares with your list on the server, so it waits for the connection, greyed out.
                    .disabled(!connection.isOnline)
                    .opacity(connection.isOnline ? 1 : 0.4)
                    .tapID("offline-log-rank")
            case .failed:
                Button("Remove") { offlineLogs.remove(log.id) }
                    .buttonStyle(PillButtonStyle())
                    .tapID("offline-log-remove")
            }
        }
        .padding(.vertical, Theme.Spacing.s)
    }

    private func subtitle(_ log: OfflineLog) -> String {
        switch log.state {
        case .waiting: return "Uploads when you're back online"
        case .needsRanking: return "Logged"
        case .failed(let message): return message
        }
    }

    /// Just the feeling (starting on the one it was logged with) and the comparisons; the visit is already saved.
    private func rank(_ log: OfflineLog) {
        router.sheet = .log(LogRequest(experience: log.experience, mode: .firstLog, suggestedCategory: log.category,
                                       categoryLocked: true, ranksExistingLog: true, startingFeeling: log.sentiment))
    }
}
