# Development

## Ownership and invariants

| Area | Main owners |
| --- | --- |
| Library, local file operations, protected access | `LibraryModel`, `VideoFileStore`, `PrivateVault` |
| Per-page browser/media discovery | `BrowserModel`, `WebVideoScript`, `WebVideoHandoff` |
| Tab lifetime and metadata | `BrowserTabsModel`, `BrowserTabSession` |
| Webpage bookmarks/history/icons | `BrowserStore`, `WebsiteIcon` |
| Online records and on-demand playback | `OnlineVideoStore`, `OnlinePlayback`, `OnlineSourceRefresh` |
| Playback, qualities and timepoints | `PlaybackModel`, `PlaybackQuality`, `PlaybackTimepoints`, `TimepointThumbnail` |

- Keep UI presentation, state ownership and persistence responsibilities distinct. Use existing owners before adding layers. Xcode synchronizes source folders; do not manually add ordinary source files to `project.pbxproj`.
- Preserve stored-data compatibility and user media. Failed decoding must not become an empty successful write; use atomic persistence. Never reset data to fix a test, build or install failure.
- Bind async work to its page/tab/video/request identity. Cancel on invalidation and reject late completions before saving or presenting UI. Release players, web views, assets and observers when their owner ends.
- Generate small covers/previews on demand; do not open remote assets for every list row. Honor the resource limits in [product rules](product-rules.md).
- Use only the required Phosphor Regular SVGs and the selected star/bookmark Fill states in `Nagi/Assets.xcassets/Phosphor` through `NagiIcon` mappings; do not add the full icon package. Preserve vector rendering, template tinting and accessibility labels. Keep provenance and the MIT notice in `Nagi/Resources/Phosphor-ATTRIBUTION.txt`.
- Keep cookies scoped to the intended media host/path and approved request context. Do not forward all cookies or weaken navigation/protection checks for compatibility.
- Keep credentials, cookies, signed URLs and personal media details out of logs, screenshots, fixtures and handoffs. Use synthetic test data and redact necessary diagnostics.

## Verification

Use regression-first tests for bugs and TDD for changed business rules, important state transitions or security boundaries. Extend existing relevant tests; choose the lowest-cost sufficient layer. Do not duplicate implementation details in tests.

For code changes, run relevant tests, build and install to the designated simulator. Run broader tests when shared behavior or unresolved failures justify them. Do not weaken assertions. Report unavailable checks; a build is not a test run or UX acceptance. No app checks are required for prose-only documentation changes.

Run from the repository root. Discover the current destination; use **Nagi Online QA** for simulator work. If it is unavailable or ambiguous, report it instead of silently choosing a different device. Keep machine-specific IDs/build output out of the repository.

```sh
xcodebuild -project Nagi.xcodeproj -scheme Nagi -showdestinations
xcrun simctl list devices available
```

Set `NAGI_SIM_ID` to the discovered simulator ID and `NAGI_BUILD_DIR` to a temporary build directory. Boot that simulator if needed, then:

```sh
# Add -only-testing:NagiTests/<class>/<method> for focused tests.
xcodebuild -project Nagi.xcodeproj -scheme Nagi -configuration Debug \
  -destination "id=$NAGI_SIM_ID" -derivedDataPath "$NAGI_BUILD_DIR" test

# Build the app to install, including when tests were filtered.
xcodebuild -project Nagi.xcodeproj -scheme Nagi -configuration Debug \
  -destination "id=$NAGI_SIM_ID" -derivedDataPath "$NAGI_BUILD_DIR" build
xcrun simctl install "$NAGI_SIM_ID" \
  "$NAGI_BUILD_DIR/Build/Products/Debug-iphonesimulator/Nagi.app"
```

`build-for-testing` compiles the test bundle but does not execute tests. Successful simulator installation does not establish that the interaction works; follow the acceptance policy in [AGENTS.md](../AGENTS.md).

For an explicitly requested iPhone build, use the existing signing configuration:

```sh
xcodebuild -project Nagi.xcodeproj -scheme Nagi -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath "$NAGI_BUILD_DIR" build
```

Do not change Team/Bundle ID, uninstall the app or erase a simulator to bypass a failure. Real-device installation needs the user's explicit request; do not substitute simulator builds for device builds.

- `MangaNavigationState` owns root/chapter/reader routing; do not reintroduce a reader cover inside the manga collection cover. `NagiCardButton` uses a standard Button with a simultaneous long press and release-tap suppression; clear that suppression when its menu closes. `NagiActionPresenter` and the single RootView `NagiActionHost` own the UIKit presentation boundary, dismissible scrim and action-after-dismiss sequencing. Never mount UIKit presentation anchors inside scrolling cards. `NagiFeedback` uses message tokens so stale timers cannot clear replacement feedback.

- Card gesture regression: physically drag from a manga/video/fragment thumbnail and title in both directions. Content must move without opening playback or a menu; capsule collapse alone is not proof of scrolling. A stationary hold opens one menu, an outside tap dismisses it, and a subsequent short tap on that same card must immediately open one intended destination. Keep the card gesture simultaneous with ancestor scrolling, while tap/hold remain exclusive internally.
