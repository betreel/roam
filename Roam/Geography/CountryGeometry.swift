import Foundation
import MapKit

/// One country's polygons from the bundled Natural Earth 1:110m dataset (public domain, v5.1.2).
struct CountryShape: @unchecked Sendable {
    let isoCode: String
    let name: String
    let polygons: [MKPolygon]
}

/// Loads bundled low-resolution country geometry keyed by ISO 3166-1 alpha-2 code
/// (Natural Earth `ISO_A2_EH`, which assigns codes such as FR and NO that `ISO_A2` omits).
final class CountryGeometry: @unchecked Sendable {
    static let shared = CountryGeometry()

    static let sourceDescription = "Natural Earth 1:110m Admin 0 Countries v5.1.2 and 1:50m Admin 1 States and Provinces (public domain)"

    private let lock = NSLock()
    private var shapes: [String: CountryShape]?

    init(bundle: Bundle = .main, resource: String = "countries-110m") {
        self.bundle = bundle
        self.resource = resource
    }

    private let bundle: Bundle
    private let resource: String

    func shape(for isoCode: String) -> CountryShape? {
        loadIfNeeded()[isoCode.uppercased()]
    }

    var allCodes: [String] { Array(loadIfNeeded().keys).sorted() }

    /// Shaded polygons for visited countries, or for a US state or Canadian province or territory given its ISO 3166-2
    /// code ("US-CA", "CA-ON"). Unknown codes return nothing (pin without shading).
    func polygons(for isoCodes: Set<String>) -> [MKPolygon] {
        isoCodes.compactMap { $0.contains("-") ? subdivision($0) : shape(for: $0) }.flatMap(\.polygons)
    }

    /// Countries shaded by state, province or territory instead of as a whole.
    static let shadedBySubdivision: Set<String> = ["US", "CA", "AU", "CN", "IN", "RU"]

    func subdivision(_ code: String) -> CountryShape? { loadSubdivisionsIfNeeded()[code.uppercased()] }

    /// The state, province or territory of a US or Canadian coordinate, as its ISO 3166-2 code ("US-NY", "CA-BC").
    func subdivisionCode(at coordinate: CLLocationCoordinate2D, country: String) -> String? {
        let prefix = country.uppercased() + "-"
        let point = MKMapPoint(coordinate)
        let regions = loadSubdivisionsIfNeeded().filter { $0.key.hasPrefix(prefix) }
        if let inside = regions.first(where: { _, shape in
            shape.polygons.contains { $0.boundingMapRect.contains(point) && Self.contains(coordinate, in: $0) }
        }) { return inside.key }
        // Just off the coast or on a small island the outlines leave out (Ellis Island): the nearest one, so the whole
        // country isn't shaded instead.
        return regions.min { a, b in Self.distance(from: point, to: a.value) < Self.distance(from: point, to: b.value) }?.key
    }

    private static func distance(from point: MKMapPoint, to shape: CountryShape) -> Double {
        var best = Double.greatestFiniteMagnitude
        for polygon in shape.polygons {
            let points = polygon.points()
            for index in 0..<polygon.pointCount { best = min(best, point.distance(to: points[index])) }
        }
        return best
    }

    /// Every state, province or territory of a country shaded by subdivision.
    func subdivisionCodes(in country: String) -> [String] {
        let prefix = country.uppercased() + "-"
        return loadSubdivisionsIfNeeded().keys.filter { $0.hasPrefix(prefix) }.sorted()
    }

    /// A state, province or territory by its name ("Ontario", "Québec", "New South Wales"), accents and case aside.
    func subdivisionCode(named name: String, country: String) -> String? {
        let prefix = country.uppercased() + "-", wanted = GeographyKey.normalize(name)
        return loadSubdivisionsIfNeeded().first { $0.key.hasPrefix(prefix) && GeographyKey.normalize($0.value.name) == wanted }?.key
    }

    private var subdivisions: [String: CountryShape]?

