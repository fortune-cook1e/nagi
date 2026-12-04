# Product rules

Approved behavior to preserve, not a feature backlog. Report discrepancies before changing the contract.

## Playback

- Local MP4 files play inside Nagi; support its Files directory and AirDrop/Open In imports without removing the external original.
- Open local and native web playback in portrait, centered on the screen. Fullscreen is an explicit user action; restore portrait before revealing the library.
- Progress supports taps and drags. A tap seeks to its absolute rail position; a drag starts from the progress at touch-down and applies relative horizontal movement without an initial jump. Preserve the playing/paused intent after release. Video-area scrubbing preserves the controls' previous visibility; progress-track taps do not immediately hide controls. Refresh the idle countdown after adjustment.
- Progress-track scrubbing shows a preview; video-area scrubbing shows one only when controls are visible. Long press temporarily uses 2x, then restores the previous speed; cancellation/backgrounding must not resume playback unexpectedly.
- In full-player progress controls, an enabled global setting (default on) shows one 56×32 pt representative thumbnail per non-overlapping timepoint cluster. Each preview seeks to its represented point; `+N` opens the other points in the cluster. Missing images are omitted, close markers are summarized instead of stacking thumbnails, and previews stay visible with the controls (including during scrubbing). Do not show a separate timepoint-list button in playback chrome; keep the list available through marker selection and `+N`.
- In landscape, playlist/timepoint/settings panels take real space on the right and resize the video area, without an unused outer strip. Portrait panels remain compact, below half the screen.
- Timepoints have small thumbnails and circular progress markers. Locked private content must not expose its timepoints.
- Offer one choice per resolution. Verify the actual resolution when switching; on failure retain the previous video, position and playback intent. Do not claim an unverified HLS rendition is a fixed resolution.
- Non-private playback can minimize from More settings into a draggable, pinch-resizable in-app floating mini-player (freely positioned within the safe area, matching video aspect ratio up to screen width with edge margin) across app sections; private videos cannot enter mini-player mode. Its controls appear on tap and hide after idle: rewind 10 seconds at the left with margin, play/pause at the exact center, and forward 10 seconds at the right with margin, all vertically centered. Seeking preserves playback intent; dragging and pinch resizing remain available.

## Browser and online videos

- Keep at most 10 tabs, with at most four most recently used web pages resident; release background pages on memory pressure. Switching away pauses page media. Persist small genuine webpage previews locally across eviction and app restarts; remove a preview when its tab closes or changes URL. Do not clear previews on memory pressure, refresh background pages just for previews, restore scroll offsets or automatically resume webpage video after reloading an evicted tab. History keeps at most 100 entries.
- A favorite's Refresh action starts one temporary page, with a 15-second automatic limit. Reuse that same page in a foreground tab if manual interaction is needed, retaining the current tab. At 10 tabs, close the oldest non-current tab without an additional notice. Close the temporary refresh tab/page when the operation ends.
- New tabs select a fresh home page, with a card-scale transition. Home resets the address draft; search uses Google, while valid web addresses open directly.
- Use one browser bottom toolbar: back, forward, tab count, video analysis, menu. Create tabs from the overview. Remove the app-wide video/browser tab bar. A top-right video entry expands an existing mini-player or opens online favorites; the video library has a direct browser-return entry, retaining the current page and tabs. Home and history live in the menu; bookmarks are available from home and the menu. Show all shortcuts on home, followed by the bookmarks entry.
- Bookmarks support website icons, optional domain grouping, pinning and swipe actions. Show the saved date when known; leave legacy unknown dates blank.
- Analysis lists detected videos for explicit play/save selection; its star toggles online collection membership, and cancelling a saved item moves it to the recoverable trash. Keep whole-video favorite controls out of playback chrome; timepoint saving remains available there. Analysis does not auto-play or skip ads. Exclude known ads and known durations below the configured minimum threshold (10 seconds by default; 0 disables duration filtering); retain unknown durations until selection validates them. Detection is not a guarantee of native playback support. After successful collection, offer a nonmodal five-second “已收藏 · 播放” action. Only an explicit tap opens the saved video, after the analysis sheet has dismissed; expired, cancelled or navigation-invalidated prompts cannot start playback.
- User-clicked links and form/history navigation stay in the current tab, including links requesting a new window. Permit server redirects during that approved navigation, without granting later unsolicited popups a lasting exception. Open a new tab only by explicit user choice (overview or link context menu). Keep blocking unsolicited popups/cross-site scripted navigation without corrupting the current back/forward history.
- Online favorites store a media reference and source page, not a downloaded copy. An expired/unsupported source needs an honest error and retry/source-page route, not an endless spinner. Before opening the player, retry metadata preparation once with a fresh asset only for a network timeout or interrupted connection; cancellation, invalid media and permission failures are not retried.
- Updating an online source preserves record identity, progress, timepoints and privacy. Never strip signed URL parameters to guess that two videos are identical.
- Playback-failure prompts offer only Retry and Cancel. An explicit Retry tries the saved source first, then refreshes its source if preparation or startup still fails. End recovery once playback actually starts; cancellation must not trigger a later refresh. Keep proactive Refresh in list swipe actions. Neither action refreshes all favorites in the background.
- Automatically update only one unambiguous main-frame source explicitly declared by the original page/player and verified as playable with compatible duration. Multiple/uncertain sources, ads, login or required gestures hand off to the webpage; do not auto-play the page or skip its ads. Manual analysis updates the bound original record without requiring native playback first, including after redirects.
- A refresh from playback failure resumes at the saved position; a proactive refresh updates only. Cancellation, backgrounding, access loss or a changed/removed original invalidates pending work. Keep the old record on failure; if the new source already belongs to another favorite, report the conflict without merging or deleting records.
- Completed MP4 downloads enter the ordinary local library. Display speed, transferred/total bytes and percentage when known; do not invent totals. Publish without retaining a second large staging copy.

