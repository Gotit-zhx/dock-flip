<p align="center">
  <img src="../assets/app-icon.png" width="84" height="84" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  点按前台应用的程序坞图标，隐藏应用、最小化或切换窗口。在调度中心右键点按预览即可关窗。
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=%E7%89%88%E6%9C%AC&color=0EA5E9&style=flat-square" alt="最新版本"></a>
  <a href="https://github.com/Gotit-zhx/dock-flip/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/Gotit-zhx/dock-flip/ci.yml?branch=main&label=CI&style=flat-square" alt="CI 状态"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple Silicon & Intel">
  <a href="../../LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT 开源协议"></a>
</p>

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/zh/"><strong>官方网站</strong></a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>下载最新版</strong></a> ·
  <a href="https://gotit-zhx.github.io/dock-flip/zh/compare/">竞品对比</a> ·
  <a href="GUIDE.md">使用指南</a> ·
  <a href="FAQ.md">常见问题</a> ·
  <a href="../../README.md">English</a>
</p>

---

DockFlip（**Gotit-zhx** 出品，`Gotit-zhx/dock-flip`）是一款免费、开源的原生 Swift 小工具（支持 **macOS 13+**，Apple Silicon 与 Intel 通用），在不替换原生程序坞的前提下，为 macOS 补上顺手的「再点一下图标收放窗口」体验。零第三方依赖、完全离线运行。

<p align="center">
  <img src="../assets/demo-hide-zh.svg" width="264" alt="隐藏应用">
  <img src="../assets/demo-minimize-zh.svg" width="264" alt="最小化窗口">
  <img src="../assets/demo-smart-minimize-zh.svg" width="264" alt="智能收起与还原">
</p>

## 核心特性

- **循环切换** — 在当前桌面的可见窗口间轮流切换，跳过已最小化的窗口。只剩一个时，点按将它最小化，再点只还原它。
- **三种收起方式** — 默认**隐藏应用**（程序坞不堆积缩略图），也支持**最小化全部 / 前窗**，或按应用开启**智能收起**，再点只还原刚才收起的那一组窗口。
- **调度中心右键关窗** — 在调度中心或「应用程序窗口」中右键预览图即可关闭窗口，核对桌面归属防误关（日常桌面右键约 `23 µs` 无感放行）。
- **按应用规则与多桌面感知** — 为不同软件分别指定行为（如「访达」保留系统原生），默认仅作用于当前桌面，不误动其他空间或显示器。
- **不破坏原生手感** — 右键菜单、长按、修饰键点击、图标排序、拖放文件与外接鼠标改键全部照常可用。
- **轻量、私密、零联网** — 辅助功能仅用于识别程序坞点按与窗口操作；持久签名保留升级后的权限，无统计、无联网。

<p align="center">
  <a href="../assets/app-rules.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="../assets/app-rules-dark.png">
      <img src="../assets/app-rules.png" width="740" alt="DockFlip 应用规则设置界面">
    </picture>
  </a>
</p>

## 安装

支持 **macOS 13 及以上版本**（Apple Silicon 与 Intel 通用）。

**Homebrew**

```bash
brew install --cask gotit-zhx/tap/dockflip
```

**直接下载** — 从 [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) 获取最新 `.dmg`，将 **DockFlip.app** 拖入「应用程序」打开，并按引导开启**辅助功能**权限。

<details>
<summary>首次打开提示「无法验证开发者」？</summary>

DockFlip 是免费开源软件，采用项目自签名证书发布、未购买 Apple 付费公证。确认来自本仓库 [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)（建议顺手核对 `.sha256`）后，可参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)在「系统设置 → 隐私与安全性」中允许打开。

</details>

## 同系列搭档

**DockFlip** 管屏幕底部的程序坞，同系列的 [**TopSwitch**](https://github.com/Gotit-zhx/top-switch)（[中文官网](https://gotit-zhx.github.io/top-switch/zh/)）管屏幕顶部的菜单栏——移到顶栏直接滚动，即可切换桌面与原生 `⌘Tab` 应用。两者独立运行，按需搭配。

<p align="center">
  <a href="https://gotit-zhx.github.io/top-switch/zh/">
    <img src="../assets/series-companion-zh.svg" width="740" alt="TopSwitch 与 DockFlip 上下边缘搭档">
  </a>
</p>

---

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/zh/">官方网站</a> ·
  <a href="https://gotit-zhx.github.io/dock-flip/zh/compare/">竞品对比</a> ·
  <a href="GUIDE.md">使用指南</a> ·
  <a href="FAQ.md">常见问题</a> ·
  <a href="HOMEBREW.md">Homebrew 与校验</a> ·
  <a href="SECURITY.md">安全与隐私</a> ·
  <a href="../CHANGELOG.md">更新日志</a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/issues/new/choose">反馈</a>
</p>

<p align="center">
  <sub><a href="../../README.md">English</a> · <a href="../README.md">文档目录</a> · <a href="../CONTRIBUTING.md">参与贡献</a> · <a href="../../llms.txt">llms.txt</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="../../LICENSE">MIT</a></sub>
</p>
