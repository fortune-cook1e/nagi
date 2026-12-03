import Foundation
import WebKit

struct MangaDiscovery: Identifiable {
    let id = UUID()
    let page: URL
    var book: String
    var title: String
    var images: [URL]
    var incomplete: Bool
}

@MainActor enum MangaScanner {
    static func scan(_ webView: WKWebView) async throws -> MangaDiscovery {
        guard let page = webView.url else { throw CocoaError(.fileReadUnknown) }
        let script = #"""
        (() => {
          const containers = [...document.querySelectorAll('[class*="reading-content"],[class*="chapter-content"],[id*="chapter-content"],[class*="comic-reader"],[class*="manga-reader"],article,main')];
          const candidates = containers.length ? containers : [document.body];
          const images = node => [...node.querySelectorAll('img')].filter(i => !i.closest('nav,header,footer,aside,[class*="advert"],[class*="banner"]'));
          const chosen = candidates.sort((a,b) => images(b).length-images(a).length)[0];
          const result = []; let incomplete = false;
          for (const i of images(chosen)) {
            const raw = i.dataset.original || i.dataset.src || i.dataset.lazySrc || i.currentSrc || i.src;
            if (!raw) { incomplete = true; continue; }
            let url; try { url = new URL(raw, location.href); } catch { continue; }
            if (!['https:','http:'].includes(url.protocol)) { incomplete = true; continue; }
            if (i.naturalWidth > 0 && (i.naturalWidth < 240 || i.naturalHeight < 120)) continue;
            if (!result.includes(url.href)) result.push(url.href);
          }
          const text = selector => document.querySelector(selector)?.textContent?.trim() || '';
          const heading = text('h1');
          const documentName = document.title.trim();
          const chapterPattern = /(?:chapter|chap\.?|ch\.?|第)\s*(?:\d+(?:\.\d+)?|[一二三四五六七八九十百零]+)\s*(?:话|話|章|回)?(?:\s*[:：–-]\s*[^|]*)?/i;
          const chapterMatch = heading.match(chapterPattern) || documentName.match(chapterPattern);
          const title = text('.chapter-title, .chapter-heading, [itemprop="episodeNumber"]') || chapterMatch?.[0]?.trim() || '';
          const declared = text('[itemprop="isPartOf"] [itemprop="name"], .manga-title, .series-title');
          const breadcrumb = [...document.querySelectorAll('.breadcrumb a, .breadcrumbs a')]
            .map(a => a.textContent.trim()).filter(t => t && !/^(home|首页|首頁|漫画|漫畫)$/i.test(t) && !chapterPattern.test(t)).pop() || '';
          const cleanName = value => {
            const match = value.match(chapterPattern);
            const name = match && match.index > 0 ? value.slice(0, match.index) : value.replace(chapterPattern, '');
            return name.split(/\s+[|｜–—]\s+/)[0].replace(/[\s\-:：\/]+$/g, '').trim();
          };
          const book = declared || breadcrumb || cleanName(heading) || cleanName(documentName) || (heading || documentName);
          return {book, title, images:result.slice(0,1000), incomplete: incomplete || result.length >= 1000};
        })()
        """#
        guard let result = try await webView.evaluateJavaScript(script) as? [String: Any], webView.url == page else { throw CancellationError() }
        return MangaDiscovery(page: page, book: result["book"] as? String ?? "", title: result["title"] as? String ?? "",
            images: (result["images"] as? [String] ?? []).compactMap(URL.init(string:)), incomplete: result["incomplete"] as? Bool ?? true)
    }
}
