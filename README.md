<p align="center">
  <img src="docs/assets/app-icon.png" width="88" height="88" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  点按程序坞图标，收起或还原窗口。
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>下载</strong></a> ·
  <a href="#安装与授权">安装与授权</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/README_EN.md">English</a>
</p>

## 三种收起方式

- **隐藏应用**　默认会隐藏当前应用的所有窗口，再点一下图标即可还原。
- **最小化窗口**　一次收起全部窗口，或只收起最前面的一个。
- **智能收起**　收起当前桌面的可见窗口，再点一下只还原这一组。

<p align="center">
  <img src="docs/assets/demo-hide-zh.svg" width="264" alt="隐藏应用">
  <img src="docs/assets/demo-minimize-zh.svg" width="264" alt="最小化窗口">
  <img src="docs/assets/demo-smart-minimize-zh.svg" width="264" alt="智能收起与还原">
</p>

## 为不同应用选择动作

在[应用规则](docs/GUIDE.md#给不同应用设置不同的行为)里为「预览」选择「智能收起」。对照两份 PDF 时，再点图标只会还原这两份。之前手动最小化的文档会留在程序坞。

<p align="center">
  <a href="docs/assets/app-rules.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-rules-dark.png">
      <img src="docs/assets/app-rules.png" width="760" alt="DockFlip 应用规则，访达保留系统行为，预览使用智能收起，邮件只最小化前窗">
    </picture>
  </a>
</p>

## 安装与授权

支持 macOS 13 及以上版本，兼容 Apple Silicon 和 Intel Mac。

1. 下载并打开 [DMG 安装包](https://github.com/Gotit-zhx/dock-flip/releases/latest)，将 **DockFlip** 拖入「应用程序」，或使用 [Homebrew](docs/HOMEBREW.md#安装) 安装。
2. 首次打开时，按提示在系统设置中[授予辅助功能权限](docs/GUIDE.md#第一次使用)，然后点「开始使用」。
