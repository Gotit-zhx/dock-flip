<p align="center">
  <img src="docs/assets/app-icon.png" width="104" height="104" alt="DockFlip 应用图标">
</p>

<h1 align="center">DockFlip</h1>

<p align="center">
  <strong>再点一下程序坞图标，就能把当前应用收起来。</strong><br>
  给 macOS 补上那个顺手的窗口收放习惯——再点一下收起，再点一下回来。
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><img src="https://img.shields.io/github/v/release/Gotit-zhx/dock-flip?label=%E6%9C%80%E6%96%B0%E7%89%88&color=0EA5E9&style=flat-square" alt="最新版本"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-334155?style=flat-square" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-334155?style=flat-square" alt="支持 Apple Silicon 与 Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/%E5%85%8D%E8%B4%B9%E5%BC%80%E6%BA%90-MIT-16A34A?style=flat-square" alt="MIT 开源协议"></a>
  <img src="https://img.shields.io/badge/%E7%BA%AF%E5%8E%9F%E7%94%9F%20Swift-%E9%9B%B6%E7%AC%AC%E4%B8%89%E6%96%B9%E4%BE%9D%E8%B5%96-0284C7?style=flat-square" alt="纯原生 Swift 零第三方依赖">
  <img src="https://img.shields.io/badge/%E7%BA%AF%E6%9C%AC%E5%9C%B0%E8%BF%90%E8%A1%8C-%E9%9B%B6%E8%81%94%E7%BD%91-0F766E?style=flat-square" alt="纯本地运行">
</p>

<p align="center">
  <a href="https://github.com/Gotit-zhx/dock-flip/releases/latest"><strong>直接下载安装包</strong></a> ·
  <a href="#看看效果">看看效果</a> ·
  <a href="#怎么安装">怎么安装</a> ·
  <a href="#第一次打开怎么用">第一次上手</a> ·
  <a href="docs/GUIDE.md">详细指南</a> ·
  <a href="#同系列小工具">同系列搭档</a> ·
  <a href="docs/README_EN.md">English</a>
</p>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/overview-zh-Hans-dark.jpg">
  <img src="docs/assets/overview-zh-Hans-light.jpg" alt="DockFlip 设置窗口与菜单栏卡片" width="100%">
</picture>

<br>

---

## 为什么会需要它？

用过 Windows 的人换到 Mac 后，大概都干过同一件事：鼠标往程序坞图标上再点一下，以为能把眼前的窗口收下去，结果屏幕纹丝不动。

平时看网页、查资料，临时想把浏览器藏起来看一眼底下的文档，要么抬手按 `⌘H`，要么费劲去点左上角那颗小小的黄色按钮。**DockFlip** 把这件事变回一次顺手的点击——当前正在用的应用，再点一下它的程序坞图标就收起，再点一下就回来。

它只安静地待在顶部菜单栏里，不弹广告、不联网，也不会改动系统原本的右键菜单、长按或拖拽图标排序。

---

## 看看效果

你可以按自己的习惯选「隐藏整个应用」或「最小化窗口」，平时在菜单栏卡片里就能随时切换。

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/assets/demo-hide-zh.svg" alt="隐藏应用演示" width="100%">
      <br>
      <strong>隐藏应用（默认）</strong><br>
      <sub>干脆利落地把整个应用藏到后台，程序坞右侧不会多出一排缩略图。再点一次立刻回来。</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/assets/demo-minimize-zh.svg" alt="最小化窗口演示" width="100%">
      <br>
      <strong>最小化窗口</strong><br>
      <sub>像点左上角黄色按钮一样，把窗口收进程序坞。支持一次全收，也可以每次只收最前面那一扇。</sub>
    </td>
  </tr>
</table>

### 每个应用，可以按不同习惯来

不是所有软件都适合同一种收法。你可以在目标应用打开时，点一下顶部菜单栏里的 DockFlip 图标，直接给它单独挑一条规则：

| 规则 | 适合什么场景 | 点按图标后会怎样 |
| --- | --- | --- |
| **隐藏应用** | 浏览器、聊天软件、微信等 | 把这个应用的所有窗口一起藏起来，程序坞清清爽爽 |
| **最小化全部 / 前窗** | 备忘录、计算器、多文档对比 | 收起当前桌面的窗口，或一次只收掉最上面那一份，露出后面那一份 |
| **智能收起** | 预览（PDF）、访达、经常开很多窗的软件 | 只收起当前还摊在桌上的窗口；再点一下时，**只还原上次由它收起的那一批** |
| **系统原生** | 访达等希望保持原样的应用 | 完全交给 macOS 自己处理，DockFlip 不插手 |

<p align="center">
  <img src="docs/assets/demo-smart-minimize-zh.svg" alt="智能收起演示：只还原上次收起的文档，不打扰手动最小化的窗口" width="68%">
  <br>
  <sub><strong>什么是「智能收起」？</strong>比如你用「预览」开了好几份 PDF，其中一份是之前特意手动最小化的。用智能收起时，再点图标只会把刚刚一起收下去的那几份带回来，不会把早就收起来的旧文档也一股脑全弹出来。</sub>
