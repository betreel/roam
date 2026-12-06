import CoreImage
import ImageIO
import MapKit
import UniformTypeIdentifiers
import SwiftUI
import UIKit

/// Pictures of the map around saved places, one light and one dark, so a place's map still shows offline. Rendered in
/// the background with MapKit's snapshotter while online: the map in black and white (so it reads as a still picture,
/// not a live map), with Apple's own marker on the place (black, or white in dark mode). Kept by location in the signed-in account's folder
/// (signing out wipes them), up to `limit` places, oldest out.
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

    /// A place to draw: where it is, and the symbol in its marker.
    struct Spot: Sendable {
        let coordinate: CLLocationCoordinate2D
        let symbol: String
    }

    nonisolated static func key(_ coordinate: CLLocationCoordinate2D) -> String {
        String(format: "%.4f_%.4f", coordinate.latitude, coordinate.longitude)
    }

    private nonisolated static func folder(_ storage: AccountStorage, userID: UUID) -> URL {
        storage.directory(for: userID).appendingPathComponent("offline-map-pictures-4", isDirectory: true)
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
    func render(_ spots: [Spot]) async {
        guard let userID else { return }
        let storage = storage
        let folder = Self.folder(storage, userID: userID)
        // Earlier versions' pictures (colour with hand-drawn pins, then red markers).
        for old in ["offline-maps", "offline-map-pictures", "offline-map-pictures-2", "offline-map-pictures-3", "offline-map-pictures-colour-preview"] {
            try? FileManager.default.removeItem(at: storage.directory(for: userID).appendingPathComponent(old, isDirectory: true))
        }
        var made = 0
        for spot in spots {
            guard self.userID == userID, !Task.isCancelled else { return }
            for dark in [false, true] {
                let url = Self.file(folder, spot.coordinate, dark: dark)
                if FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                    continue
                }
                do {
                    try await Self.snapshot(spot, dark: dark, to: url, folder: folder)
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

    private nonisolated static func snapshot(_ spot: Spot, dark: Bool, to url: URL, folder: URL) async throws {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: spot.coordinate, latitudinalMeters: widthMeters * size.height / size.width,
                                            longitudinalMeters: widthMeters)
        options.size = size
        options.scale = 1.5
        options.mapType = .standard
        options.pointOfInterestFilter = .includingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let snapshot = try await MKMapSnapshotter(options: options).start()
        // Never a picture without its marker: skipped now, it's drawn on the next save.
        guard let marker = await marker(symbol: spot.symbol, dark: dark) else {
            Log.error("offline.map_marker_blank")
            return
        }
        let point = snapshot.point(for: spot.coordinate)
        try await Task.detached(priority: .utility) {
            guard let picture = composite(snapshot.image, marker: marker, at: point),
                  let data = heic(picture, quality: 0.45) else { return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(values)
            try data.write(to: url, options: [.atomic])
        }.value
    }

    /// Apple's own map marker with the place's symbol, as a picture. A marker only draws inside a window, so it's
    /// drawn in a small off-screen one (UIKit, so on the main thread; it's tiny, and each symbol is drawn once).
    @MainActor private static var markers: [String: UIImage] = [:]

    @MainActor private static func marker(symbol: String, dark: Bool) -> UIImage? {
        // Only a handful of symbols are used, so each marker is drawn once and reused.
        let cacheKey = "\(symbol)-\(dark)"
        if let cached = markers[cacheKey] { return cached }
        // A blank capture isn't kept, so the next picture tries again.
        guard let drawn = drawMarker(symbol: symbol, dark: dark) else { return nil }
        markers[cacheKey] = drawn
        return drawn
    }

    /// One small off-screen window, made once and reused; each symbol gets a fresh marker in it (a reused marker draws
    /// the previous symbol).
    @MainActor private static var markerWindow: UIWindow?

    @MainActor private static func drawMarker(symbol: String, dark: Bool) -> UIImage? {
        if markerWindow == nil {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return nil }
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: -500, y: -500, width: 120, height: 120)
            window.backgroundColor = .clear
            window.isUserInteractionEnabled = false
            window.isHidden = false
            markerWindow = window
        }
        guard let window = markerWindow else { return nil }
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let view = MKMarkerAnnotationView(annotation: nil, reuseIdentifier: nil)
        // Black on the light map; white with a black symbol on the dark one, where black would disappear.
        view.markerTintColor = dark ? .white : .black
        view.glyphTintColor = dark ? .black : .white
        view.displayPriority = .required
        view.glyphImage = UIImage(systemName: symbol)
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        view.center = CGPoint(x: 60, y: 60)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        view.layer.displayIfNeeded()
        // No shadows: captured off the map they smudge under the marker.
        func clearShadows(_ layer: CALayer) {
            layer.shadowOpacity = 0
            layer.sublayers?.forEach(clearShadows)
        }
        clearShadows(view.layer)
        CATransaction.flush()
        let bounds = view.bounds.insetBy(dx: -6, dy: -6)
        guard !bounds.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let captured = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        return solidOnly(captured)
    }

    /// Drops the faint see-through parts a marker picks up when captured off the map (a pale box under it), keeping the
    /// solid marker and its white ring.
    @MainActor private static func solidOnly(_ image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width, height = cgImage.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.bindMemory(to: UInt8.self, capacity: width * height * 4) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var solid = 0
        for index in stride(from: 0, to: width * height * 4, by: 4) {
            if pixels[index + 3] < 110 {
                pixels[index] = 0; pixels[index + 1] = 0; pixels[index + 2] = 0; pixels[index + 3] = 0
            } else {
                solid += 1
            }
        }
        // Next to nothing solid: the capture came out blank.
        guard solid > width * height / 30, let cleaned = context.makeImage() else { return nil }
        return UIImage(cgImage: cleaned, scale: image.scale, orientation: .up)
    }

    /// The map in black and white, with the marker's tip on the place.
    private nonisolated static func composite(_ map: UIImage, marker: UIImage, at point: CGPoint) -> UIImage? {
        guard let input = CIImage(image: map) else { return nil }
        let mono = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        guard let grey = CIContext().createCGImage(mono, from: input.extent) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = map.scale
        return UIGraphicsImageRenderer(size: map.size, format: format).image { context in
            UIImage(cgImage: grey, scale: map.scale, orientation: .up).draw(in: CGRect(origin: .zero, size: map.size))
            // A soft shadow so the marker sits on the map (its own was stripped with the off-map smudge).
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: UIColor.black.withAlphaComponent(0.3).cgColor)
            marker.draw(at: CGPoint(x: point.x - marker.size.width / 2, y: point.y - marker.size.height))
        }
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

/// A saved map picture (black and white, with the place's marker) standing in for the live map offline. Shows a
/// plain tile until the picture loads, and `fallback` when there's none for this spot.
struct OfflineMapPicture<Fallback: View>: View {
    let coordinate: CLLocationCoordinate2D
    /// Moves the map (and its marker) up by this much, as the live map does to keep clear of a card's text.
    var lift: CGFloat = 0
    /// Where the map would normally move (a place page): dragging or pinching it pulses the offline circle.
    var nudgesWhenTouched = false
    @ViewBuilder var fallback: () -> Fallback

    @Environment(AppServices.self) private var services
    @Environment(ConnectionMonitor.self) private var connection
    @State private var nudged = false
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
        .allowsHitTesting(nudgesWhenTouched)
        .contentShape(Rectangle())
        // Once per touch: a drag or a pinch says it can't move, by pulsing the offline circle.
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in nudgeOnce() }.onEnded { _ in nudged = false },
                             including: nudgesWhenTouched ? .all : .none)
        .simultaneousGesture(MagnifyGesture().onChanged { _ in nudgeOnce() }.onEnded { _ in nudged = false },
                             including: nudgesWhenTouched ? .all : .none)
        .accessibilityLabel("Map of where it is, saved for offline")
    }

    private func nudgeOnce() {
        guard !nudged else { return }
        nudged = true
        connection.nudge()
    }
}
