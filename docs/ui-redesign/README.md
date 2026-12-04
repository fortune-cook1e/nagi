# Nagi 2.0 UI Redesign Reference

Approved visual direction and interactive prototype for Nagi's upcoming overall UI redesign.

- **Interactive prototype:** [prototype.html](prototype.html) (open in a browser to test Light/Dark canvas switching, How We Feel 4-quadrant mood glows, category pill filtering, scroll-collapsing Omni-Bar, Stage card switcher, and thumb-zone Omni-Command).
- **Visual overview board:** [design-board.png](design-board.png) (5 reference screens side-by-side).

## Scope boundary for coding agents

- **Adopt the UI architecture and visual system for existing features first:** Local Videos, Online Videos, Saved Timepoint Fragments, Manga Bookshelf & Reader, Browser Tabs/Bookmarks/History, Floating Mini-Player, Private Vault, and 7-day Trash/Undo.
- **Do not invent unbuilt features:** `Personal Agent`, `Expense Ledger`, and `Life Notes` appear in the prototype **only** as placeholders demonstrating how future personal-lifestyle modules slot into the Bento and Masonry layout. Do not build Agent, accounting, or note-taking backends/UI unless explicitly requested in a future task; omit unbuilt module cards until those features exist.
- **Authoritative behavioral contracts:** Existing playback, browser navigation, privacy, confirmation, and storage guarantees in [product rules](../product-rules.md) and [development](../development.md) remain binding unless updated alongside an approved change.

## Visual & spatial system

### 1. Canvas & How We Feel mood palette

- **Light Canvas (daytime / default lifestyle surface):**
  - Background: `#F7F5F0` (warm alabaster)
  - Primary card surface: `#FFFFFF` (hairline `rgba(24, 24, 27, 0.06)`, soft ambient shadow)
  - Secondary surface: `#EFECE6`
  - Text: `#18181B` primary, `#71717A` secondary, `#A1A1AA` muted
- **Dark Canvas (nighttime / media focus):**
  - Background: `#111216` (soft charcoal)
  - Primary card surface: `#1B1C22` (hairline `rgba(255, 255, 255, 0.07)`)
  - Secondary surface: `#24262E`
  - Text: `#F4F4F5` primary, `#A1A1AA` secondary, `#63636E` muted
  - Video playback and manga reading remain full-dark immersive experiences.
