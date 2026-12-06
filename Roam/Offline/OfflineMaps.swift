import ImageIO
import MapKit
import UniformTypeIdentifiers
import SwiftUI
import UIKit

/// Pictures of the map around saved places, one light and one dark, so a place's map still shows offline. Rendered in
/// the background with MapKit's snapshotter while online; the pin is drawn on top when shown, so it's always current.
/// Kept by location in the signed-in account's folder (signing out wipes them), up to `limit` places, oldest out.
@MainActor
final class OfflineMaps {
    /// About 200 KB a picture (HEIC), two a place: 250 places is roughly 100 MB.
    nonisolated static let limit = 250
    /// What each picture covers: a place page's map width (1.5 km), tall enough to fill a phone screen.
    nonisolated static let size = CGSize(width: 402, height: 900)
    nonisolated static let widthMeters: CLLocationDistance = 1_500

    private let storage: AccountStorage
    private let memory = NSCache<NSString, UIImage>()
    var userID: UUID?

    init(storage: AccountStorage) {
        self.storage = storage
        memory.countLimit = 24
    }

    nonisolated static func key(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.4f_%.4f", coordinate.latitude, coordinate.longitude)
    }

    private nonisolated static func folder(_ storage: AccountStorage, userID: UUID) -> URL {
        storage.directory(for: userID).appendingPathComponent("offline-maps", isDirectory: true)
    }

    private nonisolated static func file(_ folder: URL, _ coordinate: CLLocationCoordinate2D, dark: Bool) -> URL {
        folder.appendingPathComponent("\(key(coordinate))-\(dark ? "dark" : "light").heic")
    }

    /// The picture for this spot, read off the main thread. Nil when there isn't one (yet).
    func image(for coordinate: CLLocationCoordinate2D, dark: Bool) async -> UIImage? {
        guard let userID else { return nil }
        let cacheKey = "\(Self.key(coordinate))-\(dark)" as NSString
        if let cached = memory.object(forKey: cacheKey) { return cached }
        let url = Self.file(Self.folder(storage, userID: userID), coordinate, dark: dark)
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
        if let image { memory.setObject(image, forKey: cacheKey) }
        return image
    }

    /// Renders the light and dark pictures for each spot that doesn't have them, one at a time, in the background.
    /// Spots that already have them are marked as just used, so places you keep (trips, wishlist) stay in.
    func render(_ coordinates: [CLLocationCoordinate2D]) async {
        guard let userID else { return }
        let storage = storage
        let folder = Self.folder(storage, userID: userID)
        var made = 0
        for coordinate in coordinates {
            guard self.userID == userID, !Task.isCancelled else { return }
            for dark in [false, true] {
                let url = Self.file(folder, coordinate, dark: dark)
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                    continue
                }
                do {
                    try await Self.snapshot(coordinate, dark: dark, to: url, folder: folder)
                    made += 1
                } catch {
                    Log.error("offline.map_snapshot", error)
                    return
                }
            }
        }
        if made > 0 {
            await Task.detached(priority: .utility) { Self.trim(folder) }.value
            Log.action("offline.maps_rendered", ["pictures": String(made)])
        }
    }

    private nonisolated static func snapshot(_ coordinate: CLLocationCoordinate2D, dark: Bool, to url: URL, folder: URL) async throws {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: widthMeters * size.height / size.width,
                                            longitudinalMeters: widthMeters)
        options.size = size
        options.scale = 1.5
        options.mapType = .standard
        options.pointOfInterestFilter = .includingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let snapshot = try await MKMapSnapshotter(options: options).start()
        try await Task.detached(priority: .utility) {
            guard let data = heic(snapshot.image, quality: 0.45) else { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(values)
            try data.write(to: url, options: [.atomic])
        }.value
    }

    /// HEIC at a set quality: maps are mostly flat colour and lines, so 0.45 still looks clean at a third of the size.
    private nonisolated static func heic(_ image: UIImage, quality: Double) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// Keeps the most recently used `limit` places (two pictures each).
    private nonisolated static func trim(_ folder: URL) {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > limit * 2 else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit * 2) { try? manager.removeItem(at: url) }
    }
}

/// A saved map picture with the place's pin, standing in for the live map offline. Shows a plain tile until the
/// picture loads, and `fallback` when there's none for this spot.
struct OfflineMapPicture<Fallback: View>: View {
    let coordinate: CLLocationCoordinate2D
    var symbol = "mappin"
    var tint: Color = .red
    /// Moves the pin (and map) up by this much, as the live map does to keep clear of a card's text.
    var lift: CGFloat = 0
    @ViewBuilder var fallback: () -> Fallback

    @Environment(AppServices.self) private var services
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    @State private var looked = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .offset(y: -lift)
                        .clipped()
                    // The pin's tip on the spot, which is the picture's centre.
                    pin.offset(y: -lift - 24)
                } else if looked {
                    fallback()
                } else {
                    Roam.fill
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task(id: "\(OfflineMaps.key(coordinate))-\(scheme == .dark)") {
            image = await services.offlineMaps.image(for: coordinate, dark: scheme == .dark)
            looked = true
        }
        .allowsHitTesting(false)
        .accessibilityLabel("Map of where it is")
    }

    private var pin: some View {
        PinShape().fill(tint)
            .overlay(PinShape().stroke(.white, lineWidth: 2.5))
            .overlay(alignment: .top) {
                Image(systemName: symbol).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).frame(height: 36)
            }
            .frame(width: 36, height: 48)
            .shadow(color: .black.opacity(0.2), radius: 3, y: 2)
    }
}
