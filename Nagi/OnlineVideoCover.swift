import Foundation
import UIKit

/// Repairs artwork using small page/image requests; never opens the video asset.
enum OnlineVideoCover {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }()

    static func download(pageURL: URL) async -> Data? {
        guard let htmlData = await bytes(pageURL, limit: 1_048_576, mime: { $0.contains("html") }),
              !Task.isCancelled,
              let html = String(data: htmlData, encoding: .utf8),
              let poster = posterURL(in: html, pageURL: pageURL),
              let imageData = await bytes(poster, limit: 2_097_152, mime: { $0.hasPrefix("image/") }),
              !Task.isCancelled,
              let normalized = WebsiteIcon.normalizedPNG(imageData),
              let image = UIImage(data: normalized) else { return nil }
        return image.jpegData(compressionQuality: 0.55)
    }

    private static func bytes(_ url: URL, limit: Int, mime: (String) -> Bool) async -> Data? {
        guard BrowserAddress.isBrowsableURL(url), !Task.isCancelled else { return nil }
        do {
            let (stream, response) = try await session.bytes(from: url)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  let finalURL = response.url, BrowserAddress.isBrowsableURL(finalURL),
                  response.expectedContentLength <= limit, mime(response.mimeType?.lowercased() ?? "") else { return nil }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit, !Task.isCancelled else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }

    static func posterURL(in html: String, pageURL: URL) -> URL? {
        guard BrowserAddress.isBrowsableURL(pageURL),
              let tags = try? NSRegularExpression(pattern: #"<(meta|video)\b[^>]*>"#, options: [.caseInsensitive]),
              let attributes = try? NSRegularExpression(pattern: #"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#) else { return nil }
        // Ignore markup-shaped strings inside scripts/comments: they are not page metadata.
        let markup = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<script\b[^>]*>.*?</script\s*>"#, with: "", options: .regularExpression)
        var metadata: [String: String] = [:]
        var videoPosters: [String?] = []
        for tag in tags.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)) {
            guard let range = Range(tag.range, in: markup), let nameRange = Range(tag.range(at: 1), in: markup) else { continue }
            let source = String(markup[range])
            var values: [String: String] = [:]
            for attribute in attributes.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let keyRange = Range(attribute.range(at: 1), in: source),
                      let valueRange = (2...4).compactMap({ Range(attribute.range(at: $0), in: source) }).first else { continue }
                values[String(source[keyRange]).lowercased()] = decodeEntities(String(source[valueRange]))
            }
            if markup[nameRange].lowercased() == "video" { videoPosters.append(values["poster"]) }
            else if let key = values["property"] ?? values["name"], let value = values["content"] {
                metadata[key.lowercased()] = value
            }
        }
        // A redirect/listing preview must not be assigned to a different saved clip.
        if let declared = metadata["og:url"] {
            guard let canonical = URL(string: declared, relativeTo: pageURL)?.absoluteURL,
                  withoutFragment(canonical) == withoutFragment(pageURL) else { return nil }
        }
        let poster = metadata["og:image"] ?? metadata["twitter:image"] ??
            (videoPosters.count == 1 ? videoPosters[0] : nil)
        guard let poster, !poster.isEmpty,
              let url = URL(string: poster, relativeTo: pageURL)?.absoluteURL,
              BrowserAddress.isBrowsableURL(url) else { return nil }
        return url
    }

    private static func withoutFragment(_ url: URL) -> URL? {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.url
    }

    private static func decodeEntities(_ value: String) -> String {
        var result = value
        if let expression = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|[0-9]+);"#) {
            for match in expression.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let full = Range(match.range, in: result), let digits = Range(match.range(at: 1), in: result) else { continue }
                let number = String(result[digits])
                let code = number.hasPrefix("x") ? UInt32(number.dropFirst(), radix: 16) : UInt32(number)
                if let code, let scalar = UnicodeScalar(code) { result.replaceSubrange(full, with: String(scalar)) }
            }
        }
        for (entity, character) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }
}
