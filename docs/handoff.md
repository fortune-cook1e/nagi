# Current handoff

- **Task:** implement approved fragment browsing, manga bookshelf/continue-reading, ordinary collection Undo, icon semantics and playback return/recovery feedback.
- **Delivered:** library More opens a shared local/online fragment grid scoped to ordinary or unlocked private content. Selecting a fragment overrides initial playback position without changing stored history first, retaining that target across online retries/source refresh. Missing legacy save dates sort after dated points. Existing thumbnail files are reused without remote list-row video requests.
- **Manga:** two-column series/source shelf, entry-time recent reading/collection order, stable chapter navigation, continue/next/reread action and chapter reading indicators. Optional lastReadAt/completedAt preserve old records. Loaded final-image bottom reaching the vertical viewport marks completion; paged completion requires the final image to have loaded. Reader observation remains separate from explicit seek commands.
- **Undo:** ordinary online-video and manga trash operations offer the latest title and five-second Undo. Restore validates the original record and exact removal timestamp, rejects private/changed/purged records, and expires on background. Existing confirmation rules and protected Trash remain in force.
- **Playback/UI:** browser save-prompt playback returns to its browser after successful presentation dismissal. Automatic source refresh displays cancellable progress. Selected Phosphor star/bookmark Fill assets indicate saved states, with Regular outlines otherwise; shortcut uses Plus.
- **Verification:** initial manga rule test failed before implementation. Final serial full suite passed 180 tests. After the final paged-image loading guard, 12 MangaTests passed. Final button/indicator styling compiled in a successful build. Simulator overwrite install and launch succeeded on the existing designated QA simulator (currently named Nagi Testing). Diff whitespace checks passed. No agent UI acceptance or physical-device installation performed for this task.
- **Test note:** an earlier overlapping simulator test launch killed the test connection. Both sessions ended before the clean serial full-suite run above. No assertions were weakened.
- **Pending:** user UX acceptance for the remaining unverified states. No data reset, dependency installation or signing change.

## UI acceptance follow-up

- User requested simulator visual acceptance as well as functional checks. Inspected local empty state, online list, fragments, bookshelf/chapter navigation, browser home/menu/bookmarks, Settings/storage details and native player portrait/fullscreen/playlist/portrait-return.
- Found and fixed long-strip covers shrinking into narrow columns. Generate a bounded 3:4 crop from the top of the original strip, replacing incompatible old cover caches while preserving reading images. Existing decode regression was extended, failed before implementation, then all 12 MangaTests passed. Final build and simulator overwrite install/launch succeeded.
- Chapter navigation now hides the library header/category picker, uses a consistent page background and a bounded custom back icon with iOS availability handling. Rechecked actual bookshelf cover, chapter layout and back navigation after installation.
- Inspected states showed no further obvious icon deformation or overlapping content. Private/Trash unlocked screens, empty manga/fragment fixtures, every error state and real devices were not visually verified. Player inspection advanced the sample online playback position slightly. Personal screenshots were not saved to the repository.

## Passive manga collection and continuous reading

- Approved scope: collect only the current page; prefer an explicit document-bound image manifest, accumulate image references as the user browses, retain removed virtual nodes' previously observed references, and allow partial collection followed by manual updates. Never scroll or operate pagination for the user.
- BrowserModel injects a bounded/debounced main-frame collector. Its snapshot resets on document/URL changes and stores at most 1,000 image references. Existing chapter updates merge exact URLs using explicit page numbers when complete, otherwise overlap anchors, preserving the read image rather than its old numeric index. New pages invalidate an old completion marker. Preview distinguishes evidence-backed completeness from potentially incomplete collections.
- Continuous reader stacks use zero spacing between images. Source-image margins remain unchanged.
- Verification: regression tests failed before the collector existed. Full suite passed 182 tests; after the final completeness-evidence reset change, all 14 MangaTests passed, including removed-node accumulation, SPA route isolation, declared-manifest completeness, no automatic scrolling and partial merge/read-image preservation. Final simulator build/install/launch succeeded. Diff whitespace check passed.
- UI: entered an existing saved chapter and checked reading chrome. The retained PicaWeb chapter remains blank in the simulator, including before this change; its real-site scroll-to-collection flow is unverified. Synthetic WKWebView cases exercise the lifecycle. No real-device installation or commit. Simulator reading inspection updated the sample chapter progress.
- Limit: unsaved discovery lives with the loaded document and resets on reload/URL change or page eviction. Already saved chapter images remain stored and merge on recollection. Arbitrary site-internal APIs, canvas-only images and cross-page pagination are outside this scope.