- **Four-Quadrant Mood Accents (restraint rule: ~85–90% neutral canvas, ~10–15% mood surfaces/pills/glows):**
  - **Coral Rose** (`#E05E79` light / `#FF85A1` dark) — media, manga, favorites, private boundaries (preserves Nagi's original accent).
  - **Warm Amber** (`#E59524` light / `#F5B041` dark) — highlights, active prompts, future Agent slot.
  - **Sage Green** (`#2E8562` light / `#58B98D` dark) — calm organization, completed state, future life/ledger slot.
  - **Serene Blue** (`#4673A8` light / `#6FA3DC` dark) — web browser, saved bookmarks, focused reading.
- **Borderless depth:** Prefer continuous squircle corners (`22–28 pt`), subtle surface contrast, and frosted glass over `1 px` dividers or default inset-grouped list chrome.

### 2. Three-layer navigation & layout

1. **Personal Hub (`01` / `02`):**
   - Compact date/mood header with circular Private Vault and Theme buttons; no greeting title. Global Settings lives in the management menu.
   - Horizontal Filter Pills (`All`, `Manga`, `Videos & Fragments`, `Web Bookmarks`, and future life categories as they are built).
   - **Bento Focus row:** high-priority resume card (e.g. latest manga/video progress) paired with compact summary cards.
   - **Pinterest-style 2-column Masonry waterfall:** variable-aspect cards (`3:4` manga covers, `16:10` / `16:9` videos, `4:3` saved fragments, compact web bookmark cards) with minimal card chrome (media + title + 1 metadata row).
2. **Arc-style Floating Omni-Bar & Stage Switcher (`03` / `04`):**
   - **Floating frosted capsule (`58 pt` height resting):** collapses smoothly to a compact pill (`44 pt`) when scrolling down.
   - **Left — Stage (`03`):** 2-column card overview uniting active contexts (browser tabs, paused/active mini-player, current manga session) without a traditional bottom tab bar.
   - **Center — Omni-Command (`04`):** thumb-zone input bar anchored above the keyboard with pinned shortcuts and unified instant suggestions (local/online library, bookmarks, web URL/Google search).
   - **Right — Contextual Action (`+` / Menu):** primary contextual action for the active surface.
3. **Immersive Focus Studio:**
   - Playback and manga reading launch into full-screen zero-chrome views and return smoothly to the Hub or Stage.

## Implementation notes for SwiftUI agents

- **Icons:** Map all UI icons through `NagiIcon` using bounded Phosphor Regular SVGs (and Fill assets for selected saved states) per [development](../development.md). Do not use emojis in production UI chrome.
- **Typography:** Use system SF Pro / PingFang SC hierarchy with `.monospacedDigit()` for timestamps, progress percentages, counts, and numeric figures.
- **Motion & Accessibility:** Honor `accessibilityReduceMotion` for Omni-Bar collapse and card transitions; preserve `44×44 pt` minimum touch targets.
- **Incremental delivery:** Refactor in verifiable stages (design tokens -> Hub Bento/Masonry -> floating Omni-Bar & Stage -> immersive handoffs), updating [product rules](../product-rules.md) and [UX principles](../ux-principles.md) when approved navigation contracts change.

## Native parity checks

Use `prototype.html` as the visual reference; keep its sample artwork/content distinct from actual stored user content.

- Hub opens All Spaces. Manga, Media & Fragments and Web Clippings filter the same mixed two-column masonry wall. Header and pills scroll with the content. Resume and saved-fragment summaries appear only in All Spaces; category views begin directly with content and Media has a source filter.
- Keep the 1.15:0.85 Bento ratio, 18 pt content margins, 13.5 pt filter/card labels, 22–26 pt continuous card corners and floating 58/44 pt capsule geometry. Media cards retain coral identity while the mood badge cycles the ambient accent.
- Tapping the mood badge cycles directly; theme uses a circular sun control. Respect hidden private-entry settings. Global Settings, import and protected Trash live in the capsule management panel; avoid repeated Settings shortcuts.
- Stage includes active browser tabs, mini-player and the current manga reading context. Commands and Stage dismiss before presenting a player, reader, importer or settings.
- Check physical touch scrolling in the simulator, not only mouse-wheel events. Collapse observes simultaneous vertical user gestures without driving the scroll view. Honor Reduce Motion for press/collapse feedback.
- Prototype Agent/ledger/life screens remain future-module placeholders under the scope boundary above. Existing real playback/reading actions replace the prototype's demonstration-only destination handlers.

## Earlier implemented prototype refinement

- Only All Spaces shows resume and saved-fragment summaries. Category views show content directly; Media adds All / Online / Fragments / Local filters. Greeting, collection-wall labels and the web-exploration summary are omitted.
- Settings is visible in the header; import and Trash stay in the contextual management menu. Settings storage uses clearly marked sample data.
- Tap video cards to enter playback directly; long press/right-click opens custom content actions. Fragments can be deleted with confirmation. Online menus include Source Page; opening online playback demonstrates loading feedback.
- Browser preview includes one bottom toolbar with continuous safe-area backing. Functional chrome uses semantic light/dark text colors and bounded Phosphor icons.
- Use the existing studio controls to preview menus, categories and both appearances. Player, browser, storage and deletion examples are local demonstrations, not real media operations. Native implementation is built without simulator installation or interaction acceptance, per user instruction.

## Approved chapter/menu refinement (2026-12-04)

- Covers enter a series/source chapter list, including single-chapter books; chapter taps enter reading in the same navigation stack. Continue Reading is the explicit direct-reader shortcut. Book menus offer chapters/resume; chapter menus offer source, privacy, offline management and confirmed chapter removal.
- Browser/management menus have no visible generic header, large icon or X. Content menus keep one title line. Outside taps dismiss without activating content underneath. Long press/right-click examples remain available for manga, video and fragments.
- Global Settings appears only in the Hub management menu. Browser video analysis appears only in the bottom rail; its dedicated preferences are named Analysis Settings.
- Web cards show a small site favicon (the sample references Arc with an icon fallback). Success feedback lasts 1.5 seconds, replacing the current message. Example changes remain in memory and reset on reload; no real media, clipboard, browser history or downloads are changed.
- Keep the white browser capsule unchanged. Reduce only its bottom base (18 px in the fixed phone preview); native implementation must account for the actual home-indicator inset exactly once. Keep the existing film-slate top-right icon.
- Native implementation is compiled; user experience acceptance remains pending. No agent browser/simulator interaction checks or installation were performed for this revision.
