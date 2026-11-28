<div align="center">
  <img src="Nagi/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="80" alt="Nagi 应用图标：深蓝背景上的奶油色幽灵" />
  <h1>Nagi · 凪</h1>
  <p><b>给自己用的 iPhone 视频播放器。离线观看，也能浏览网页。</b></p>
  <p><a href="README.md">English</a> · 中文</p>
</div>

<table>
  <tr><th>视频列表</th><th>视频播放</th><th>浏览器标签页</th><th>回收站</th></tr>
  <tr>
    <td><img src="docs/screenshots/library.png" width="190" alt="带缩略图与观看进度的本地视频列表" /></td>
    <td><img src="docs/screenshots/player.png" width="190" alt="画面居中并显示控制栏的竖屏播放器" /></td>
    <td><img src="docs/screenshots/browser-tabs.png" width="190" alt="浏览器多标签概览" /></td>
    <td><img src="docs/screenshots/trash.png" width="190" alt="支持恢复和永久删除的回收站" /></td>
  </tr>
</table>

<p align="center"><sub>真实 App 截图，使用演示内容。</sub></p>

## 功能

- **离线视频库**：本地 MP4 播放、缩略图、播放列表与断点续播。
- **手势播放**：进度缩略图、长按 2 倍速、快速跳转，以及亮度和音量手势。
- **内置浏览器**：最多 10 个标签页，支持 Google 搜索、收藏、快捷入口与历史记录；兼容的网页视频可切换到 Nagi 播放。
- **私密空间**：通过 Face ID 或四位密码保护视频。
- **回收站与存储**：恢复视频、永久清空，查看视频占用。保留 7 天，到期项目在 App 打开或回到前台时清理。

## 快速开始

需要 **iOS 17+**、Mac 和 Xcode。

1. 下载源码，用 Xcode 打开 **Nagi.xcodeproj**，在 **Signing & Capabilities** 中选择自己的团队，免费账号可使用 **Personal Team**。
2. 连接 iPhone，按提示开启开发者模式，按 **⌘R** 安装。
3. 点击 **＋** 导入 MP4，或将视频放入 **文件 → 我的 iPhone → Nagi** 后刷新列表。AirDrop 接收的视频也可先保存到「文件」再导入。

免费账号的签名有效期为 **7 天**，到期后通过 Xcode 重新安装即可续签。更新时保持相同的 Team 和 Bundle Identifier，直接覆盖安装以保留视频。[Apple 签名说明](https://developer.apple.com/help/account/basics/about-your-developer-account)。