## UI redesign prototype reference

- **Approved reference added:** stored the user-approved Nagi 2.0 visual redesign prototype in [docs/ui-redesign/README.md](ui-redesign/README.md), [prototype.html](ui-redesign/prototype.html), and [design-board.png](ui-redesign/design-board.png), linked from [UX principles](ux-principles.md).
- **Scope note:** no SwiftUI code or existing app behavior was altered for the redesign yet. Unbuilt lifestyle modules depicted in the prototype (`Personal Agent`, `Expense Ledger`, `Life Notes`) are layout placeholders for future expansion only—future coding agents should migrate existing implemented features first and omit unrequested modules.

## Prototype-first refinement

- User requires all UI/interaction changes in `docs/ui-redesign/prototype.html` first, followed by user approval before app implementation; canonical rule is in UX principles and linked from AGENTS.md.
- The current eleven-point refinement is proposed in that same prototype (category-specific content, media filters, visible settings, custom menus/fragment removal, online loading/source route, browser footer and semantic light/dark icons). No SwiftUI changes, build or simulator installation in this task.
- User explicitly stopped agent interaction checks. Only static source/syntax validation is allowed for this delivery; prototype UX approval remains pending.

## Approved prototype refinement implementation

- Implemented All-only summary cards, heading-free category walls, persistent media-source filters, visible header Settings and custom management/video/fragment/browser panels. Single taps still play directly. Panels dismiss before running their actions; private actions are invalidated on access-generation changes. Fragment deletion confirms, removes the timepoint/thumbnail and preserves the video.
- Online cards show preparation feedback and reject duplicate play taps; their menu opens the source webpage. Play glyphs have stable dark backing and chrome uses adaptive semantic colors.
- Browser rail now uses equal slots, 21 pt glyphs, a 58 pt opaque surface and 18 pt side margins matching the prototype. Removed vertical bottom padding; both page and outer tab backing extend into the bottom safe area rather than leaving a clipped strip.
- Verification: regression-first test compilation initially failed for the missing media-filter type. App and XCTest bundle compile with build-for-testing. Mac-host checks execute the actual media-filter/timepoint-store sources: filter matrix, locked deletion, preserving other points/sources, persistence, thumbnail removal and late-capture prevention passed. XCTest simulator execution was deliberately not run because it installs/runs a simulator host. No simulator installation or UI acceptance; the user checks appearance and gestures. No commit/push.

## Chapter/menu prototype revision (2026-12-04)

- User aligned the eight reported issues through Q&A: chapter-list-first navigation even for one chapter; compact header-free generic menus, title-only content menus and outside-tap dismissal; book/chapter-specific actions; deduplicated Settings/analysis entries; 1.5-second replaceable success feedback; favicon restoration; unchanged capsule with a smaller bottom base; film-slate browser header icon.
- Updated only the existing prototype and reference notes. Samples cover multi/single chapters, chapter source/privacy/offline/removal menus, direct video/fragment taps and long press, shortcut feedback and browser menus. App code has not been repaired in this round.
- Read-only native findings: Hub grouped book+host but tapped the first chapter; LibraryView then MangaCollectionView stacked two full-screen presentations. Long-press handlers exist, so gesture/presentation failure is still a hypothesis. Hub web cards omit the existing favicon renderer; shortcut success branches omit feedback. The native footer has no remaining explicit bottom padding; safe-area and conditional prompt reservation need investigation during implementation. Do not claim background extension alone removes layout space.
- User performs visual/interaction review. No UI operation checks, app build, simulator installation, commit or push for this prototype-only task.

