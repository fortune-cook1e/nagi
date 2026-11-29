import Foundation

enum WebVideoScript {
    // Read-only player integration in the page world. The isolated detector
    // accepts a phase only when it describes this exact media source.
    // https://videojs.github.io/videojs-contrib-ads/integrator/api.html
    static let playerPhaseSource = #"""
    (() => {
      if (globalThis.__nagiPlayerPhase) return;
      let timer;
      function qualitiesFor(video, player, source) {
        const groups = [];
        function height(value) {
          const label = String(value ?? '').trim();
          if (/^4k$/i.test(label)) return 2160;
          if (/^8k$/i.test(label)) return 4320;
          const match = label.match(/\d+\s*[x×]\s*(\d+)/i) || label.match(/(\d{3,4})\s*p?/i);
          const result = match ? Number(match[1]) : null;
          return result >= 120 && result <= 8640 ? result : null;
        }
        function option(src, label) {
          if (typeof src !== 'string' || src.length > 4096) return null;
          try {
            const url = new URL(src, document.baseURI);
            if (url.protocol !== 'https:' || url.username || url.password) return null;
            return {url:url.href, height:height(label)};
          } catch (_) { return null; }
        }
        const nodes = [...video.querySelectorAll('source[src]')].slice(0,24);
        groups.push(nodes.map(node=>option(node.src, node.getAttribute('size') || node.getAttribute('res') || node.getAttribute('label') || node.getAttribute('data-res'))));
        try {
          const sources = player?.currentSources?.();
          if (Array.isArray(sources)) groups.push(sources.slice(0,24).map(s=>option(s.src,s.height || s.res || s.label)));
          const ep = player?.EPvideo?.getSettings?.()?.sources;
          if (Array.isArray(ep)) groups.push(ep.slice(0,24).map(s=>option(s.src,s.labelShort || s.label)));
        } catch (_) {}
        // The page-level family is accepted only if it contains this exact
        // player's current URL. A preroll/iframe must not inherit main sources.
        try {
          if (typeof stream_data !== 'undefined' && stream_data && typeof stream_data === 'object') {
            const options = [];
            for (const key of Object.keys(stream_data).slice(0,24)) {
              const values = stream_data[key];
              for (const value of (Array.isArray(values) ? values : [values]).slice(0,4)) {
                options.push(option(typeof value === 'string' ? value : value?.src, key));
              }
            }
            groups.push(options);
          }
        } catch (_) {}
        const result = [], byURL = new Map();
        for (const group of groups) {
          if (!group.some(value=>value?.url === source)) continue;
          for (const value of group) {
            if (!value || (!value.height && value.url !== source)) continue;
            const existing = byURL.get(value.url);
            if (existing) {
              if (!existing.height && value.height) existing.height = value.height;
            } else { result.push(value); byURL.set(value.url, value); }
          }
        }
        return result.length > 1 ? result.slice(0,12) : [];
      }
      function refresh() {
        for (const video of [...document.querySelectorAll('video')].slice(0, 64)) {
          const root = video.closest('.video-js');
          let phase = 'unknown';
          try {
            const player = root?.id && globalThis.videojs?.getPlayer?.(root.id);
            if (typeof player?.ads?.isInAdMode === 'function') {
              phase = player.ads.isInAdMode() ? 'advertisement' : 'content';
            }
          } catch (_) {}
          const source = video.currentSrc || video.src || '';
          let configured = '';
          let player;
          try {
            player = root?.id && globalThis.videojs?.getPlayer?.(root.id);
            if (root?.querySelectorAll('video').length === 1) configured = player?.currentSource?.()?.src || '';
          } catch (_) {}
          let phaseSource = source || video.querySelector('source[src]')?.src || configured;
          try { phaseSource = phaseSource ? new URL(phaseSource, document.baseURI).href : ''; } catch (_) { phaseSource = ''; }
          const qualities = qualitiesFor(video, player, phaseSource);
          let declaredMain = false;
          function sameSource(value) {
            try { return typeof value === 'string' && new URL(value, document.baseURI).href === phaseSource; } catch (_) { return false; }
          }
          try {
            const sources = player?.EPvideo?.getSettings?.()?.sources;
            if (Array.isArray(sources)) declaredMain = sources.slice(0,24).some(value => sameSource(value?.src));
            if (typeof stream_data !== 'undefined' && stream_data && typeof stream_data === 'object') {
              declaredMain ||= Object.values(stream_data).slice(0,24).some(values =>
                (Array.isArray(values) ? values : [values]).slice(0,4).some(value => sameSource(typeof value === 'string' ? value : value?.src)));
            }
          } catch (_) {}
          for (const [key, value] of [['data-nagi-player-phase', phase], ['data-nagi-phase-source', phaseSource],
                                     ['data-nagi-configured-source', configured], ['data-nagi-main-source', declaredMain ? phaseSource : ''],
                                     ['data-nagi-quality-source', phaseSource], ['data-nagi-qualities', JSON.stringify(qualities)]]) {
            if (video.getAttribute(key) !== value) video.setAttribute(key, value);
          }
        }
      }
      function tick() {
        clearTimeout(timer);
        if (document.hidden) return;
        refresh(); timer = setTimeout(tick, 500);
      }
      globalThis.__nagiPlayerPhase = {refresh};
      document.addEventListener('visibilitychange', tick);
      for (const name of ['loadstart', 'loadeddata', 'playing', 'adstart', 'adend', 'contentresumed'])
        document.addEventListener(name, refresh, true);
      tick();
    })();
    """#

    static let source = #"""
    (() => {
      if (globalThis.__nagiVideo) return;
      const documentID = crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random();
      const videos = new Map(), identifiers = new WeakMap(), hooked = new WeakSet();
      const interactions = new WeakMap(), adSources = new WeakMap();
      const playerIdentifiers = new WeakMap();
      let counter = 0, playerCounter = 0, scheduled = false;
      function idFor(video) {
        if (!identifiers.has(video)) identifiers.set(video, 'v' + (++counter));
        const id = identifiers.get(video); videos.set(id, video); return id;
      }
      function visible(element) {
        if (!element) return false;
        const rect = element.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0 || rect.right <= rect.left || rect.bottom <= rect.top) return false;
        if (typeof getComputedStyle === 'function') {
          const style = getComputedStyle(element);
          if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) return false;
        }
        return true;
      }
      function displaysFullscreen(video) {
        const element = document.fullscreenElement || document.webkitFullscreenElement;
        return !!(video.webkitDisplayingFullscreen || video.webkitPresentationMode === 'fullscreen' ||
                  (element && (element === video || element.contains?.(video))));
      }
      function declaredContent(source) {
        function matches(value) {
          if (typeof value !== 'string' || !value) return false;
          try { return new URL(value, document.baseURI).href === source; } catch (_) { return false; }
        }
        if (matches(document.location?.href)) return true;
        for (const meta of document.querySelectorAll('meta[property="og:video"],meta[property="og:video:url"],meta[property="og:video:secure_url"]')) {
          if (matches(meta.getAttribute?.('content'))) return true;
        }
        let remaining = 128;
        function visit(value, depth = 0) {
          if (!value || typeof value !== 'object' || depth > 8 || --remaining < 0) return false;
          if (Array.isArray(value)) return value.some(item => visit(item, depth + 1));
          const type = value['@type'];
          if ((type === 'VideoObject' || (Array.isArray(type) && type.includes('VideoObject'))) &&
              (matches(value.contentUrl) || (Array.isArray(value.contentUrl) && value.contentUrl.some(matches)))) return true;
          return Object.values(value).some(item => visit(item, depth + 1));
        }
        for (const script of [...document.querySelectorAll('script[type="application/ld+json"]')].slice(0, 16)) {
          if (!script.textContent || script.textContent.length > 131072) continue;
          try { if (visit(JSON.parse(script.textContent))) return true; } catch (_) {}
        }
        return false;
      }
      function declaredPrimary(source) {
        for (const meta of document.querySelectorAll('meta[property="og:video"],meta[property="og:video:url"],meta[property="og:video:secure_url"]')) {
          try { if (new URL(meta.getAttribute?.('content'), document.baseURI).href === source) return true; } catch (_) {}
        }
        return false;
      }
      function playerRoot(video) {
        return video.closest?.('.video-js,.jwplayer,.html5-video-player,.fluid_video_wrapper,[data-player]');
      }
      function sourceFor(video) {
        const source = video.currentSrc || video.src || video.querySelector?.('source[src]')?.getAttribute('src') ||
                       video.getAttribute?.('data-nagi-configured-source') || '';
        if (!source) return '';
        try { return new URL(source, document.baseURI).href; } catch (_) { return ''; }
      }
      function phaseFor(video, source, area, analysis = false) {
        const marker = video.closest?.('[data-ad-slot],[data-ad-unit],[data-ad-status="playing"],.vjs-ad-playing,.vjs-ad-loading,.vjs-ad-waiting,.jw-flag-ads,.ad-showing,.ima-ad-container,.fluid_ad_container');
        const owner = playerRoot(video) || video;
        const root = owner === video ? video.parentElement : owner;
        const labels = root?.querySelectorAll?.('.vjs-ad-label,.jw-ad-label,[class*="skip-ad"],[class*="ad-skip"],[aria-label*="Skip ad" i]') || [];
        const knownPhase = video.getAttribute?.('data-nagi-phase-source') === source ? video.getAttribute('data-nagi-player-phase') : 'unknown';
        if (marker || knownPhase === 'advertisement' || [...labels].some(visible)) {
          if (source && area > 0 && !video.paused && video.readyState >= 2 && video.played?.length > 0) {
            let sources = adSources.get(owner);
            if (!sources) { sources = new Set(); adSources.set(owner, sources); }
            sources.add(source);
          }
          return 'advertisement';
        }
        // A disappearing Skip button is not evidence that the source changed.
        if (!source || adSources.get(owner)?.has(source)) return 'awaitingContent';
        if (!analysis && (video.readyState < 2 || !(video.played?.length > 0))) return 'awaitingContent';
        if (knownPhase === 'content' || declaredContent(source) || video.getAttribute?.('data-nagi-main-source') === source) return 'content';
        return 'unknown';
      }
      function state(id, event = 'candidate') {
        const video = videos.get(id);
        if (!video || !video.isConnected) return null;
        const rect = video.getBoundingClientRect();
        const width = Math.max(0, Math.min(rect.right, innerWidth) - Math.max(rect.left, 0));
        const height = Math.max(0, Math.min(rect.bottom, innerHeight) - Math.max(rect.top, 0));
        const source = sourceFor(video);
        const root = playerRoot(video);
        if (root && !playerIdentifiers.has(root)) playerIdentifiers.set(root, 'p' + (++playerCounter));
        const unique = root && [...root.querySelectorAll('video')].filter(item => item.isConnected).length === 1;
        const interactionAt = interactions.get(video) || (unique && interactions.get(root)) || 0;
        const area = visible(video) ? width * height : 0;
        let qualities = [];
        if (video.getAttribute?.('data-nagi-quality-source') === source) {
          try { const value = JSON.parse(video.getAttribute('data-nagi-qualities') || '[]'); if (Array.isArray(value)) qualities = value.slice(0,12); } catch (_) {}
        }
        return { documentID, elementID: id, src: source, playerID: root ? playerIdentifiers.get(root) : null,
          qualities, declaredMainSource: (declaredPrimary(source) || video.getAttribute?.('data-nagi-main-source') === source) || null,
          title: video.getAttribute?.('aria-label') || video.title || document.title || '',
          poster: video.poster || null, analysisPhase: phaseFor(video, source, area, true),
          currentTime: Number.isFinite(video.currentTime) ? video.currentTime : 0,
          duration: Number.isFinite(video.duration) ? video.duration : 0, paused: video.paused,
          area, protected: !!video.mediaKeys,
          userInitiated: interactionAt > 0, interactionAt, phase: phaseFor(video, source, area), event,
          fullscreen: displaysFullscreen(video) };
      }
      function emit(video, event = 'candidate') {
        const value = state(idFor(video), event);
        if (value) window.webkit.messageHandlers.nagiVideo.postMessage(value);
      }
      function interacted(event) {
        if (!event.isTrusted || (event.type === 'keydown' && !['Enter', ' '].includes(event.key))) return;
        const target = event.target;
        let video = target?.tagName?.toLowerCase() === 'video' ? target : [...videos.values()].find(item => item === target);
        if (!video) {
          const root = target?.closest?.('.video-js,.jwplayer,.html5-video-player,.fluid_video_wrapper,[data-player]');
          const matches = [...(root?.querySelectorAll('video') || [])].filter(item => item.isConnected);
          if (matches.length === 1) video = matches[0];
        }
        // Custom controls often overlay the video without a framework-specific
        // parent. Resolve an actual trusted touch only when one visible video
        // occupies that point; never guess using autoplay or largest area.
        if (!video && event.type !== 'keydown' && Number.isFinite(event.clientX) && Number.isFinite(event.clientY)) {
          const matches = [...document.querySelectorAll('video')].filter(item => {
            if (!item.isConnected || !visible(item)) return false;
            const rect = item.getBoundingClientRect();
            return event.clientX >= rect.left && event.clientX <= rect.right &&
                   event.clientY >= rect.top && event.clientY <= rect.bottom;
          });
          if (matches.length === 1) video = matches[0];
        }
        if (video) {
          const time = Date.now(); interactions.set(video, time);
          const root = playerRoot(video);
          if (root && [...root.querySelectorAll('video')].filter(item => item.isConnected).length === 1) interactions.set(root, time);
          emit(video);
        }
      }
      document.addEventListener('pointerdown', interacted, true);
      document.addEventListener('keydown', interacted, true);
      function publish() { for (const video of videos.values()) emit(video); }
      document.addEventListener('fullscreenchange', publish, true);
      document.addEventListener('webkitfullscreenchange', publish, true);
      function scan() {
        scheduled = false;
        window.webkit.messageHandlers.nagiVideo.postMessage({documentID, event:'frame'});
        for (const [id, video] of videos) if (!video.isConnected) {
          window.webkit.messageHandlers.nagiVideo.postMessage({documentID, elementID: id, removed: true});
          videos.delete(id);
        }
        for (const video of [...document.querySelectorAll('video')].slice(0, 64)) {
          idFor(video);
          if (!hooked.has(video)) {
            hooked.add(video);
            for (const event of ['loadstart','loadedmetadata','loadeddata','durationchange','emptied','pause','play','playing','ended','webkitbeginfullscreen','webkitendfullscreen','webkitpresentationmodechanged'])
              video.addEventListener(event, () => emit(video));
          }
          emit(video);
        }
      }
      function schedule() { if (!scheduled) { scheduled = true; setTimeout(scan, 100); } }
      document.addEventListener('scroll', schedule, true);
      globalThis.addEventListener?.('resize', schedule);
      const observer = new MutationObserver(schedule);
      observer.observe(document, {childList: true, subtree: true, attributes: true,
        attributeFilter: ['class','style','hidden','aria-hidden','src','poster','data-ad-status','data-nagi-player-phase',
                          'data-nagi-phase-source','data-nagi-configured-source','data-nagi-quality-source','data-nagi-qualities']});
      globalThis.__nagiVideo = {
        state,
        snapshot() { scan(); return [...videos.keys()].map(id => state(id)).filter(Boolean).sort((a,b) => b.interactionAt - a.interactionAt).slice(0,64); },
        async leaveFullscreen(id) {
          const video = videos.get(id);
          if (!video || !video.isConnected) return false;
          if (document.fullscreenElement && document.exitFullscreen) await document.exitFullscreen();
          else if (document.webkitFullscreenElement && document.webkitExitFullscreen) document.webkitExitFullscreen();
          return true;
        },
        resume(id) {
          const video = videos.get(id);
          if (video?.isConnected) video.play().catch(() => {});
        },
        restore(id, time, resume, expectedSource = null) {
          const video = videos.get(id);
          if (!video || !video.isConnected || (expectedSource && sourceFor(video) !== expectedSource)) return false;
          if (Number.isFinite(time) && time >= 0) { try { video.currentTime = time; } catch (_) {} }
          if (resume) video.play().catch(() => {});
          return true;
        }
      };
      scan();
    })();
    """#
}
