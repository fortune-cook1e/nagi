# Current handoff

Replace this snapshot after a non-trivial task or interruption; Git holds history.
Verify the checkout before relying on it. Keep personal data out.

- **Task:** simplify playback controls and make online favorites toggleable in webpage analysis.
- **Completed:** removed the standalone timepoint-list button from portrait and landscape player chrome while preserving marker and `+N` access. Removed whole-video favorite controls from playback, keeping timepoint saving and the settings-based source update. The analysis star now adds or moves an existing online favorite to the recoverable trash, clearing its saved state without starting playback. Updated product and UX rules.
- **Verification:** changed Swift files and focused test parse successfully; `git diff --check` passes. `xcodebuild -showdestinations` could not discover a simulator runtime, and `simctl` could not connect to CoreSimulator; focused tests, app build/install and UI acceptance were not run.
- **Next:** rerun the analysis cancellation test, build/install to Nagi Online QA when simulator access is available, then user experience acceptance. No commit/push requested.