    /// Natural Earth 1:50m Admin 1 (public domain), trimmed to the countries shaded by subdivision.
    @discardableResult
    private func loadSubdivisionsIfNeeded() -> [String: CountryShape] {
        lock.lock()
        defer { lock.unlock() }
        if let subdivisions { return subdivisions }
        var result: [String: CountryShape] = [:]
        if let url = bundle.url(forResource: "subdivisions-50m", withExtension: "geojson"),
           let data = try? Data(contentsOf: url),
           let objects = try? MKGeoJSONDecoder().decode(data) {
            for case let feature as MKGeoJSONFeature in objects {
                guard let propertyData = feature.properties,
                      let properties = try? JSONSerialization.jsonObject(with: propertyData) as? [String: Any],
                      let code = (properties["code"] as? String)?.uppercased(), code.contains("-") else { continue }
                var polygons: [MKPolygon] = []
                for geometry in feature.geometry {
                    if let polygon = geometry as? MKPolygon { polygons.append(polygon) }
                    if let multi = geometry as? MKMultiPolygon { polygons.append(contentsOf: multi.polygons) }
                }
                for polygon in polygons { polygon.title = code }
                result[code] = CountryShape(isoCode: code, name: properties["name"] as? String ?? code, polygons: polygons)
            }
        }
        subdivisions = result
        return result
    }

    /// Which of these countries a coordinate falls in.
    func code(at coordinate: CLLocationCoordinate2D, among codes: Set<String>) -> String? {
        codes.first { code in
            shape(for: code)?.polygons.contains { Self.contains(coordinate, in: $0) } ?? false
        }
    }

    /// Even-odd test on the polygon's outer ring, in longitude and latitude.
    private static func contains(_ coordinate: CLLocationCoordinate2D, in polygon: MKPolygon) -> Bool {
        let points = polygon.points()
        var inside = false
        var previous = polygon.pointCount - 1
        for index in 0..<polygon.pointCount {
            let a = points[index].coordinate, b = points[previous].coordinate
            if (a.latitude > coordinate.latitude) != (b.latitude > coordinate.latitude),
               coordinate.longitude < (b.longitude - a.longitude) * (coordinate.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude {
                inside.toggle()
            }
            previous = index
        }
        return inside
    }

    @discardableResult
    private func loadIfNeeded() -> [String: CountryShape] {
        lock.lock()
        defer { lock.unlock() }
        if let shapes { return shapes }
        var result: [String: CountryShape] = [:]
        if let url = bundle.url(forResource: resource, withExtension: "geojson"),
           let data = try? Data(contentsOf: url),
           let objects = try? MKGeoJSONDecoder().decode(data) {
            for case let feature as MKGeoJSONFeature in objects {
                guard let propertyData = feature.properties,
                      let properties = try? JSONSerialization.jsonObject(with: propertyData) as? [String: Any],
                      let code = (properties["iso_a2"] as? String)?.uppercased(), code.count == 2 else { continue }
                let name = properties["name"] as? String ?? code
                var polygons: [MKPolygon] = []
                for geometry in feature.geometry {
                    if let polygon = geometry as? MKPolygon { polygons.append(polygon) }
                    if let multi = geometry as? MKMultiPolygon { polygons.append(contentsOf: multi.polygons) }
                }
                for polygon in polygons { polygon.title = code }
                result[code] = CountryShape(isoCode: code, name: name, polygons: polygons)
            }
        }
        shapes = result
        return result
    }

    /// Longitude span of a polygon's points; > 180 would mean a ring wrapped the wrong way round
    /// the antimeridian and would smear across the globe.
    static func longitudeSpan(of polygon: MKPolygon) -> Double {
        let points = polygon.points()
        var minLon = 180.0
        var maxLon = -180.0
        for index in 0..<polygon.pointCount {
            let coordinate = points[index].coordinate
            minLon = min(minLon, coordinate.longitude)
            maxLon = max(maxLon, coordinate.longitude)
        }
        return maxLon - minLon
    }
}
