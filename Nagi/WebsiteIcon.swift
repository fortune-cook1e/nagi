import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Website-declared assets only; no external favicon service.
enum WebsiteIcon {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    static let discoveryScript = """
    const links = Array.from(document.querySelectorAll('link[rel]'));
    const icons = links.map(link => {
        const rel = (link.getAttribute('rel') || '').toLowerCase().split(/\\s+/);
        const touch = rel.includes('apple-touch-icon') || rel.includes('apple-touch-icon-precomposed');
        if (!touch && !rel.includes('icon')) return null;
        let url;
        const href = link.getAttribute('href');
        if (!href || !href.trim()) return null;
        try { url = new URL(href, document.baseURI); } catch { return null; }
        if (url.protocol !== 'https:' || url.username || url.password) return null;
        const size = Math.max(0, ...((link.getAttribute('sizes') || '').match(/\\d+/g) || []).map(Number));
        return {url: url.href, score: (touch ? 10000 : 0) + Math.min(size, 4096)};
    }).filter(Boolean).sort((a, b) => b.score - a.score);
    return [...new Set([...icons.slice(0, 7).map(icon => icon.url), new URL('/favicon.ico', location.href).href])].slice(0, 8);
    """

    static func download(_ url: URL) async -> Data? {
        guard BrowserAddress.isBrowsableURL(url) else { return nil }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode),
                  let finalURL = response.url, BrowserAddress.isBrowsableURL(finalURL),
                  response.expectedContentLength <= 2_097_152 else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 2_097_152, !Task.isCancelled else { return nil }
                data.append(byte)
            }
            return normalizedPNG(data)
        } catch { return nil }
    }

    static func normalizedPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 180,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
