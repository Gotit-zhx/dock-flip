<p align="center">
  <img src="docs/assets/app-icon.png" width="88" height="88" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  点按程序坞图标，收起或还原前台应用的窗口。
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=%E7%89%88%E6%9C%AC&color=0EA5E9&style=flat-square" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B%20%C2%B7%20Universal-475569?style=flat-square" alt="macOS 13+ Apple Silicon & Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A?style=flat-square" alt="MIT 开源协议"></a>
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>下载最新版</strong></a> ·
  <a href="#功能亮点">功能亮点</a> ·
  <a href="#安装与上手">安装与上手</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/FAQ.md">常见问题</a> ·
  <a href="docs/README_EN.md">English</a>
</p>

---

## 三种收起方式

macOS 默认点按前台应用的程序坞图标不会收起窗口。DockFlip 把这个习惯带回 Mac，并提供三种收起方式：

- **隐藏应用（默认）**　隐藏当前应用的全部窗口，再点一下图标即可还原，程序坞不增加缩略图。
- **最小化窗口**　一次收起全部窗口，或每次只收起最前面的一扇。
- **智能收起**　在「应用规则」中为指定应用启用。点按一次收起当前桌面的可见窗口，再点一次只还原这一组。

<p align="center">
  <img src="docs/assets/demo-hide-zh.svg" width="264" alt="隐藏应用">
  <img src="docs/assets/demo-minimize-zh.svg" width="264" alt="最小化窗口">
  <img src="docs/assets/demo-smart-minimize-zh.svg" width="264" alt="智能收起与还原">
</p>

## 功能亮点

- **按应用自定义规则**　为常用软件分别设置动作：比如「预览」用智能收起、「邮件」只收最前窗、「访达」保留系统原生点击。
- **从预览关闭窗口**　在调度中心或「应用程序窗口」中右键点按窗口预览即可关闭。可在[点击行为](docs/GUIDE.md#从预览右键关闭窗口)中单独开关。
- **尊重多桌面与多显示器**　最小化默认只作用于当前桌面，不误动其他空间正在使用的窗口。
- **兼容鼠标按键映射**　能接收鼠标工具转发的左键点按，并识别同一次点按的重复事件。
- **不干扰原有程序坞手感**　右键菜单、长按、按住修饰键点按、拖动图标排序与文件拖放全部照常可用。
- **轻量原生，零联网运行**　无后台广告、无数据统计，不记录键盘输入，也不读取剪贴板。

<p align="center">
  <a href="docs/assets/app-rules.png">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/assets/app-rules-dark.png">
      <img src="docs/assets/app-rules.png" width="760" alt="DockFlip 应用规则设置界面">
    </picture>
  </a>
</p>

<p align="center">
  <sub>在「应用规则」中拖入应用或按 <code>⌘N</code> 即可单独配置行为 · <a href="docs/GUIDE.md#为不同应用设置规则">了解应用规则与更多设置</a></sub>
</p>

## 安装与上手

支持 **macOS 13 及以上版本**，原生兼容 Apple Silicon 与 Intel Mac。

### 直接下载（推荐）

从 [**GitHub Releases**](https://github.com/Gotit-zhx/dock-flip/releases/latest) 下载最新的 `.dmg` 安装包，将 **DockFlip** 拖入「应用程序」文件夹后打开。

### Homebrew 安装

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

> 升级、卸载与安装包 SHA-256 校验，请查看 [Homebrew 安装与校验](docs/HOMEBREW.md)。

### 首次打开与授权

首次启动时，按欢迎窗口引导在系统设置中开启**辅助功能**权限，点击「开始使用」即可生效。详细步骤见 [首次使用引导](docs/GUIDE.md#第一次使用)。

<details>
<summary>首次打开提示「无法验证开发者」？</summary>

DockFlip 是免费开源软件，使用项目自签名证书发布，未购买 Apple 付费公证。确认来自本仓库 [Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest)（建议顺手[核对 SHA-256](docs/HOMEBREW.md#安装包校验)）后，可参考 [Apple 官方说明](https://support.apple.com/zh-cn/102445)在「系统设置 → 隐私与安全性」中允许打开。

</details>

> **隐私说明**：DockFlip 通过辅助功能识别程序坞点按、收放窗口和处理预览上的右键关闭操作。DockFlip 完全在本地运行，不联网、不收集任何使用数据。详见 [安全与隐私](docs/SECURITY.md)。

## 同系列小工具

**DockFlip** 管屏幕底部的程序坞，同系列的 [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) 管屏幕顶部的菜单栏——把指针移到菜单栏直接滚动，即可切换桌面或应用。两款工具彼此独立，可按需单独安装，也可搭配使用。

<p align="center">
  <a href="https://github.com/Gotit-zhx/top-switch">
    <img src="docs/assets/series-companion-zh.svg" width="760" alt="TopSwitch 与 DockFlip 上下边缘搭档动画演示">
  </a>
</p>

## 文档与反馈

| 文档 | 说明 |
| --- | --- |
| [使用指南](docs/GUIDE.md) | 首次授权、菜单栏操作、收起模式、应用规则与快捷键设置 |
| [常见问题](docs/FAQ.md) | 点按无响应排查、全屏窗口说明、多桌面与升级常见问题 |
| [Homebrew 与校验](docs/HOMEBREW.md) | 使用 Homebrew 安装、升级、卸载与校验安装包完整性 |
| [安全与隐私](docs/SECURITY.md) | 权限用途、输入事件使用范围、本地数据与漏洞报告入口 |
| [更新日志](docs/CHANGELOG.md) | 查看设置窗口高度修复、性能优化与历次版本变化 |
| [问题与建议](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) | 提问咨询、提出功能想法或反馈异常（也可在「设置 → 关于」直达） |
| [参与贡献](docs/CONTRIBUTING.md) | 本地编译、测试与代码提交说明（面向开发者） |

---

<p align="center">
  <sub><a href="docs/README.md">完整文档目录</a> · <a href="docs/README_EN.md">English</a> · <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> · <a href="LICENSE">MIT 协议</a></sub>
</p>
