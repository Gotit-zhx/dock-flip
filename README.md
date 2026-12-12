<p align="center">
  <img src="docs/assets/app-icon.png" width="96" height="96" alt="">
</p>
<h1 align="center">DockFlip</h1>
<p align="center">
  <strong>再点一下程序坞图标，收起当前应用。</strong><br>
  <sub>macOS 13+ &nbsp; · &nbsp; Apple Silicon &amp; Intel &nbsp; · &nbsp; <a href="LICENSE">MIT</a> &nbsp; · &nbsp; <a href="docs/README_EN.md">English</a></sub>
</p>
<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>下载最新版</strong></a> ·
  <a href="#安装">Homebrew</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="#帮助与反馈">反馈</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/overview-zh-Hans-dark.jpg">
  <img src="docs/assets/overview-zh-Hans-light.jpg" alt="DockFlip 的应用规则与菜单栏卡片" width="100%">
</picture>

## 为每个应用选择收起方式

默认隐藏整个应用，再点一次即可显示。也可以从菜单栏为当前应用单独设置规则。

| 应用规则 | 点按图标时 |
| --- | --- |
| 隐藏应用 | 隐藏浏览器的所有窗口，程序坞不多出缩略图 |
| 最小化前窗 | 收起最前面的文稿，露出后面那一份 |
| 智能收起 | 在「预览」中，只还原本桌面上次由 DockFlip 收起的文档 |
| 系统原生 | 把访达的点按操作交给 macOS |

右键、按住修饰键点按和拖放仍由系统处理。[查看多桌面与全屏窗口的处理方式](docs/GUIDE.md#多桌面和多显示器)

<details>
<summary>查看点击演示</summary>

<p align="center">
  <img src="docs/assets/demo-hide.svg" width="48%" alt="隐藏应用">
  <img src="docs/assets/demo-minimize.svg" width="48%" alt="最小化窗口">
</p>
</details>

## 安装

**Homebrew**　核对 [Cask](Casks/dockflip.rb) 的来源后再授予信任。旧版 Homebrew 不支持 `brew trust` 时跳过第二行。

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

**手动安装**　从[最新发布页](https://github.com/Gotit-zhx/dock-flip/releases/latest)下载 DMG，把 `DockFlip.app` 拖入「应用程序」。安装包使用项目自签名证书，未经 Apple 公证。打开前请[核对 SHA-256](docs/HOMEBREW.md#安装包校验)。若提示文件损坏或有害，请停止打开并参考 [Apple 的说明](https://support.apple.com/zh-cn/102445)。

## 快速上手

1. 从「应用程序」打开 DockFlip。授权前可以先设置点击行为。
2. 点「打开系统设置」，按[引导](docs/assets/onboarding-sheet.png)开启辅助功能权限，用于识别程序坞点按和管理窗口。macOS 27 及以上版本在「设备控制和数据访问」中管理。
3. 打开一扇窗口，点按前台应用的程序坞图标试试。用 `⌃⌥⌘.` 打开设置，或点菜单栏图标切换隐藏和最小化。

## 帮助与反馈

[使用提问](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.md) · [功能建议](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.md) · [报告问题](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.md) · [查看已有问题](https://github.com/Gotit-zhx/dock-flip/issues)

在[「设置 → 关于」](docs/assets/about.png)也能打开这三份反馈表单。DockFlip 在本机处理输入，点按链接才会在浏览器中打开 GitHub。反馈公开可见，请移除个人信息。

[安装与升级](docs/HOMEBREW.md) · [安全与隐私](docs/SECURITY.md) · [更新日志](docs/CHANGELOG.md) · [参与贡献](docs/CONTRIBUTING.md) · [原生界面](docs/NATIVE_UI.md) · [交互测试](docs/UX_TEST_PLAN.md)

---

**[TopSwitch](https://github.com/Gotit-zhx/top-switch)**　在菜单栏滚动切换桌面，按住 `⌥` 滚动切换应用。

<sub>开发者 <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> &nbsp;·&nbsp; <a href="LICENSE">MIT License</a></sub>
