<div align="center">

<img src="docs/assets/app-icon.png" alt="DockFlip Icon" width="112" height="112" />

# DockFlip

**点击 macOS 程序坞（Dock）中已显示的应用图标，一键隐藏或最小化**

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-Universal-111827)](#安装)
[![Homebrew](https://img.shields.io/badge/Homebrew-Cask-FBB040?logo=homebrew&logoColor=white)](docs/HOMEBREW.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-34C759.svg)](LICENSE)

简体中文 | [English](docs/README_EN.md)

[安装](#安装) · [快速上手](#快速上手) · [使用指南](docs/GUIDE.md) · [安全与隐私](docs/SECURITY.md)

</div>

---

在 macOS 上点击程序坞（Dock）里已经打开并处于前台的应用图标时，系统默认不会把它收起来。

**DockFlip** 补齐了这个顺手的小交互：当应用已经显示在前台时，再点一下它的 Dock 图标即可将其**隐藏**或**最小化**；再点一次又会立刻还原。

与 [TopSwitch](https://github.com/Gotit-zhx/top-switch) 同属一套极简原生 macOS 效率工具系列：纯 Swift 原生开发、零第三方依赖、安装包不足 1 MB、后台几乎零 CPU 与内存占用，完全离线运行。

---

## 主要功能

- **自由选择「隐藏」或「最小化」**：
  - **隐藏应用（类似 `⌘H`）**：整体隐藏应用，干净利落，不会在程序坞右侧堆积最小化缩略图；
  - **最小化窗口（类似 `⌘M`）**：将窗口收入程序坞，并可细选「最小化全部可见窗口」或「仅最小化当前最前窗口」，同时支持在全屏或不支持最小化的窗口上自动回退为隐藏。
- **在菜单栏弹窗中一键切换模式**：点击顶部状态栏图标即可直接切换「隐藏 / 最小化」或快速暂停，右键状态栏图标同样支持快捷切换。
- **严格尊重原生交互**：
  - 仅在应用**处于当前前台且存在可见窗口**时触发收起；如果应用在后台、已隐藏、全部窗口已最小化或在另一个桌面，点击 Dock 图标仍由 macOS 原生激活、还原或切屏；
  - 自动跳过文件夹、废纸篓、文件与分隔线等非应用项；
  - 完整保留 `⌘ + 点击`（在访达中显示）、`⌥ + 点击`（隐藏其他应用）、`⌃ + 点击`、右键菜单和双击行为；
  - 全面兼容底部 / 左侧 / 右侧 Dock、自动隐藏 Dock、图标放大以及多显示器环境。
- **极致轻量化与省电**：
  - 完整 `.app` 体积约 **830 KB**；
  - 独立高优先级 `CGEventTap` 线程仅监听鼠标左键，并通过 O(1) 纯内存边缘预过滤在纳秒级放行 99%+ 非 Dock 区域点击（零额外 IPC）；
  - 弹窗与设置窗口关闭后立即释放 SwiftUI 视图与图形资源，后台常驻近乎 0% CPU 占用；暂停时完全停用事件监听与定时器（0 唤醒）。
- **与 TopSwitch 完美共存**：默认全局打开设置快捷键为 `⌃⌥⌘ .`（与 TopSwitch 的 `⌃⌥⌘ ,` 相邻且互不冲突），支持隐藏状态栏图标、按需显示在 Dock、开机自启与中英文自由切换。
- **完全离线开源**：不联网、不收集任何数据、不记录键盘或点击内容（见 [安全与隐私说明](docs/SECURITY.md)）。

---

## 安装

### 方式一：Homebrew（推荐）

支持 Apple Silicon 和 Intel Mac，官方发布包使用固定持久化证书签名，后续升级会自动保留已授予的辅助功能权限，无需重新授权：

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

### 方式二：下载 DMG 安装包

1. 前往 [Releases 页面](https://github.com/Gotit-zhx/dock-flip/releases) 下载最新的 `DockFlip-x.y.z.dmg`。
2. 双击打开，将 `DockFlip.app` 拖入 **Applications（应用程序）** 文件夹。
3. 由于个人开源项目未购买 Apple 付费公证，首次启动若提示「已损坏」或「无法验证开发者」，在终端执行一次：
   ```bash
   xattr -cr /Applications/DockFlip.app
   ```

### 方式三：从源码编译（仅需系统 Command Line Tools，无需完整 Xcode）

```bash
git clone https://github.com/Gotit-zhx/dock-flip.git
cd dock-flip
make install
```

---

## 快速上手

1. 从「应用程序」或聚焦搜索启动 **DockFlip**。
2. 首次启动会弹出权限引导窗：点击 **「打开系统设置」**，在「辅助功能」列表中开启 **DockFlip**（或直接把引导窗左侧的图标拖进列表），授权后立即生效。
3. 点击程序坞中当前正在使用的应用图标试试看！再次点击即可还原。

### 常用操作

| 想做什么 | 怎么操作 |
| --- | --- |
| 隐藏 / 最小化当前前台应用 | 单击程序坞中该应用的图标 |
| 还原刚刚收起的应用 | 再次单击该应用的程序坞图标 |
| 快速切换「隐藏」或「最小化」 | 左键或右键点击顶部状态栏 DockFlip 图标直接切换 |
| 打开设置（隐藏图标后同样有效） | 按快捷键 **`⌃⌥⌘ .`**，或再次打开 **DockFlip** |

---

## 更多文档

- [详细使用指南与常见问题](docs/GUIDE.md)
- [Homebrew 安装、升级与发版说明](docs/HOMEBREW.md)
- [安全与隐私说明](docs/SECURITY.md)
- [更新日志](docs/CHANGELOG.md)

---

## 同系列应用

- **[TopSwitch](https://github.com/Gotit-zhx/top-switch)** — 在 macOS 顶部菜单栏滚一下滚轮，直接切桌面与切应用

---

## 开源协议

本项目采用 [MIT License](LICENSE) 开源。
