# Current handoff

Replace this snapshot after a non-trivial task or interruption; Git holds history.
Verify the checkout before relying on it. Keep temporary progress here, long-term rules in their canonical documents, and personal data out.

- **Task:** improve the playback quality picker presentation.
- **Completed:** changed the quality picker in `PlaybackView.swift` from a bottom panel into a button-anchored popover with a compact vertical list and a checkmark for the active quality. Kept the existing quality switching and source-page route when no alternatives are available.
- **Verification:** Swift syntax parsing and `git diff --check` passed.
- **Blocked:** Xcode build and simulator discovery could not complete because the sandbox denied Xcode access to `/tmp` and CoreSimulator/Xcode support paths. No app build, test, install or UX acceptance is verified. The user has also separately reported an unresolved `PhosphorSwift` module dependency.
- **Next:** after sandbox access is updated, build and test using the steps in [development](development.md), install to Nagi Online QA, and ask the user to verify the picker experience.
