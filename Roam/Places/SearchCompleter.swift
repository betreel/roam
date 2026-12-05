import Foundation
import MapKit

/// One-shot async wrapper around `MKLocalSearchCompleter`: Apple Maps' own type-ahead, in Apple Maps' order (what's
/// near you first, famous places anywhere still found).
@MainActor
final class SearchCompleter: NSObject, MKLocalSearchCompleterDelegate {
    enum Kind: String {
        /// What Apple Maps' search box suggests: places to go (businesses, landmarks, parks, mountains, lakes) and
        /// towns, ranked together.
        case everything
        /// Towns and cities, so "Portland" gives each same-name city as its own labelled suggestion.
        case towns
    }

    private let completer = MKLocalSearchCompleter()
    private let kind: Kind
    private var continuation: CheckedContinuation<[MKLocalSearchCompletion], Error>?

    init(kind: Kind, region: MKCoordinateRegion?) {
        self.kind = kind
        super.init()
        completer.delegate = self
        switch kind {
        case .everything:
            completer.resultTypes = [.pointOfInterest, .physicalFeature, .address]
            completer.addressFilter = MKAddressFilter(including: [.locality])
        case .towns:
            completer.resultTypes = .address
            completer.addressFilter = MKAddressFilter(including: [.locality])
        }
        if let region { completer.region = region }
    }

    func completions(for query: String) async throws -> [MKLocalSearchCompletion] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.completer.queryFragment = query
            }
        } onCancel: {
            Task { @MainActor in
                self.completer.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<[MKLocalSearchCompletion], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        let length = completer.queryFragment.count
        Task { @MainActor in
            // How long the query was and how many suggestions came back, never the words.
            Log.action("search.suggestions", ["kind": self.kind.rawValue, "query_length": "\(length)", "results": "\(results.count)"])
            self.finish(.success(results))
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Log.error("search.suggestions", error)
        Task { @MainActor in self.finish(.failure(error)) }
    }
}

/// Suggestions already looked up, so typing on ("University of Wat" → "University of Waterloo") doesn't fetch the same
/// place again. MapKit limits how many lookups an app makes a minute.
actor ResolvedSuggestions {
    private var items: [String: MKMapItem] = [:]

    func item(for key: String) -> MKMapItem? { items[key] }

    func store(_ item: MKMapItem, for key: String) {
        if items.count > 300 { items.removeAll() }
        items[key] = item
    }
}
