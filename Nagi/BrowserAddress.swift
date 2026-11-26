import Foundation

enum BrowserAddress {
    static func destination(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://") { return url(from: text) }
        if let scheme = URLComponents(string: text)?.scheme, !scheme.contains("."),
           !["site", "filetype", "intitle", "inurl", "before", "after"].contains(scheme.lowercased()) {
            return url(from: text)
        }
        if let address = url(from: text), let host = address.host,
           host.contains(".") || host == "localhost" || host.contains(":") {
            return address
        }
        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.google.com"
        search.path = "/search"
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        // Google treats a literal '+' as a space in query strings.
        search.percentEncodedQuery = search.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return search.url
    }

    static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let candidate: String
        if text.contains("://") {
            candidate = text
        } else {
            if let scheme = URLComponents(string: text)?.scheme, !scheme.contains(".") { return nil }
            candidate = "https://" + text
        }
        guard let url = URL(string: candidate), isWebURL(url) else { return nil }
        return url
    }

    static func isBrowsableURL(_ url: URL) -> Bool {
        isWebURL(url) && url.scheme?.lowercased() == "https"
    }

    static func isWebURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return false }
        return host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    }
}

struct BrowserAddressBarState {
    var text = "" {
        didSet { if !text.isEmpty { clearedText = nil } }
    }
    private(set) var showingHome = true
    private var clearedText: String?
    var showsRefresh: Bool { !showingHome }
    var canUndoClear: Bool { text.isEmpty && clearedText != nil }

    mutating func update(pageURL: URL?, showingHome: Bool, isEditing: Bool) {
        let enteringHome = showingHome && !self.showingHome
        self.showingHome = showingHome
        if enteringHome {
            text = ""
            clearedText = nil
        } else if !showingHome && !isEditing, let pageURL {
            text = pageURL.absoluteString
        }
    }
    mutating func clear(isEditing: Bool) {
        guard isEditing, !text.isEmpty else { return }
        let previous = text
        text = ""
        clearedText = previous
    }
    mutating func undoClear() {
        guard canUndoClear, let previous = clearedText else { return }
        clearedText = nil
        text = previous
    }
}
