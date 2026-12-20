<p align="center">
  <img src="assets/app-icon.png" width="88" height="88" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  <strong>点按当前前台应用的 macOS 程序坞图标，隐藏、最小化或智能收起窗口；在调度中心右键即可关闭预览窗。</strong>
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=%E7%89%88%E6%9C%AC&color=0EA5E9&style=flat-square" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple Silicon & Intel">
  <a href="../LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT 开源协议"></a>
  <a href="https://gotit-zhx.github.io/dock-flip/zh/"><img src="https://img.shields.io/badge/%E5%AE%98%E7%BD%91-gotit--zhx.github.io-0284C7?style=flat-square" alt="DockFlip 中文官网"></a>
</p>

<p align="center">
  <a href="https://gotit-zhx.github.io/dock-flip/zh/"><strong>官方网站</strong></a> ·
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>下载最新版</strong></a> ·
  <a href="#功能亮点">功能亮点</a> ·
  <a href="#竞品对比">竞品对比</a> ·
  <a href="#安装与上手">安装与上手</a> ·
  <a href="GUIDE.md">使用指南</a> ·
  <a href="FAQ.md">常见问题</a> ·
  <a href="../README.md">English</a>
</p>

---

> **DockFlip 是什么？** DockFlip 是一款免费、MIT 开源的原生 Swift macOS 小工具（支持 **macOS 13+**，Apple Silicon 与 Intel 通用），将 Windows 任务栏「点击已激活图标最小化/还原」的顺手习惯带回原生 macOS 程序坞（Dock），并支持在**调度中心与应用程序窗口中右键关闭预览窗**。安装包仅 **2.8 MB**，**零第三方依赖**、**零联网**、**零数据统计**。

| 系统要求 | 安装包体积 | 外部依赖 | 日常右键耗时 | 隐私承诺 | 开源协议 |
| --- | --- | --- | --- | --- | --- |
| macOS 13+（Ventura – Tahoe）· Apple Silicon & Intel | 2.8 MB Universal DMG | 0（纯原生 Swift） | 约 23 µs 快速放行 | 零联网 · 零统计 | 免费 · MIT |

## 三种收起方式

macOS 默认点按前台应用的程序坞图标不会收起窗口。DockFlip 在不替换原生程序坞的前提下，提供三种收起方式：

- **隐藏应用（默认）**　隐藏当前应用的全部窗口，再点一下图标即可还原，程序坞右侧不增加缩略图。
- **最小化窗口**　一次收起当前桌面的全部窗口，或每次只收起最前面的一扇。
- **智能收起**　在「应用规则」中为指定应用启用。点按一次收起当前桌面的可见窗口，再点一次**只还原刚才收起的那一组**，不打扰手动最小化的窗口。

<p align="center">
  <img src="assets/demo-hide-zh.svg" width="264" alt="隐藏应用演示">
  <img src="assets/demo-minimize-zh.svg" width="264" alt="最小化窗口演示">
  <img src="assets/demo-smart-minimize-zh.svg" width="264" alt="智能收起与还原演示">
</p>

## 功能亮点

