# Current handoff

Replace this snapshot after a non-trivial task or interruption; Git holds history.
Verify the checkout before relying on it. Keep temporary progress here, long-term rules in their canonical documents, and personal data out.

- **Task:** three features committed (source-webpage swipe, browser settings, mini-player).
- **Completed:**
  - Source-webpage trailing swipe action on online favorites (`OnlineVideoRow.swift`).
  - Browser settings page with configurable video analysis duration filter (`BrowserSettingsView.swift`, `BrowserStore.swift`, `BrowserModel.swift`, `BrowserView.swift`, `WebVideoHandoff.swift`).
  - In-app floating mini-player with free positioning, pinch-resize, tap controls (`MiniPlayerOverlay.swift`, `LibraryModel.swift`, `PlaybackView.swift`, `RootView.swift`).
- **Verification:** 133 tests passed (0 failures); build/install to simulator pending.
- **Pending:** user experience acceptance on the simulator; push not requested.
- **Next:** build and install to simulator, then wait for user feedback.