## Chapter/menu implementation (2026-12-04)

- Covers now open the series/source chapter root, even for one chapter. Explicit resume/search/Stage entries open a reader root directly. Chapter/next/back use one NavigationStack; no nested reader full-screen cover. Chapter menus restore source, private moves and offline management/removal/deletion with confirmation, scoped access and existing Undo.
- Collection cards use an exclusive hold/tap gesture rather than adding a hold to a Button. Shared menus now present through one UIKit boundary with a blocking scrim that dismisses on outside tap; generic menu headers/X are omitted and content titles stay compact. Selection runs after dismissal and is invalidated on access/background changes.
- Global Settings is only in Hub management. Browser analysis is only in the rail; browser-specific preferences are named Analysis Settings. Hub web cards reuse the cached favicon renderer. Token-based 1.5-second feedback covers shortcut/bookmark/pinning/copy/private changes without competing with Undo/Play prompts.
- BrowserTabsView reads the bottom inset before extending its page; the rail uses one compact base capped at 18 pt. Undo/Play prompts overlay above it instead of reserving a second safe-area inset. Capsule dimensions remain unchanged; header video entry consistently uses film-slate.
- Regression-first test compilation initially failed for missing navigation/feedback types. Mac-host checks executing the production navigation, feedback and footer-layout files passed: chapter-list-first/direct-resume, next/back without stacked readers, stale message expiration and bottom-inset capping. App and XCTest bundle compile. XCTest execution, real gesture/presentation behavior, favicon availability and actual safe-area appearance are not verified; user prohibited simulator installation/operation. No dependency, data migration, commit or push.

## Home scrolling regression repair (2026-12-04)

- Reproduced actual touch drags that only collapsed the capsule without moving content. Empty-gap drags moved the list, confirming card-specific interception. High-priority/exclusive SwiftUI gestures and per-card UIKit menu anchors were both removed from the scroll path.
- Final implementation uses standard Buttons with simultaneous long press, suppresses the release tap, and clears suppression after menu dismissal. One RootView-owned action presenter/host replaces all per-card presentation anchors. Deferred actions still validate access and cancellation before execution.
- Touch acceptance additionally caught stale first-entry manga parameters and a suppressed first short tap after closing a hold menu. Manga presentation now carries an explicit identifiable route; same-card taps reset after dismissal. A single tap opens the intended chapter list directly.
- Verification: 10 UIThemeAndHubTests passed, including hold/release reset, post-dismiss action dispatch and invalidated/denied access. Final build, simulator overwrite installation and launch succeeded on the designated QA simulator (currently named Nagi Testing).
- Actual simulator acceptance passed: up/down drags from manga/video/fragment covers and text, content movement (not just capsule changes), no accidental playback/menu during scrolling, stationary holds on video/fragment/chapter cards, outside dismissal, subsequent same-card short tap and single-entry manga chapter navigation. No real-device test, media deletion, favorite modification or personal screenshots saved. No commit/push.

## Review and commits (2026-12-04)

- Reviewed the accumulated changes and committed them in three functional batches: manga collection/reading (`a1a6e6e`), Hub and shared action menus (`28ada07`), and saved fragments/undo (`932e9e7`).
- No clear correctness issues were found in this review. `git diff --check` passed.
- Revalidation was blocked in this environment: CoreSimulator services were unavailable, and `xcodebuild build-for-testing` stopped because Asset Catalog compilation could not create its temporary directory under `/tmp`. No tests, build, install or new UI acceptance are claimed for this review.
