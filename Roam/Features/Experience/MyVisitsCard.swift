import MapKit
import SwiftUI
import UIKit

/// Your logs of a place, as rows like My Places' trips: the visit's first photo with the been mark, its date with the
/// start of its note, and a chevron that opens it in the log screen; swiping it left deletes it. + Add visit runs across
/// the bottom.
struct MyVisitsCard: View {
    let visits: [Visit]
    /// The place's own photo, for a visit with none of its own.
    var placePhotoURL: URL?
    let coordinate: CLLocationCoordinate2D
    var symbol = "mappin"
    var disabled = false
    let onAdd: () -> Void
    let onEdit: (Visit) -> Void
    let onDelete: (Visit) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(visits) { visit in
                SwipeToDelete(disabled: disabled) { onDelete(visit) } content: { row(visit) }
                if visit.id != visits.last?.id { RowSeparator() }
            }
            addButton.padding(.top, Theme.Spacing.s)
        }
        .roamCard(padding: Theme.Spacing.m)
        .accessibilityIdentifier("detail-memories")
    }

    private func photos(_ visit: Visit) -> [MediaRef] { visit.media.sorted { $0.position < $1.position } }

    /// The first photo with the been mark, the date with the note's start under it, and a chevron; tapping opens the
    /// log screen to change it.
    private func row(_ visit: Visit) -> some View {
        Button { onEdit(visit) } label: {
            HStack(spacing: Theme.Spacing.m) {
                ZStack(alignment: .bottomTrailing) {
                    PlaceThumbnail(id: "visit-\(visit.id)", path: photos(visit).first?.path, url: placePhotoURL,
                                   coordinate: coordinate, symbol: symbol, size: 48)
                    StatusMark(state: .visited).scaleEffect(0.75).offset(x: 6, y: 6)
                }
                // The note's start tucked right under the date.
                VStack(alignment: .leading, spacing: -2) {
                    Text(visit.visitDate.displayString).font(.headline).foregroundStyle(Roam.ink).lineLimit(1)
                    if let companions = visit.companions, !companions.isEmpty {
                        Text("With \(companions.map(\.displayName).formatted(.list(type: .and)))")
                            .font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(1)
                    }
                    if !visit.publicNote.isEmpty {
                        Text(visit.publicNote.replacingOccurrences(of: "\n", with: " "))
                            .font(.footnote).foregroundStyle(Roam.inkMuted).lineLimit(1).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Roam.inkMuted).accessibilityHidden(true)
            }
            .padding(.vertical, Theme.Spacing.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityHint("Edit this visit")
        .tapID("detail-edit-visit-\(visit.id.uuidString)")
    }

    /// A light green bubble the full width, like + New trip's in blue.
    private var addButton: some View {
        Button(action: onAdd) {
            BubbleLabel(title: "Add visit", systemImage: "plus", color: PlaceState.visited.markerColor)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .tapID("detail-add-visit-bottom")
    }
}

/// A row that swipes left to show a small red pill, as a list's rows do; swiping far enough deletes straight away.
/// It's for rows in a card, and for rows in a List that want this smaller pill rather than the List's own big one.
/// `label` names it for VoiceOver (Remove for a person, say) and `systemImage` is the pill's icon.
struct SwipeToDelete<Content: View>: View {
    var disabled = false
    var label = "Delete"
    var systemImage = "trash.fill"
    var tapName = "myvisitscard.trash-fill"
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offset: CGFloat = 0
    @State private var settled: CGFloat = 0
    private let reveal: CGFloat = 84

    var body: some View {
        ZStack(alignment: .trailing) {
            if offset < 0 {
                Button(role: .destructive) { delete() } label: {
                    Image(systemName: systemImage)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Capsule().fill(.red))
                }.tapID(tapName)
                .buttonStyle(.plain)
                .frame(width: max(0, -offset - Theme.Spacing.s))
                .padding(.vertical, Theme.Spacing.s)
                .accessibilityLabel(label)
            }
            content()
                .offset(x: offset)
        }
        .clipped()
        // A UIKit pan that only starts on a mostly sideways move: an up or down drag is left to the page's scroll view,
        // and once it starts it cancels the row's tap, so a swipe never also opens the row it slid along with.
        .gesture(HorizontalPan(isEnabled: !disabled) { translation in
            offset = min(0, settled + translation)
        } onEnded: { translation, velocity in
            let end = settled + translation + velocity * 0.2
            withAnimation(.snappy) {
                if end < -reveal * 2.5 { delete(); return }
                offset = end < -reveal / 2 ? -reveal : 0
                settled = offset
            }
        })
        .accessibilityAction(named: Text(label)) { delete() }
    }

    private func delete() {
        withAnimation(.snappy) { offset = 0; settled = 0 }
        onDelete()
    }
}

/// A pan that begins only when the finger moves more sideways than up or down, so a vertical drag that starts on it
/// still scrolls the page around it. It reports the sideways distance as it moves, then the distance and speed at the end.
struct HorizontalPan: UIGestureRecognizerRepresentable {
    var isEnabled = true
    let onChanged: (CGFloat) -> Void
    let onEnded: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .changed: onChanged(translation)
        case .ended: onEnded(translation, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: onEnded(translation, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
