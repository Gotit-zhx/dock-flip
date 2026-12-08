<div align="center">

<img src="docs/assets/app-icon.png" alt="DockFlip Icon" width="112" height="112" />

# DockFlip

**再点一下程序坞里的图标，直接隐藏或最小化当前应用**

[![macOS](https://img.shields.io/badge/macOS-13.0%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Arch](https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-Universal-111827)](#安装)
[![Homebrew](https://img.shields.io/badge/Homebrew-Cask-FBB040?logo=homebrew&logoColor=white)](docs/HOMEBREW.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-34C759.svg)](LICENSE)

简体中文 | [English](docs/README_EN.md)

[安装](#安装) · [快速上手](#快速上手) · [使用指南](docs/GUIDE.md) · [安全与隐私](docs/SECURITY.md)

</div>

---

平时用 Mac 切软件时，点一下程序坞（Dock）里的图标就能把窗口切到前面来；但看完想顺手再点一下把它收下去，macOS 默认并不会有反应，还是得再去点左上角的小黄点或者按 `⌘H` / `⌘M`。

**DockFlip** 就是为了补上这个顺手的小动作：当某个应用已经在最前面显示着，再点一下它在程序坞里的图标，就能直接把它**隐藏**或者**最小化**；再点一次，又会马上回到屏幕上。

它和 [TopSwitch](https://github.com/Gotit-zhx/top-switch) 属于同一套轻量小工具，纯本地运行，平时安静待在后台几乎不占资源，也不联网。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/demo-hide.svg" alt="点击程序坞图标隐藏应用演示" width="420" />
      <br />
      <sub><strong>隐藏应用</strong>：再点一下当前应用的图标直接隐藏，程序坞保持清爽</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/demo-minimize.svg" alt="点击程序坞图标最小化窗口演示" width="420" />
      <br />
      <sub><strong>最小化窗口</strong>：再点一下把窗口收入程序坞，再次点击立刻还原</sub>
    </td>
  </tr>
</table>

---

## 主要功能

- **隐藏还是最小化，按习惯来**：
  - **隐藏应用**：和按 `⌘H` 一样，整套窗口干脆收起，不在程序坞右侧多出最小化缩略图；
  - **最小化窗口**：和按 `⌘M` 一样，把窗口缩进程序坞，还可以选择一次收起该应用的全部窗口，或者只收起最前面那一个；遇到全屏之类没法最小化的窗口，也能自动改为隐藏。
- **在状态栏里随手切换**：点一下顶部菜单栏的小图标，就能直接切换「隐藏 / 最小化」或暂时暂停，右键图标同样可以快捷操作，不用每次进设置窗口。
- **不打扰系统原本的用法**：
  - 只有应用**已经在最前面显示着**的时候才会收起；如果应用在后台、已经隐藏、窗口全最小化了，或者窗口在另一个桌面，点图标还是照常帮你切过来、还原或者切桌面；
  - 文件夹、废纸篓、右键菜单，以及 `⌘ + 点击`（在访达中显示）、`⌥ + 点击`（隐藏其他应用）等系统自带的手势全部原样保留；
  - 程序坞放在底部、左侧或右侧、开启自动隐藏、或者外接多台显示器都能正常用。
- **安静省电，图标位置随你选**：平时待在后台几乎感觉不到存在，可以隐藏顶部菜单栏图标，也可以按需显示在程序坞里。如果同时在用 [TopSwitch](https://github.com/Gotit-zhx/top-switch)，默认打开设置的快捷键（`⌃⌥⌘ .`）也特意和 TopSwitch（`⌃⌥⌘ ,`）错开了，互不冲突。
- **完全离线**：不联网、不收集任何数据、不记录键盘输入，代码全部开源（见 [安全与隐私说明](docs/SECURITY.md)）。

---

## 安装

### 方式一：Homebrew（推荐）

支持 Apple Silicon 和 Intel Mac，以后用 Homebrew 升级时会自动保留已授予的权限，不用重新授权：

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

> 说明：新版 Homebrew（7+）第一次安装第三方仓库软件时需要执行 `brew trust` 确认一下；如果提示没有这个命令，跳过这行直接装就行。后续升级用 `brew upgrade --cask dockflip`，彻底卸载用 `brew uninstall --cask --zap dockflip`。更多说明见 [Homebrew 指南](docs/HOMEBREW.md)。

### 方式二：下载 DMG 安装包

1. 前往 [Releases 页面](https://github.com/Gotit-zhx/dock-flip/releases) 下载最新的 `DockFlip-x.y.z.dmg`。
2. 双击打开，把 `DockFlip.app` 拖进 **Applications（应用程序）** 文件夹。
3. 因为这是个人开源软件，没有购买苹果的付费开发者公证，首次打开如果系统提示「已损坏」或「无法验证开发者」，打开终端执行一次下面的命令就可以正常启动：
   ```bash
   xattr -cr /Applications/DockFlip.app
   ```

<details>
<summary><strong>方式三：从源码编译（只需系统 Command Line Tools，不用装完整 Xcode）</strong></summary>

```bash
git clone https://github.com/Gotit-zhx/dock-flip.git
cd dock-flip
make install
```

</details>

---

## 快速上手

1. 在「应用程序」或聚焦搜索里打开 **DockFlip**。
2. 首次打开会弹出权限引导窗：点击 **「打开系统设置」**，在「辅助功能」列表里打开 **DockFlip** 的开关（也可以直接把引导窗左侧的图标拖进列表），授权后马上就能用，不用重启。
3. 点一下程序坞里当前正在用的应用图标试试看，再点一下就能还原。

### 常用操作

| 想做什么 | 怎么操作 |
| --- | --- |
| 隐藏 / 最小化当前应用 | 单击程序坞中该应用的图标 |
| 把刚收起的应用再调出来 | 再单击一次同一个图标 |
| 切换「隐藏」或「最小化」 | 点一下顶部状态栏里的 **DockFlip** 图标直接切换 |
| 打开设置（隐藏图标后也有效） | 按快捷键 **`⌃⌥⌘ .`**，或再次打开 **DockFlip** |

---

## 同系列应用

- **[TopSwitch](https://github.com/Gotit-zhx/top-switch)** — 在 macOS 顶部菜单栏滚一下滚轮，直接切桌面和切应用

---

## 更多文档

- [详细使用指南与常见问题](docs/GUIDE.md)
- [Homebrew 安装、升级与发版说明](docs/HOMEBREW.md)
- [更新日志](docs/CHANGELOG.md)
- [安全与隐私说明](docs/SECURITY.md)

---

## 开源协议

本项目采用 [MIT License](LICENSE) 开源。
