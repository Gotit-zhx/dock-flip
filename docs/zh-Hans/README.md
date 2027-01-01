<p align="center">
  <img src="../assets/app-icon.png" width="84" height="84" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  点按前台应用的程序坞图标以隐藏、最小化或循环切换窗口；在调度中心右键窗口预览或顶部桌面缩略图即可直接关闭。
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

DockFlip（**Gotit-zhx** 开发，`Gotit-zhx/dock-flip`）是一款面向 **macOS 13+**（Apple Silicon 与 Intel 通用）的开源 Swift 工具。它在不替换原生程序坞的前提下，为当前前台应用的程序坞图标增加点按收放与切换功能；无第三方依赖，不发起网络请求，采用 MIT 协议开源。

<p align="center">
  <img src="../assets/demo-hide-zh.svg" width="264" alt="隐藏应用">
  <img src="../assets/demo-minimize-zh.svg" width="264" alt="最小化全部与前窗">
  <img src="../assets/demo-smart-minimize-zh.svg" width="264" alt="智能收起与还原">
</p>

## 功能

- **循环切换** — 在当前桌面的可见窗口间轮流切换，跳过已最小化的窗口。只剩一扇可见窗口时，点按将其最小化，再次点按只还原该窗口。
- **隐藏与最小化** — 可选**隐藏应用**（默认）、**最小化全部**、**最小化前窗**，或按应用开启**智能收起**，再次点按时只还原上次由 DockFlip 收起的那一组窗口。
- **调度中心右键关闭窗口与桌面** — 在调度中心或「应用程序窗口」中核对桌面归属与视觉前后顺序后右键关闭窗口，也可在调度中心顶部空间栏右键普通桌面缩略图直接关闭该桌面（双独立开关，日常桌面右键约 `23 µs` 直接放行）。
- **按应用规则与多桌面** — 可为不同软件单独指定行为（例如为「访达」保留**系统原生**），默认仅作用于当前桌面。
- **保留程序坞原生操作** — 右键菜单、长按、修饰键点按、图标排序、文件拖放与标准鼠标按键映射均保持原样。
- **离线本地运行** — 辅助功能权限仅用于识别程序坞点按与窗口操作，不收集数据；采用持久签名证书以便升级后保留权限。

<p align="center">
  <a href="../assets/app-rules.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="../assets/app-rules-dark.png">
      <img src="../assets/app-rules.png" width="740" alt="DockFlip 应用规则设置界面">
    </picture>
  </a>
</p>

## 安装

支持 **macOS 13+**（Apple Silicon 与 Intel 通用）。

**Homebrew**

```bash
brew install --cask gotit-zhx/tap/dockflip
```

**直接下载** — 从 [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) 下载最新 `.dmg`，将 **DockFlip.app** 拖入「应用程序」，打开后按提示授予**辅助功能**权限。

<details>
<summary>首次打开提示「无法验证开发者」？</summary>

DockFlip 使用自签名证书发布，未经 Apple 公证。确认来自本仓库 [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)（可核对同版本 `.sha256` 文件）后，可参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)在「系统设置 → 隐私与安全性」中允许打开。

</details>

## 同系列应用

**DockFlip** 负责屏幕底部的程序坞。同系列独立工具 [**TopSwitch**](https://github.com/Gotit-zhx/top-switch)（[中文官网](https://gotit-zhx.github.io/top-switch/zh/)）负责顶部菜单栏，可在菜单栏任意位置滚动切换桌面或原生 `⌘Tab` 应用。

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