## Privacy and removal

- Private space and Trash use Face ID or a four-digit PIN. Trash requires unlocking even when private space is disabled. Disabling private space must not expose or delete its contents.
- This is access control and file isolation, not a promise of encrypted media storage. Use an icon to distinguish online items, including inside private space.
- Local and online removals share one protected Trash. Restore to the ordinary list. Clean items after seven days on app opening/foregrounding; do not promise deletion while the app is inactive.
- Permanent deletion must remove owned bytes/caches, not just hide a row. Retain failed items for retry. Removing an online favorite never deletes the remote source.

| Action | Confirmation |
| --- | --- |
| Delete video, webpage bookmark or timepoint; clear history; permanently delete/empty Trash | Required |
| Delete one history entry | Not required |
| Tap an already-saved video's star to move it to Trash | Not required; playback continues |
| Move between ordinary/private lists; restore from Trash | Not required; existing access checks still apply |

Removing a shortcut is not deleting its bookmark. A trashed video favorite must be restored rather than silently recreated; manga recollection follows the chapter rule below.

## Manga chapters

- Collect the current chapter as one online record. Prefill the series name; the chapter name is optional. Preview ordered images and editable names; show the discovered count and incomplete-discovery warning. Exclude navigation/ad containers and allow deselection. Never claim pages from other documents were captured.
- Group chapters by series name and source. A book cover always opens its chapter list, including single-chapter books; chapter selection pushes reading in the same navigation stack. Continue Reading is the explicit direct-reader shortcut. Sort chapters naturally, retain position and per-chapter vertical/left/right mode, and offer the next saved chapter within the same source/privacy scope.
- Recollecting the same source updates the original record and retains progress; partial updates merge new pages without discarding existing pages, using explicit page numbers when available and overlap anchors otherwise. Retain the identity of the image at the reading position. Recollecting a trashed chapter restores and updates that same record into the ordinary collection. Active private duplicates remain protected. Different source pages remain separate.
- Load images on demand with at most three active transfers, background file downloads and bounded off-main downsampling, scoped cookies and source Referer. Persist small covers; original chapter files require explicit offline download. Bound temporary reading caches. Failed pages retry independently; chapter updating goes through the original page and collection preview.
- Chapters share private access and the protected Trash. Confirm removal and permanent deletion, restore to ordinary collection, and expire after seven days on foreground/open. Opening the original page may leave ordinary browser history.
- Browser menu uses four shortcuts per row, followed by chapter collection, shortcut management, refresh and Analysis Settings. Video analysis stays in the bottom toolbar without a duplicate menu action.

## Content navigation and offline reading

