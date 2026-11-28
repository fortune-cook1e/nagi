import Foundation

/// Offline registrable-domain matching, including independently hosted sites.
enum BookmarkDomain {
    private struct Rules {
        var exact: Set<String> = []
        var wildcards: Set<String> = []
        var exceptions: Set<String> = []
    }

    private static let rules: Rules = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let file = bundle.url(forResource: "public_suffix_list", withExtension: "dat"),
              let source = try? String(contentsOf: file, encoding: .utf8) else { return Rules() }
        var result = Rules()
        for line in source.split(separator: "\n") {
            guard let token = line.split(whereSeparator: \.isWhitespace).first, !token.hasPrefix("//") else { continue }
            let rule = String(token)
            if rule.hasPrefix("!"), let host = canonical(String(rule.dropFirst())) {
                result.exceptions.insert(host)
            } else if rule.hasPrefix("*."), let host = canonical(String(rule.dropFirst(2))) {
                result.wildcards.insert(host)
            } else if let host = canonical(rule) {
                result.exact.insert(host)
            }
        }
        return result
    }()

    static func site(for url: URL) -> String {
        guard let raw = url.host else { return url.absoluteString }
        let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".[]"))
        let labels = host.split(separator: ".").map(String.init)
        let isIPv4 = labels.count == 4 && labels.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
        guard labels.count > 1, !host.contains(":"), !isIPv4, !rules.exact.isEmpty else { return host }
        var suffixCount = 1 // PSL's default rule: *
        for index in labels.indices {
            let suffix = labels[index...].joined(separator: ".")
            // An exception removes its first label from the public suffix;
            // the exception itself is therefore the registrable domain.
            if rules.exceptions.contains(suffix) { return suffix }
            if rules.exact.contains(suffix) { suffixCount = max(suffixCount, labels.count - index) }
            if index > 0, rules.wildcards.contains(suffix) { suffixCount = max(suffixCount, labels.count - index + 1) }
        }
        return labels.suffix(min(labels.count, suffixCount + 1)).joined(separator: ".")
    }

    private static func canonical(_ rule: String) -> String? {
        if rule.unicodeScalars.allSatisfy(\.isASCII) { return rule.lowercased() }
        return URL(string: "https://" + rule)?.host?.lowercased()
    }
}
