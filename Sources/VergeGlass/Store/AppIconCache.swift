import AppKit
import Foundation

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    func icon(for processPath: String?, processName: String) -> NSImage {
        let key = (processPath.flatMap { $0.isEmpty ? nil : $0 } ?? processName) as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let image: NSImage
        if let path = processPath, !path.isEmpty {
            let resolvedPath = Self.resolveAppBundlePath(from: path) ?? path
            if FileManager.default.fileExists(atPath: resolvedPath) {
                image = NSWorkspace.shared.icon(forFile: resolvedPath)
            } else {
                image = Self.fallbackSymbol(for: processName)
            }
        } else {
            image = Self.fallbackSymbol(for: processName)
        }

        image.size = NSSize(width: 24, height: 24)
        cache.setObject(image, forKey: key)
        return image
    }

    private static func resolveAppBundlePath(from executablePath: String) -> String? {
        let parts = executablePath.components(separatedBy: "/")
        var current = ""
        for part in parts where !part.isEmpty {
            current += "/\(part)"
            if part.hasSuffix(".app") {
                return current
            }
        }
        return nil
    }

    private static func fallbackSymbol(for processName: String) -> NSImage {
        let lower = processName.lowercased()
        let symbolName: String
        if lower.contains("curl") || lower.contains("python") || lower.contains("node") || lower.contains("git") {
            symbolName = "terminal.fill"
        } else if lower.contains("system") || lower.contains("nsurl") || lower.contains("trustd") {
            symbolName = "gearshape.2.fill"
        } else {
            symbolName = "app.dashed"
        }
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: processName) ?? NSImage()
    }
}
