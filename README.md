<div align="center">
  <img src="Nagi/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="80" alt="Nagi app icon: a cream ghost on a deep blue background" />
  <h1>Nagi · 凪</h1>
  <p><b>A personal iPhone video player. Watch offline. Browse freely.</b></p>
  <p>English · <a href="README_CN.md">中文</a></p>
</div>

<table>
  <tr><th>Library</th><th>Player</th><th>Browser tabs</th><th>Trash</th></tr>
  <tr>
    <td><img src="docs/screenshots/library.png" width="190" alt="Local video library with thumbnails and watch progress" /></td>
    <td><img src="docs/screenshots/player.png" width="190" alt="Portrait playback with video controls" /></td>
    <td><img src="docs/screenshots/browser-tabs.png" width="190" alt="Browser tab overview" /></td>
    <td><img src="docs/screenshots/trash.png" width="190" alt="Trash with restore and permanent delete actions" /></td>
  </tr>
</table>

<p align="center"><sub>Real app screenshots with demo content.</sub></p>

## Features

- **Offline video library** — Local MP4 playback, thumbnails, playlists, and saved watch progress.
- **Gesture controls** — Scrub previews, hold for 2× speed, quick skips, and brightness and volume gestures.
- **Built-in browser** — Up to 10 tabs, Google search, bookmarks, shortcuts, and browsing history. Native playback for compatible web videos.
- **Private space** — Protect videos with Face ID or a four-digit PIN.
- **Trash and storage** — Restore deleted videos, permanently clear trash, and see where video storage goes. Seven-day retention, with expired items cleared when the app opens or resumes.

## Quick Start

Requires **iOS 17+**, a Mac, and Xcode.

1. Download the source and open **Nagi.xcodeproj** in Xcode. Select your own team under **Signing & Capabilities**; a free **Personal Team** works.
2. Connect your iPhone, enable Developer Mode when prompted, and press **⌘R** to install.
3. Import MP4s with **＋**, or place them in **Files → On My iPhone → Nagi** and refresh the library. AirDrop videos can be saved to Files and imported the same way.

Free Personal Team signing expires after **7 days**; rebuild with Xcode to renew it. Keep the same Team and Bundle Identifier when updating, and install over the existing app to retain your videos. [Apple's signing guide](https://developer.apple.com/help/account/basics/about-your-developer-account).
