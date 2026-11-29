# Product rules

Approved behavior to preserve, not a feature backlog. Report discrepancies before changing the contract.

## Playback

- Local MP4 files play inside Nagi; support its Files directory and AirDrop/Open In imports without removing the external original.
- Open local and native web playback in portrait, centered on the screen. Fullscreen is an explicit user action; restore portrait before revealing the library.
- Progress supports taps and drags. Video-area scrubbing preserves the controls' previous visibility; progress-track taps do not immediately hide controls. Refresh the idle countdown after adjustment.
- Progress-track scrubbing shows a preview; video-area scrubbing shows one only when controls are visible. Long press temporarily uses 2x, then restores the previous speed; cancellation/backgrounding must not resume playback unexpectedly.
- In full-player progress controls, an enabled global setting (default on) shows one 56×32 pt representative thumbnail per non-overlapping timepoint cluster. Each preview seeks to its represented point; `+N` opens the other points in the cluster. Missing images are omitted, close markers are summarized instead of stacking thumbnails, and previews stay visible with the controls (including during scrubbing). Do not show a separate timepoint-list button in playback chrome; keep the list available through marker selection and `+N`.
- In landscape, playlist/timepoint/settings panels take real space on the right and resize the video area, without an unused outer strip. Portrait panels remain compact, below half the screen.
- Timepoints have small thumbnails and circular progress markers. Locked private content must not expose its timepoints.
- Offer one choice per resolution. Verify the actual resolution when switching; on failure retain the previous video, position and playback intent. Do not claim an unverified HLS rendition is a fixed resolution.
- Non-private playback can minimize from More settings into a draggable, pinch-resizable in-app floating mini-player (freely positioned within the safe area, matching video aspect ratio up to screen width with edge margin) across tabs; private videos cannot enter mini-player mode.

## Browser and online videos

- Keep at most 10 tabs, with at most the current and most recent web pages resident; release background pages on memory pressure. Switching away pauses page media. History keeps at most 100 entries.
- A favorite's Refresh action starts one temporary page, with a 15-second automatic limit. Reuse that same page in a foreground tab if manual interaction is needed, retaining the current tab. At 10 tabs, close the oldest non-current tab without an additional notice. Close the temporary refresh tab/page when the operation ends.
- New tabs select a fresh home page, with a card-scale transition. Home resets the address draft; search uses Google, while valid web addresses open directly.
- Bottom actions: back, forward, centered new-tab button, tab count, video analysis, menu. Home and history live in the menu; bookmarks are available from home and the menu. Show all shortcuts on home, followed by the bookmarks entry.
- Bookmarks support website icons, optional domain grouping, pinning and swipe actions. Show the saved date when known; leave legacy unknown dates blank.
- Analysis lists detected videos for explicit play/save selection; its star toggles online collection membership, and cancelling a saved item moves it to the recoverable trash. Keep whole-video favorite controls out of playback chrome; timepoint saving remains available there. Analysis does not auto-play or skip ads. Exclude known ads and known durations below the configured minimum threshold (10 seconds by default; 0 disables duration filtering); retain unknown durations until selection validates them. Detection is not a guarantee of native playback support.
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

Removing a shortcut is not deleting its bookmark. A trashed favorite must be restored rather than silently recreated.