</p>

> [!TIP]
> 右键点图标、按住 `⌘ / ⌥ / ⌃ / ⇧` 点图标、长按呼出菜单，或者拖拽图标排序，全都照常交给 macOS，不会打乱你原本的使用习惯。在「应用规则」页也可以直接把 `.app` 图标拖入列表添加规则。多桌面和多显示器的具体行为，可以看 [使用指南](docs/GUIDE.md#多桌面和多显示器)。

### 轻量设计与性能防线

DockFlip 从底层按常驻系统小工具的标准打造，不引入任何第三方库，追求无感运行：

- **纳秒级热路径零堆分配**：99%+ 非程序坞区域的常规点击在独立高优先级 EventTap 线程内纯内存 `os_unfair_lock` 预过滤放行（`-O` 实测约 **6 ns/op**，自动化单测机械断言核心路径 **0 次堆内存分配**）。
- **按需监听、空闲零唤醒**：拖动追踪 Tap 平时完全关闭（0 Mach IPC 唤醒），仅在按下当前前台应用图标的短暂瞬间启用，并内置 60 秒自动重启防自锁熔断。
- **关闭即释放显存**：菜单栏弹窗采用纯 AppKit 绘制（不拉起 SwiftUI 运行时），欢迎页与设置窗口关闭后立即销毁图层与视图树，后台常驻零额外 GPU 占用。

---

## 怎么安装

支持 **macOS 13 及以上版本**，Apple Silicon（M 系列芯片）和 Intel Mac 都能直接用。

### 方式一：直接下载安装包（推荐大多数用户）

1. 打开 [**最新发布页**](https://github.com/Gotit-zhx/dock-flip/releases/latest)，下载后缀为 `.dmg` 的安装包（例如 `DockFlip-x.y.z.dmg`）。
2. 双击打开 `.dmg`，把里面的 **DockFlip** 拖进「应用程序」文件夹。
3. 从「应用程序」或聚焦搜索里打开它就可以。

<details>
<summary><strong>第一次打开如果提示「无法验证开发者」怎么办？</strong></summary>

因为这是个人维护的免费开源小工具，没有购买 Apple 的付费公证服务，第一次打开时 macOS 可能会弹出安全提醒。

- 只要你是从本项目的 [GitHub Releases](https://github.com/Gotit-zhx/dock-flip/releases/latest) 下载的，打开前可以顺手[核对一下 SHA-256 校验值](docs/HOMEBREW.md#安装包校验)。
- 确认来源无误后，可以按照 [Apple 官方说明](https://support.apple.com/zh-cn/102445)，在「系统设置 → 隐私与安全性」底部点「仍要打开」即可，只需要操作这一次。
- 如果系统明确提示「文件已损坏」或「有危害」，请不要强行打开，直接删掉并重新核对下载来源。

</details>

### 方式二：用 Homebrew 安装（如果你平时习惯用命令行）

> 建议先看一眼 [Cask 配置文件](Casks/dockflip.rb) 确认来源。如果本机 Homebrew 版本较旧、没有 `brew trust` 命令，跳过第二行即可。

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust --cask gotit-zhx/dock-flip/dockflip
brew install --cask dockflip
```

需要升级或卸载时，可以参考 [Homebrew 安装与升级说明](docs/HOMEBREW.md)。

---

## 第一次打开怎么用

打开 DockFlip 后，一分钟就能配好：

1. **先了解，再授权也行**
   首次启动会展示带原生矢量动效的欢迎引导页，你完全可以先点「无需授权，先设置点击行为」逛一逛设置界面。
2. **伴随式开启「辅助功能」权限**
   点引导窗里的「打开系统设置」，欢迎窗会自动收拢并贴靠在「系统设置」窗口一侧（不遮挡列表），找到 **DockFlip** 把开关打开即可；授权瞬间即刻生效并弹出完成反馈。
   - **macOS 27 及以上**：在「隐私与安全 → 设备控制和数据访问」里开启。
   - **较早版本 macOS**：在「隐私与安全性 → 辅助功能」里开启。
   - 如果列表里没看到 DockFlip，直接把引导窗里的蓝色图标拖进列表，或者点列表底部的 `+` 手动选一下就行。
3. **随手点一下试试看**
   顶部菜单栏出现小图标、卡片显示「运行中」之后，打开任意一扇普通窗口，再点一下它在程序坞里的图标——它就会乖乖收起来，再点一下又会回来。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/onboarding-sheet-dark.png">
    <img src="docs/assets/onboarding-sheet.png" alt="DockFlip 欢迎与辅助功能权限引导窗" width="440">
  </picture>
</p>

<details>
<summary>常用小技巧与隐藏诊断入口</summary>

- **随时改规则**：点菜单栏图标可以直接暂停、切换隐藏/最小化，或给当前前台应用单独设规则；右键菜单栏图标操作更快；设置页的「应用规则」也支持直接拖入 `.app`。
- **按住 `⌥ Option` 点菜单栏图标**：打开诊断快捷菜单，可一键复制多屏程序坞区域与监听状态摘要，方便排查或反馈问题。
- **快捷键打开设置**：在任何应用里按 `⌃⌥⌘.`（最后一个键是英文句号）就能呼出设置窗口。如果你把菜单栏图标隐藏了，也可以从「应用程序」或聚焦搜索再点一次 DockFlip 来打开设置。
- **不想在程序坞多出缩略图？**：如果喜欢「最小化窗口」模式又嫌程序坞变长，可以在「系统设置 → 桌面与程序坞」里打开「将窗口最小化到应用程序图标」。

</details>

---

## 大家常问的问题

<details>
<summary><strong>为什么要开「辅助功能」权限？安全吗？会联网吗？</strong></summary>

macOS 规定，软件要想知道「你在程序坞点了哪个图标」以及「帮别的软件收起/展开窗口」，就必须经过系统辅助功能授权。

DockFlip **完全在你的电脑本地运行**：
- 不联网、不弹广告、没有使用统计，也不上报崩溃日志；
- 不记录你平时敲的键盘内容，不读取剪贴板，也不会截屏；
- 代码全部开源，完整的数据与权限说明见 [安全与隐私](docs/SECURITY.md)。

</details>

<details>
<summary><strong>点程序坞图标的时候，会不会影响长按、右键或拖放？</strong></summary>

不会。右键点按、按住 `⌘ / ⌥ / ⌃ / ⇧` 点按、长按出菜单、拖拽调整图标顺序，或者把文件拖到应用图标上打开，DockFlip 都会原样放行给系统。

</details>

<details>
<summary><strong>为什么全屏窗口有时候点了没反应？</strong></summary>

macOS 的原生全屏窗口本身不能像普通窗口那样最小化。为了不误伤你在其他桌面的窗口，最小化模式下遇到原生全屏窗口时会保持原状；如果你希望连全屏应用也一起收走，可以在菜单栏把该应用设为「隐藏应用」。

</details>

<details>
<summary><strong>点了图标没反应，怎么快速排查？</strong></summary>

点一下菜单栏里的 DockFlip 图标看状态：
- 显示**需要授权** → 点「去授权」，在系统设置里把开关打开（升级版本后偶尔需要重新确认一次）。
- 显示**已暂停** → 把卡片右上角总开关打开。
- 显示**运行中**但没收起 → 确认点的是**当前最前面**的应用图标，且没有给它设为「系统原生」。

更多排查细节与进阶用法，都在 [完整使用指南与常见问题](docs/GUIDE.md) 里。

</details>

---

## 同系列小工具

DockFlip 和 [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) 是同一系列的两款免费开源 macOS 小工具——**一个管屏幕底部，一个管屏幕顶部**。它们彼此完全独立，只装一个完全没问题；搭在一起用，刚好把屏幕上下两条平时用得很少的边缘都盘活，单手用鼠标时会顺手很多。

<p align="center">
  <img src="docs/assets/series-companion-zh.svg" alt="TopSwitch 与 DockFlip 屏幕上下边缘搭档示意" width="100%">
</p>

| 小工具 | 负责位置 | 顺手做什么 | 获取 |
| --- | --- | --- | --- |
| **DockFlip**（本仓库） | 屏幕底部 · 程序坞 | 再点一下前台应用的程序坞图标，藏起应用或收放窗口 | [下载最新版](https://github.com/Gotit-zhx/dock-flip/releases/latest) |
| [**TopSwitch**](https://github.com/Gotit-zhx/top-switch) | 屏幕顶部 · 菜单栏 | 指针移到菜单栏直接滚轮切桌面，按住 `⌥ Option` 滚动切应用 | [项目主页](https://github.com/Gotit-zhx/top-switch) · [下载](https://github.com/Gotit-zhx/top-switch/releases/latest) |

---

## 反馈与更多文档

用着不顺手、遇到奇怪的 Bug，或者有想加的功能，随时欢迎来聊。你既可以直接点下面的链接，也可以在软件里的 [**设置 → 关于**](docs/assets/about.png) 一键打开对应表单（表单在 GitHub 上公开可见，记得别留邮箱、真实姓名或私人路径）：

- [提问或咨询怎么设置](https://github.com/Gotit-zhx/dock-flip/issues/new?template=question.md)
- [提一个功能想法](https://github.com/Gotit-zhx/dock-flip/issues/new?template=feature_request.md)
- [报告遇到的问题](https://github.com/Gotit-zhx/dock-flip/issues/new?template=bug_report.md)
- [看看大家提过的问题](https://github.com/Gotit-zhx/dock-flip/issues)

<p align="center">
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/README.md">文档目录</a> ·
  <a href="docs/HOMEBREW.md">Homebrew 与升级</a> ·
  <a href="docs/SECURITY.md">安全与隐私</a> ·
  <a href="docs/CHANGELOG.md">更新日志</a> ·
  <a href="docs/CONTRIBUTING.md">参与贡献</a>
</p>

<p align="center">
  <sub>由 <a href="https://github.com/Gotit-zhx">@Gotit-zhx</a> 开发并开源 &nbsp;·&nbsp; <a href="LICENSE">MIT 协议</a></sub>
</p>
