import Foundation
import WebKit

struct MangaDiscovery: Identifiable {
    let id = UUID()
    let page: URL
    var book: String
    var title: String
    var images: [URL]
    var incomplete: Bool
    var pageNumbers: [String: Int] = [:]
}

@MainActor enum MangaScanner {
    static let observerScript = #"""
    (() => {
      if (globalThis.__nagiManga) return;
      let page = location.href, saved = [], numbers = new Map(), complete = false, pending;
      const limit = 1000;
      const excluded = 'nav,header,footer,aside,[class*="advert"],[class*="banner"]';
      const urlOf = value => {
        if (typeof value !== 'string' || !value.trim()) return null;
        try { const u = new URL(value, location.href); return /^https?:$/.test(u.protocol) ? u.href : null; }
        catch { return null; }
      };
      const merge = incoming => {
        for (let i = 0; i < incoming.length && saved.length < limit; i++) {
          const url = incoming[i];
          if (saved.includes(url)) continue;
          const next = incoming.slice(i + 1).find(item => saved.includes(item));
          if (next) saved.splice(saved.indexOf(next), 0, url); else saved.push(url);
        }
      };
      const sample = () => {
        if (page !== location.href) { page = location.href; saved = []; numbers.clear(); complete = false; }
        complete = false;
        const containers = [...document.querySelectorAll('[class*="reading-content"],[class*="chapter-content"],[id*="chapter-content"],[class*="comic-reader"],[class*="manga-reader"],article,main')];
        const eligible = node => [...node.querySelectorAll('img')].filter(i => !i.closest(excluded));
        const chosen = (containers.length ? containers : [document.body]).filter(Boolean).sort((a,b) => eligible(b).length - eligible(a).length)[0];
        if (!chosen) return;
        const batch = [];
        for (const image of eligible(chosen).slice(0, limit)) {
          const raw = image.dataset.original || image.dataset.src || image.dataset.lazySrc || image.currentSrc || image.src;
          const url = raw && urlOf(raw);
          if (!url || (image.naturalWidth > 0 && (image.naturalWidth < 240 || image.naturalHeight < 120))) continue;
          batch.push(url);
          const index = Number(image.dataset.page || image.dataset.pageNumber);
          if (Number.isInteger(index) && index >= 0 && index <= limit && (numbers.size < limit || numbers.has(url))) numbers.set(url, index);
        }
        merge(batch);
        // Accept an explicit image manifest only when it declares this exact document.
        for (const element of document.querySelectorAll('script[type="application/ld+json"]')) {
          if (element.textContent.length > 200000) continue;
          try {
            const parsed = JSON.parse(element.textContent);
            for (const item of (Array.isArray(parsed) ? parsed : parsed['@graph'] || [parsed])) {
              if (!['ImageGallery','ComicStory'].includes(item['@type'])) continue;
              const declaredPage = typeof item.mainEntityOfPage === 'string' ? item.mainEntityOfPage : item.mainEntityOfPage?.['@id'];
              if (!declaredPage || urlOf(declaredPage) !== page) continue;
              const raw = item.associatedMedia || item.image;
              if (!Array.isArray(raw) || !raw.length || raw.length > limit) continue;
              const urls = raw.map(v => urlOf(typeof v === 'string' ? v : v.contentUrl || v.url)).filter(Boolean);
              if (urls.length !== raw.length) continue;
              urls.forEach((url, index) => numbers.set(url, index));
              merge(urls);
              complete = urls.length === saved.length;
            }
          } catch {}
        }
        if (saved.length && saved.every(url => numbers.has(url)) && new Set(saved.map(url => numbers.get(url))).size === saved.length) {
          saved.sort((a,b) => numbers.get(a) - numbers.get(b));
        }
      };
      const schedule = () => { clearTimeout(pending); pending = setTimeout(sample, 120); };
      const observer = new MutationObserver(records => {
        if (!records.some(r => r.type === 'childList' || r.target.tagName === 'IMG')) return;
        schedule();
      });
      observer.observe(document, {subtree:true, childList:true, attributes:true,
        attributeFilter:['src','srcset','data-src','data-original','data-lazy-src','data-page','data-page-number']});
      document.addEventListener('load', event => { if (event.target.tagName === 'IMG') schedule(); }, true);
      document.addEventListener('DOMContentLoaded', sample, {once:true});
      globalThis.__nagiManga = { snapshot() {
        sample();
        return {images:saved.slice(), pageNumbers:Object.fromEntries(numbers), incomplete:!complete || saved.length >= limit};
      }};
      sample();
    })();
    """#

    static func scan(_ webView: WKWebView) async throws -> MangaDiscovery {
        guard let page = webView.url else { throw CocoaError(.fileReadUnknown) }
        _ = try await webView.evaluateJavaScript(observerScript)
        let script = #"""
        (() => {
          const collected = globalThis.__nagiManga.snapshot();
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
          return {book, title, ...collected};
        })()
        """#
        guard let result = try await webView.evaluateJavaScript(script) as? [String: Any], webView.url == page else { throw CancellationError() }
        return MangaDiscovery(page: page, book: result["book"] as? String ?? "", title: result["title"] as? String ?? "",
            images: (result["images"] as? [String] ?? []).compactMap(URL.init(string:)), incomplete: result["incomplete"] as? Bool ?? true, pageNumbers: result["pageNumbers"] as? [String: Int] ?? [:])
    }
}
