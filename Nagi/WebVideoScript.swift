import Foundation

enum WebVideoScript {
    static let source = #"""
    (() => {
      if (globalThis.__nagiVideo) return;
      const documentID = crypto.randomUUID ? crypto.randomUUID() : String(Date.now()) + Math.random();
      const videos = new Map(), identifiers = new WeakMap(), hooked = new WeakSet();
      let counter = 0, scheduled = false;
      function idFor(video) {
        if (!identifiers.has(video)) identifiers.set(video, 'v' + (++counter));
        const id = identifiers.get(video); videos.set(id, video); return id;
      }
      function displaysFullscreen(video) {
        const element = document.fullscreenElement || document.webkitFullscreenElement;
        return !!(video.webkitDisplayingFullscreen || video.webkitPresentationMode === 'fullscreen' ||
                  (element && (element === video || element.contains?.(video))));
      }
      function state(id, event = 'candidate', userInitiated = false) {
        const video = videos.get(id);
        if (!video || !video.isConnected) return null;
        const rect = video.getBoundingClientRect();
        const width = Math.max(0, Math.min(rect.right, innerWidth) - Math.max(rect.left, 0));
        const height = Math.max(0, Math.min(rect.bottom, innerHeight) - Math.max(rect.top, 0));
        return { documentID, elementID: id, src: video.currentSrc || video.src || '',
          title: document.title || '', currentTime: Number.isFinite(video.currentTime) ? video.currentTime : 0,
          duration: Number.isFinite(video.duration) ? video.duration : 0, paused: video.paused,
          area: width * height, protected: !!video.mediaKeys, userInitiated, event,
          fullscreen: displaysFullscreen(video) };
      }
      function emit(video, event = 'candidate', userInitiated = false) {
        const value = state(idFor(video), event, userInitiated);
        if (value && value.src) window.webkit.messageHandlers.nagiVideo.postMessage(value);
      }
      function documentFullscreenChanged() {
        for (const video of videos.values()) emit(video);
      }
      document.addEventListener('fullscreenchange', documentFullscreenChanged, true);
      document.addEventListener('webkitfullscreenchange', documentFullscreenChanged, true);
      function scan() {
        scheduled = false;
        for (const [id, video] of videos) if (!video.isConnected) { videos.delete(id); }
        for (const video of [...document.querySelectorAll('video')].slice(0, 64)) {
          idFor(video);
          if (!hooked.has(video)) {
            hooked.add(video);
            for (const event of ['loadstart', 'loadedmetadata', 'durationchange', 'emptied', 'pause', 'play'])
              video.addEventListener(event, () => emit(video));
            for (const event of ['webkitbeginfullscreen', 'webkitendfullscreen', 'webkitpresentationmodechanged'])
              video.addEventListener(event, () => emit(video));
          }
          emit(video);
        }
      }
      const observer = new MutationObserver(() => {
        if (!scheduled) { scheduled = true; setTimeout(scan, 100); }
      });
      observer.observe(document, { childList: true, subtree: true });
      globalThis.__nagiVideo = {
        state,
        async leaveFullscreen(id) {
          const video = videos.get(id);
          if (!video || !video.isConnected) return false;
          if (document.fullscreenElement && document.exitFullscreen) await document.exitFullscreen();
          else if (document.webkitFullscreenElement && document.webkitExitFullscreen) document.webkitExitFullscreen();
          return true;
        },
        restore(id, time, resume) {
          const video = videos.get(id);
          if (!video || !video.isConnected) return false;
          if (Number.isFinite(time) && time >= 0) {
            try { video.currentTime = time; } catch (_) {}
          }
          if (resume) video.play().catch(() => {});
          return true;
        }
      };
      scan();
    })();
    """#
}
