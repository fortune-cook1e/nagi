# Current handoff

Replace this snapshot after a non-trivial task or interruption; Git holds history.
Verify the checkout before relying on it. Keep temporary progress here, long-term rules in their canonical documents, and personal data out.

- **Task:** repair missing thumbnails for existing online favorites.
- **Completed:** missing list covers now load bounded source-page metadata/images and cache small JPEGs without loading video assets. Coalesce duplicate requests; reject late writes after removal, source/privacy changes or access cancellation. Existing cached covers are reused.
- **Verification:** regression tests failed before implementation; all 12 online-video tests then passed. Simulator build/install succeeded. In Nagi Online QA, both reported Eporner items automatically displayed cached 180x101 covers (under 6 KB each). All 15 saved records retained identical non-cover metadata. `git diff --check` passed.
- **Limitations:** pages without a usable public poster or requiring authentication may retain the placeholder. No real-device acceptance or full-suite run this task.
- **Next:** user acceptance; no commit or push requested.

## Follow-up: online favorite source pages

- **Confirmed behavior:** all source-page entry points open a foreground tab while retaining the current tab. Repeated URLs still create new tabs. At 10 tabs, close the oldest non-current tab by creation order without a notice.
- **Completed:** `BrowserTabsModel.openOnlineSource` creates the source tab directly, preserves the selected tab, and evicts the oldest background tab only when needed. Added tests for foreground opening, duplicate URLs and full-cap eviction. Documented the behavior in [product rules](product-rules.md).
- **Verification:** Swift syntax parsing and `git diff --check` passed. Focused tests and Xcode build/install remain unverified.
- **Next:** run the new source-tab tests and build/install to Nagi Online QA, then request user experience acceptance.

## Follow-up: timepoint marker thumbnails

- **Confirmed behavior:** show saved-timepoint thumbnails above progress markers, controlled by a global setting in More settings (default on). Show one 56×32 pt representative thumbnail per non-overlapping cluster; `+N` opens the other points in the cluster. The preview seeks to its represented point. Missing images are omitted and close markers are summarized instead of stacking thumbnails. Previews remain visible while controls are visible, including while scrubbing. Marker selection remains unchanged.
- **Completed:** added the persistent setting, non-overlapping representative previews for the full player, direct seek and cluster-choice actions, and focused tests. Compact floating mini-player remains unchanged.
- **Verification:** `swiftc -frontend -parse` and `git diff --check` passed. The last suite run had one failure in `testTimepointMarkerPreviewRequiresAnExistingThumbnailFile`: its fixture reused the pre-capture point value; it now reloads the updated point. This correction is not rerun. Type-checking was blocked when the sandbox denied access to `~/.cache/clang/ModuleCache`; Xcode destination discovery found no simulator runtime and reported denied access to Xcode/CoreSimulator paths.
- **Next:** user will run the focused timepoint tests and build/install to Nagi Online QA, then perform experience acceptance.

## Follow-up: online playback preparation retry

- **Confirmed behavior:** before opening a saved online video, retry once after 400 ms only for a timeout or interrupted connection. Use a fresh asset per attempt with the existing 12-second deadline; preserve the saved source, progress and identity. Terminal failures still use the existing retry/source-page UI.
- **Completed:** bounded retry with wrapped network-error detection, deadline/cancellation separation and source/privacy checks before retry and after loading; added five regression tests. Other pending changes were retained.
- **Verification:** old single-attempt behavior failed four new regression tests; all 17 online-video tests now pass. Current app build and installation/launch to Nagi Online QA passed. The full suite then had one failure in `testTimepointMarkerPreviewRequiresAnExistingThumbnailFile`; its stale test fixture was corrected in the timepoint-thumbnail follow-up but has not been rerun. No agent UX acceptance or real-device testing this task.
- **Next:** user experience acceptance; rerun the corrected timepoint test. No commit/push requested.
