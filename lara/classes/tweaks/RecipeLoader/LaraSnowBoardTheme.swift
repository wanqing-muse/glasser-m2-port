import Foundation
import CoreFoundation
import ImageIO
import UniformTypeIdentifiers

/// A portable subset of SnowBoard 2.0.6's IconOptions.plist.
struct LaraIconOptions: Codable, Equatable, Sendable {
    var radius: Double?
    var scale: Double?
    var hideLabels: Bool

    init(radius: Double? = nil, scale: Double? = nil, hideLabels: Bool = false) {
        self.radius = radius
        self.scale = scale
        self.hideLabels = hideLabels
    }

    init(plist data: Data) throws {
        guard data.count <= 262144,
              let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              ["CustomCornerRadiusEnabled", "CustomIconSizeEnabled", "HideLabels"].contains(where: { dict[$0] != nil })
        else { throw LaraRecipeError("Expected SnowBoard icon preferences.") }

        func flag(_ key: String) throws -> Bool {
            guard let value = dict[key] else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw LaraRecipeError("Expected a switch for \(key).")
            }
            return number.boolValue
        }
        func number(_ key: String, _ range: ClosedRange<Double>, _ fallback: Double) throws -> Double? {
            guard try flag(key + "Enabled") else { return nil }
            guard let value = dict[key] else { return fallback }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  range.contains(n.doubleValue) else { throw LaraRecipeError("Invalid \(key).") }
            return n.doubleValue
        }
        radius = try number("CustomCornerRadius", 0...30, 13.5)
        scale = try number("CustomIconSize", 0.3...1.5, 1)
        hideLabels = try flag("HideLabels")
    }

    func applying(_ output: [LaraRecipeSetting: String]) -> Self {
        var copy = self
        if let value = output[.radius] { copy.radius = Double(value) }
        if let value = output[.scale] { copy.scale = Double(value) }
        if let value = output[.hideLabels] { copy.hideLabels = value == "true" }
        return copy
    }

    func plist() throws -> Data {
        let dict: [String: Any] = [
            "CustomCornerRadiusEnabled": radius != nil, "CustomCornerRadius": radius ?? 13.5,
            "CustomIconSizeEnabled": scale != nil, "CustomIconSize": scale ?? 1,
            "HideLabels": hideLabels
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
}

nonisolated enum LaraIconBundles {
    /// Prefer the large universal icon, then the highest Retina scale.
    static func selected(_ urls: [URL]) -> [String: URL] {
        var results = [String: (rank: Int, url: URL)]()
        let suffixes = ["-large", "@3x", "@2x", ""]
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where url.pathExtension.lowercased() == "png" {
            var id = url.deletingPathExtension().lastPathComponent
            let rank = suffixes.firstIndex { id.hasSuffix($0) } ?? 3
            id.removeLast(suffixes[rank].count)
            guard !id.isEmpty, id.count <= 160, id.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95].contains($0)
            }), rank < (results[id]?.rank ?? 4) else { continue }
            results[id] = (rank, url)
        }
        return results.mapValues(\.url)
    }
}


nonisolated struct LaraRecipeIconTheme: Codable, Sendable {
    init(name: String, images: [String: Data]) {
        self.name = name
        self.images = images
    }

    let name: String
    let images: [String: Data]
    var keys: [String] {
        let pinned = ["com.apple.MobileSMS", "com.apple.mobilesafari", "com.apple.Music", "com.apple.camera"]
        return pinned.filter { images[$0] != nil } + images.keys.filter { !pinned.contains($0) }.sorted()
    }

    private static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    static func load(_ folder: URL) throws -> Self {
        let root = folder.lastPathComponent == "IconBundles" ? folder : folder.appendingPathComponent("IconBundles")
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw LaraRecipeError("Select a regular IconBundles folder.")
        }
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let selected = LaraIconBundles.selected(files)
        guard selected.count <= 2048 else { throw LaraRecipeError("Choose a theme with up to 2,048 icons.") }
        var total = 0
        var result = [String: Data]()
        for (id, url) in selected {
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize, size <= 2097152,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
                  w == h, w <= 2048,
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256
                  ] as CFDictionary), let data = png(thumbnail) else { continue }
            total += data.count
            guard total <= 48 * 1024 * 1024 else { throw LaraRecipeError("Theme exceeds 48 MB after resizing.") }
            result[id] = data
        }
        guard !result.isEmpty else { throw LaraRecipeError("No valid square PNG icons in IconBundles.") }
        let parent = root.deletingLastPathComponent().deletingPathExtension().lastPathComponent
        return LaraRecipeIconTheme(name: parent.isEmpty ? "Imported" : parent, images: result)
    }
}