- The prototype-aligned Hub opens All Spaces. Only All Spaces shows resume and saved-fragment summaries; Manga, Media & Fragments and Web Clippings show content directly, without greetings or collection-wall headings. Media offers All / Online / Fragments / Local filters. Global Settings, import and protected Trash live in the capsule management menu; do not repeat Settings in the header or search shortcuts. Keep browser/Stage/search navigation available through existing entries.
- On cold launch, enter the browser through a separate home surface. Keep old tabs intact. A submitted destination reuses an empty tab or creates one; at the cap, ask the user to select a tab. In-session section switches retain the current page. Keep both back and forward in the bottom toolbar.
- Webpage pull-to-refresh moves the native scroll surface; Refresh is also available in More.
- After explicit chapter selection or Continue Reading, manga enters immersive reading with controls hidden. Image taps toggle overlaid controls without resizing the scroll viewport; omit a separate fullscreen toggle. Hide per-image page captions; retain position controls in the toolbar and a bottom-right scroll-to-top button.
- Download a manga chapter only on explicit request. Preserve originals and completed pages. Continue across in-app navigation, pause on leaving the app, and require explicit resume. Keep offline files with trashed chapters; permanent removal releases owned files. Removing downloads needs confirmation and keeps the record/progress.
- Settings summarizes media storage and provides separate video, manga, cover and Trash bytes without counting the same files twice.

- Manga backscroll reuses a bounded decoded image cache and temporary reading files. Retain known image aspect ratios after pixel eviction so reload placeholders preserve page height. Release temporary reading files on reader exit.

## Collection browsing

- Saved fragments combine accessible local and online timepoints, newest saved first. Legacy points without a save date sort after dated points. Private fragments stay inside unlocked private space. Selecting a fragment starts at its exact time, including after source recovery; dismissal retains the fragment list position.
- Manga uses a two-column series/source bookshelf. Order by latest reading or collection when entering, retaining shelf position/order during chapter navigation. The chapter screen offers continue, next saved chapter with its actual title, or reread. Mark scroll chapters read only when the loaded final image bottom enters the viewport.
- Ordinary online video and manga removals offer a five-second Undo for the latest removal, identified by title. Undo validates record/deletion identity, restores the ordinary record and never grants private access. Backgrounding expires the offer. Protected Trash remains available afterward.
- Stars mean whole-item collection; bookmarks mean video timepoints. Use outline/filled states for saved status. Shortcuts use a separate icon.
- Saved playback opened from a browser collection prompt returns to the browser after dismissal. Direct web playback retains its existing page return. Automatic source refresh shows cancellable progress only while the page is actually being refreshed.

- Manga discovery passively accumulates up to 1,000 image references per loaded main document while the user browses. Reset on document/URL changes; never scroll, click pagination, cross documents or download originals on the user's behalf. Prefer an explicit image manifest bound to the current document. Claim completeness only with that evidence, otherwise offer the discovered images with an incomplete/order-check notice. Saving again merges into the existing chapter.
- Continuous manga reading uses zero inter-image spacing. Keep image geometry while loading; source-image margins are part of the image itself.

- Single-tap video/fragment cards play directly; long press opens the shared custom action panel. Menus dismiss before starting playback, opening a source page or presenting management screens. Confirm fragment removal and remove only its timepoint/thumbnail. Private menu actions are invalidated when access changes.
- Online video menus expose the original source page, never the signed media URL. Preparation displays a loading label/spinner on the selected card and ignores duplicate play taps.
- Browser bottom controls use equal columns, consistent 21 pt glyphs and 44 pt targets. Keep the white capsule unchanged. Read the bottom safe-area inset once outside the extending page, cap its compact base at 18 pt, and float transient prompts above the rail without reserving another bottom inset. Use the same film-slate video entry on home and visited pages.

- Generic browser/management menus have no visible title block, large icon or X; content menus retain only one content-title line. Outside taps dismiss without activating underlying content. Tap and hold on collection cards are mutually exclusive. Menu actions run after dismissal and are cancelled on access loss/backgrounding.
- Book menus offer chapters/resume; chapter menus offer source, privacy, offline download/pause/resume/removal and confirmed chapter deletion. Existing offline removal confirmation and protected access remain mandatory.
- Reuse cached site favicons in Hub web cards. Show one nonblocking 1.5-second success message for changes that are otherwise unclear (shortcuts, bookmarks, pinning, copy and privacy moves); replace the current message on repeated actions. Errors remain explicit; existing Undo or Play prompts take priority instead of stacking another success message.