- **从预览右键关闭窗口**　在调度中心（Mission Control）或「应用程序窗口」（App Exposé）中右键点按窗口预览即可直接关闭（v1.3.4 核对窗口桌面归属防误关；日常桌面右键约 23 µs 零开销放行）。可在[点击行为](GUIDE.md#从预览右键关闭窗口)中单独开关。
- **按应用自定义规则**　为常用软件分别设置动作：比如「预览」用智能收起、「邮件」只收最前窗、「访达」保留系统原生点击。
- **尊重多桌面与多显示器**　最小化默认只作用于当前桌面，不误动其他空间或外接显示器上正在使用的窗口。
- **兼容鼠标按键映射**　同时在 HID 与登录会话两层接收左键点击，兼容鼠标工具转发并过滤重复事件。
- **不干扰原有程序坞手感**　右键菜单、长按、按住修饰键（`⌘ / ⌥ / ⌃ / ⇧`）点按、拖动图标排序与文件拖放全部照常可用。
- **轻量原生，持久签名，零联网运行**　零第三方 Swift 依赖，持久代码签名保留升级后的辅助功能权限，不联网、无统计、不记录键盘、不读剪贴板。

<p align="center">
  <a href="assets/app-rules.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/app-rules-dark.png">
      <img src="assets/app-rules.png" width="760" alt="DockFlip 应用规则设置界面">
    </picture>
  </a>
</p>

<p align="center">
  <sub>在「应用规则」中拖入应用或按 <code>⌘N</code> 即可单独配置行为 · <a href="GUIDE.md#为不同应用设置规则">了解应用规则与更多设置</a></sub>
</p>

## 竞品对比

正在寻找 Click2Minimize、Supercharge 或 uBar 的免费开源替代方案？

| 工具 | 价格与协议 | 点击 Dock 隐藏/最小化 | 智能收起与按应用规则 | 调度中心右键关窗 | 保留原生程序坞 |
| --- | --- | --- | --- | --- | --- |
| **DockFlip** | **免费 · MIT 开源** | **隐藏 / 最小化全部 / 前窗** | **完整内置（支持系统原生例外）** | **支持（日常约 23 µs 放行）** | **保留** |
| macOS 原生 | 系统自带 | 不支持（仅 `⌥`+点按隐藏） | 不支持 | 不支持 | 保留 |
| Click2Minimize | 付费（约 $9.99 闭源） | 支持 | 基础排除列表 | 不支持 | 保留 |
| Supercharge | 付费 / Setapp（闭源） | 隐藏或最小化 | 全局开关 | 不支持 | 保留 |
| DockDoor | 免费 · GPL-3.0 | 悬停预览弹窗操作 | 预览排除 | 仅在 Dock 悬停预览内 | 保留 |
| uBar | 付费（约 $39 闭源） | 支持（自建任务栏） | 任务栏规则 | 不支持 | 否（替换 Dock） |

> 查看更详尽的横向对比与场景选型建议：[DockFlip 竞品对比页](https://gotit-zhx.github.io/dock-flip/zh/compare/)。

## 安装与上手

支持 **macOS 13 及以上版本**，原生兼容 Apple Silicon 与 Intel Mac。

### 直接下载（推荐）

从 [**GitHub Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest) 下载最新的 `.dmg` 安装包，将 **DockFlip.app** 拖入「应用程序」文件夹后打开。

### Homebrew 安装

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

> 如本机 Homebrew 暂不支持 `brew trust`，可跳过第二行。升级、卸载与安装包 SHA-256 校验，请查看 [Homebrew 安装与校验](HOMEBREW.md)。

### 首次打开与授权

首次启动时，按欢迎窗口引导在系统设置中开启**辅助功能**权限（macOS 27 及以上为「设备控制和数据访问」），点击「开始使用」即可生效。详细步骤见 [首次使用引导](GUIDE.md#第一次使用)。

<details>
<summary>首次打开提示「无法验证开发者」？</summary>

DockFlip 是免费开源软件，使用项目自签名证书发布，未购买 Apple 付费公证。确认来自本仓库 [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)（建议顺手[核对 SHA-256](HOMEBREW.md#安装包校验)）后，可参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)在「系统设置 → 隐私与安全性」中允许打开。

</details>

> **隐私说明**：DockFlip 通过辅助功能识别程序坞点按、收放窗口和处理预览上的右键关闭操作。DockFlip 完全在本地运行，不联网、不收集任何使用数据。详见 [安全与隐私](SECURITY.md)。

## 同系列小工具

**DockFlip** 管屏幕底部的程序坞，同系列的 [**TopSwitch**](https://github.com/Gotit-zhx/top-switch)（[中文官网](https://gotit-zhx.github.io/top-switch/zh/)）管屏幕顶部的菜单栏——把指针移到菜单栏任意位置直接滚动，即可切换桌面或原生 `⌘Tab` 应用。两款工具彼此独立，可按需单独安装，也可搭配使用。

<p align="center">
  <a href="https://gotit-zhx.github.io/top-switch/zh/">
    <img src="assets/series-companion-zh.svg" width="760" alt="TopSwitch 与 DockFlip 上下边缘搭档动画演示">
  </a>
</p>

## 文档与反馈

| 文档 | 说明 |
| --- | --- |
| [中文官网](https://gotit-zhx.github.io/dock-flip/zh/) · [竞品对比](https://gotit-zhx.github.io/dock-flip/zh/compare/) · [在线 FAQ](https://gotit-zhx.github.io/dock-flip/zh/faq/) | 官方产品介绍、完整功能对比、[更新日志](https://gotit-zhx.github.io/dock-flip/zh/changelog/)（[Atom 订阅](https://gotit-zhx.github.io/dock-flip/feed.xml)）与常见问题 |
| [热门场景指南](https://gotit-zhx.github.io/dock-flip/zh/guides/windows-taskbar-minimize-on-mac/) | [像 Windows 任务栏一样点击程序坞最小化](https://gotit-zhx.github.io/dock-flip/zh/guides/windows-taskbar-minimize-on-mac/) · [调度中心右键关闭窗口](https://gotit-zhx.github.io/dock-flip/zh/guides/mission-control-right-click-close/) |
| [使用指南](GUIDE.md) · [English Guide](GUIDE_EN.md) | 首次授权、菜单栏操作、收起模式、应用规则与快捷键设置 |
| [常见问题](FAQ.md) · [English FAQ](FAQ_EN.md) | 点按无响应排查、全屏窗口说明、多桌面与升级常见问题 |
| [Homebrew 与校验](HOMEBREW.md) | 使用 Homebrew 安装、升级、卸载与校验安装包完整性 |
| [安全与隐私](SECURITY.md) | 权限用途、输入事件使用范围、本地数据与漏洞报告入口 |
| [更新日志](CHANGELOG.md) | 历次版本的新增功能、修复记录与性能优化 |
| [AI 索引 (`llms.txt`)](../llms.txt) · [完整知识文档 (`llms-full.txt`)](../llms-full.txt) | 面向 AI 助手与搜索代理的规范化项目参考文档 |
| [问题与建议](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) | 提问咨询、提出功能想法或反馈异常（也可在「设置 → 关于」直达） |
| [参与贡献](CONTRIBUTING.md) | 本地编译、测试与代码提交说明（面向开发者） |

---

<p align="center">
  <sub><a href="https://gotit-zhx.github.io/dock-flip/zh/">官方网站</a> · <a href="README.md">完整文档目录</a> · <a href="../README.md">English</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="../LICENSE">MIT 协议</a></sub>
</p>
