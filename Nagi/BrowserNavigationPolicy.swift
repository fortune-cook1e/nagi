import Foundation

enum BrowserNavigationPolicy {
    static func requiresApproval(_ url: URL, from page: URL?, isMainFrame: Bool, isNewWindow: Bool, userInitiated: Bool = false, followsApprovedNavigation: Bool = false) -> Bool {
        guard BrowserAddress.isBrowsableURL(url) else { return false }
        if userInitiated { return false }
        if isNewWindow { return true }
        if followsApprovedNavigation { return false }
        guard isMainFrame, let page, BrowserAddress.isBrowsableURL(page) else { return false }
        return BookmarkDomain.site(for: url) != BookmarkDomain.site(for: page)
    }

    static func allows(_ url: URL, isMainFrame: Bool, sourceURL: URL?) -> Bool {
        if BrowserAddress.isBrowsableURL(url) { return true }
        if url.absoluteString == "about:blank" { return true }
        if !isMainFrame {
            if url.absoluteString == "about:srcdoc" || url.scheme?.lowercased() == "data" { return true }
            if url.absoluteString.hasPrefix("blob:null/") { return true }
        }
        guard url.scheme?.lowercased() == "blob",
              let embedded = URL(string: String(url.absoluteString.dropFirst(5))),
              BrowserAddress.isBrowsableURL(embedded) else { return false }
        if !isMainFrame { return true }
        guard let sourceURL, BrowserAddress.isBrowsableURL(sourceURL) else { return false }
        return embedded.host?.lowercased() == sourceURL.host?.lowercased() &&
            (embedded.port ?? 443) == (sourceURL.port ?? 443)
    }
}
