# UX principles

For exact behavior and confirmation exceptions, use [product rules](product-rules.md).

- **Consistent controls:** use Phosphor Regular icons, with selected Fill assets for saved states for functional controls. Keep optical size, touch targets and spacing consistent within each toolbar. Native action labels must receive bounded template images because system controls can ignore SwiftUI sizing modifiers. Check safe areas in portrait and landscape; no accidental gaps, clipping or panel overlap.
- **Frequent actions within reach:** keep playback's frequent actions at the bottom: transport on the left, timepoint saving and fullscreen on the right; quality immediately left of fullscreen. Put speed/display settings in More. Use consistent swipe actions for comparable lists. Browser navigation occupies one persistent bottom row; use the top-right video entry and library browser-return action instead of an app-wide tab bar.
- **Empty collections:** center a meaningful icon and short title in the remaining content area on the page background; never render the empty message as a separated list row.
- **Less text, clear meaning:** prefer recognizable icons with accessibility labels. Keep necessary labels for unfamiliar actions, errors and destructive choices; do not add redundant titles, unexplained counts or instructional filler.
- **Stable interaction:** gestures preserve the controls' visibility contract. Release/cancellation clears temporary states. Taps must seek or act once, without an extra tap caused by animation or dismissal.
- **Purposeful motion:** use spatial transitions for swipe actions, tabs and panels, not arbitrary fades. Do not flash an intermediate orientation/layout. Respect Reduce Motion and keep hit testing aligned with the visible controls.
- **Honest feedback:** acknowledge long operations promptly. Show real progress where measurable; otherwise show an indeterminate state. Prevent duplicate submissions, retain useful state on failure and provide a retry/return route.
- **Bounded panels:** follow the player panel rules; adding content must not turn a compact picker into a screen-covering sheet. Menus dismiss when tapping outside without activating the underlying action.
- **Intentional confirmation:** follow the action-specific table in product rules; neither add friction nor remove protection based on a general preference.

## Prototype boundary

For every UI or interaction change, update the existing [prototype.html](ui-redesign/prototype.html) first and obtain user approval before changing app UI. Keep this file as the shared reference; do not substitute separate mockups or images. Implement an approved design without reopening it. Prototype approval does not authorize agent browser/simulator interaction testing; follow the task-specific testing permission.

- **Approved UI redesign reference:** see [Nagi 2.0 UI Redesign Reference](ui-redesign/README.md) ([prototype.html](ui-redesign/prototype.html), [design-board.png](ui-redesign/design-board.png)) for the approved visual system and layout direction. Unbuilt future modules shown in the prototype (`Personal Agent`, `Expense Ledger`, `Life Notes`) are architectural placeholders only and must not be implemented until explicitly requested.
