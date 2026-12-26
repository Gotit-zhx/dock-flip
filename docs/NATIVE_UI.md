# DockFlip 原生界面与外观验收

[中文主页](zh-Hans/README.md) · [English](../README.md) · [使用指南](zh-Hans/GUIDE.md) · [贡献指南](CONTRIBUTING.md)

## 当前界面

| 权限引导 | 点击行为 | 关于 |
| --- | --- | --- |
| [![辅助功能权限引导](assets/onboarding-sheet.png)](assets/onboarding-sheet.png) | [![点击行为设置](assets/settings-window.png)](assets/settings-window.png) | [![关于 DockFlip](assets/about.png)](assets/about.png) |

- 未授权时只显示欢迎窗口。点「前往系统设置授权」或按回车后，可把指引卡里的 DockFlip 一行拖入权限列表，也可点列表下方的 `+` 添加。关闭指引卡只会收起卡片，未授权时关闭欢迎窗口或在该窗口按 `Esc` 会退出应用。
- 授权后按偏好显示菜单栏和程序坞图标，启用已配置的设置快捷键。撤销权限后停止监听、关闭设置窗口、隐藏图标并返回授权引导。
- 点按菜单栏图标打开系统标准菜单。可暂停或恢复、打开「设置…」（`⌘,`）或「退出 DockFlip」（`⌘Q`）。监听中断时还会提供「重新启动监听」。右键或按住 `Control` 点按打开快捷菜单。按住 `Option` 点按打开诊断菜单。
- 设置工具栏依次为「通用」「点击行为」「应用规则」「关于」。首次打开「点击行为」，之后记住上次查看的页面。切页时窗口按内容调整高度，手动调整过尺寸后，本次打开期间保留该尺寸。
- 「通用」集中提供启用开关、打开设置的快捷键和「恢复默认设置…」。「点击行为」可选「隐藏应用」「最小化全部」「最小化前窗」。在「关于」的「反馈」菜单中可打开 GitHub 表单。

在 macOS 图形会话中从仓库根目录运行 `make test-appearance`，可在 `build/appearance/` 对照当前中英文、浅深色和辅助功能显示偏好下的离屏渲染。另用 `make test-first-launch` 核对首次授权与重开流程，`make test-interactions` 核对菜单、快捷键和窗口操作。离屏截图不包含系统合成的菜单栏背景和窗口阴影。测试边界见[贡献指南](CONTRIBUTING.md)。

## 历史记录

以下截图、尺寸和测试数量对应当时的构建。当前操作请以[使用指南](GUIDE.md)为准。

## 1.1.2 补充核验 · Liquid Glass

1.1.1 的离屏画面验证了颜色和布局，但预览包的两个架构都把链接 SDK 记为 13.0。应用可能沿用旧版外观。1.1.2 构建时分别指定并校验最低系统与实际 SDK。解包检查 arm64 与 x86_64，均为最低 macOS 13.0、SDK 27.2。

菜单栏弹窗的内容改为透明根视图，由 NSPopover 提供系统背景，避免重复叠加材质。支持 Liquid Glass 的系统可对适用的标准组件自动选择材质，早期系统沿用原生外观。详见 Apple 的 [Liquid Glass 适配指南](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)。

已复查弹窗交互及主题继承。未修改系统 Liquid Glass 偏好，也未对桌面合成后的透明度、折射或系统图标变体做实机对比。以下为 1.1.1 的历史测试记录。

## 1.1.1 外观检查

2026 年 12 月 12 日 · 1.1.1 本地预览 · macOS 27.2.1，Apple Silicon

本轮主要改变设置导航、菜单栏操作和图标。用户原有规则、快捷键、菜单栏显隐和程序坞偏好沿用原来的存储方式。下列截图来自隔离的 AppKit 和 SwiftUI 窗口，使用示例应用和临时偏好。标题栏和部分开关呈非活动灰色。弹窗截图展示实际内容区，外侧箭头、阴影与桌面背景由 macOS 在显示时合成。

## 1. 设置窗口

| 改动前 | 预览版，默认隐藏应用 | 预览版，最小化窗口 |
| --- | --- | --- |
| ![原来的侧栏](qa/native/before-settings.png) | ![隐藏应用](qa/native/behavior-default-light.png) | ![最小化窗口](qa/native/behavior-minimize-light.png) |

| 之前的表现 | 合理的交互 | 修改与验证 |
| --- | --- | --- |
| 侧栏、选中行和状态徽章分别绘制，页面固定高度 | 始终显示当前面板，使用系统偏好设置工具栏，按内容调整窗口 | 已切换到 AppKit 的 preference 工具栏和 SwiftUI 分组表单，修复了内容滞后一页的问题。中英文各连续触发 20 次工具栏操作，每轮 5 次后复核标题、图标、选中项和实际控件，全部通过 |
| 使用「隐藏应用」时仍列出不能使用的最小化选项 | 只展示当前设置会用到的选项，同时照顾逐个应用的覆盖规则 | 已修改。默认内容区高 196 点，有最小化规则时为 406 点，切到最小化为 444 点。对应实测表单高 178、392 和 430.5 点，均无额外滚动 |
| 用户需要理解「隐藏菜单栏图标」的反向开关 | 开关开启意味着可见，隐藏前能知道如何回来 | [通用](qa/native/general-light.png)改为「在菜单栏中显示图标」。根据快捷键是否可用显示组合键或重新打开应用的提示 |
| 快捷键录制状态不易分辨 | 录制、取消、冲突都要有直接反馈 | [录制控件](qa/native/shortcuts-dark.png)使用原生按钮和语音标签，提供 Esc 提示。[注册失败](qa/native/en-shortcuts-long-dark.png)时保留原设置 |

其他场景包括[深色最小化](qa/native/behavior-minimize-dark.png)和[登录项待批准](qa/native/en-general-long-light.png)。

## 2. 菜单栏与弹窗

| 原弹窗 | 新版浅色 | 新版深色 |
| --- | --- | --- |
| ![旧弹窗](qa/native/before-menu.png) | ![浅色弹窗](qa/native/menu-light.png) | ![深色弹窗](qa/native/menu-dark.png) |

原弹窗的蓝色模式按钮和悬停行使用自定样式。现在用系统弹窗材质、开关、分段控件、弹出菜单和按钮，让 macOS 处理焦点、按下和选中反馈。按钮按下后拖出再松开会取消操作，⌘, 打开设置，⌘Q 退出。仅在有前台目标时显示应用规则。[长名称](qa/native/en-menu-long-light.png)保留首尾，悬停可看完整路径。

以前暂停和异常都会使图标变淡，容易误认为无法点按。现在四种状态都可以点按，弹窗提供文字和相应操作。以下两张是用实际模板图标排列的测试样张，从左到右为运行中、[已暂停](qa/native/menu-paused-dark.png)、需要授权和[未运行](qa/native/menu-retry-light.png)。

![浅色背景模板](qa/native/templates-light.png) ![深色背景模板](qa/native/templates-dark.png)

## 3. 应用图标、应用规则与权限

| 原应用图标 | 新应用图标 |
| --- | --- |
| <img src="qa/native/before-icon.png" width="128" alt="原应用图标"> | <img src="assets/app-icon.png" width="128" alt="窗口向程序坞收起"> |

1. 原图标在小尺寸下有多层箭头和多个小方块。新版保留蓝色窗口、单个向下箭头和程序坞横条。内置图像生成工具根据[设计提示词](qa/native/icon-prompt.txt)和原图生成[透明 PNG](../Resources/AppIcon.png)。经 ImageIO 和 iconutil 打包，反向解码验证 16、32、128、256、512 点各含 1× 和 2× 表示，最大 1024 像素。
2. [规则列表](qa/native/rules-light.png)使用应用实际图标。[五种操作](qa/native/actions-dark.png)使用系统符号和选中标记。[空状态](qa/native/rules-empty-dark.png)提供示例。[长名称和缺失应用](qa/native/en-rules-long-dark.png)保留路径、图标及文字提示。[搜索框](qa/native/search-light.png)改用 NSSearchField，支持直接输入、Esc 和[无结果时清空](qa/native/clear-dark.png)。
3. [权限引导](qa/native/permission-light.png)使用系统设置图标、原生默认按钮和可拖动的应用图标。[授权成功](qa/native/authorized-dark.png)提供视觉和辅助功能提示。授权、重试与权限撤回使用测试状态，未修改真实授权。

## 4. 主题与测试边界

| 系统蓝 | 紫色 | 石墨色 |
| --- | --- | --- |
| ![蓝色强调色](qa/native/permission-light.png) | ![紫色强调色](qa/native/permission-purple-light.png) | ![石墨色强调色](qa/native/permission-graphite-light.png) |

浅深色在同一离屏窗口内反复切换。紫色和石墨色使用测试进程的启动参数，未写入系统偏好。可以对照[深色紫色](qa/native/permission-purple-dark.png)和[深色石墨色](qa/native/permission-graphite-dark.png)。正式应用不覆盖系统外观和强调色。

| 测试 | 本轮结果 | 仍需实机确认 |
| --- | --- | --- |
| 外观渲染 | 三种强调色各 192 个画面，共 576 个。自动核对窗口外观、渲染明暗、工具栏和面板内容，抽查代表截图。数字包含同一视图在不同测试条件下的渲染 | 自动外观按日落定时切换、实际菜单栏壁纸、玻璃材质合成、不同缩放的外接屏 |
| 辅助功能 | 在 SwiftUI 测试视图中模拟增强对比度、减少透明度和减弱动态效果。窗口调整和弹窗动画读取系统的减弱动态效果设置。验证了控件辅助功能标签 | AppKit 在这台机器将增强对比度请求解析为普通 Aqua 或 Dark Aqua。仍需手动开启系统辅助功能并试听 VoiceOver |
| 规则界面 | 52 个画面，中英文、浅深色、85 条规则、筛选、清空、定位和选择器都通过 | 实际断开外置卷时的文件访问延迟 |
| 核心和交互 | 核心 631 项在 arm64 和 Rosetta x86_64 各通过一次。交互共 338 项通过，含 104 项事件、123 项窗口、87 项设置和 24 项生命周期及菜单检查 | 监听和系统服务用测试替身。本轮没有接管真实的程序坞、切换桌面或修改全局热键 |
| 构建 | Universal 包包含 arm64 和 x86_64。已检查资源、签名和归档解压后可执行文件一致性。命令行工具提示搜索路径缺失及部分 Swift 兼容库缺少 Intel 架构 | 尚未公证，未在 Intel 真机及 macOS 13 上启动新版完整应用 |

应用图标交付多分辨率 ICNS。当前仅安装 Command Line Tools，缺少 Xcode 的 actool 和 Icon Composer，尚未制作和验证独立的分层、深色或单色图标变体。菜单栏的模板着色独立于应用图标。

## 5. 复验

在 macOS 图形会话中，从项目根目录运行以下命令。完整截图保存在本机 build 目录，本报告只保留代表样张。

```bash
make test
make test-interactions
bash Tests/RulesUI/run.sh build/design/rules
make test-appearance
DOCKFLIP_TEST_ACCENT=purple bash Tests/Appearance/run.sh build/design/purple
DOCKFLIP_TEST_ACCENT=graphite bash Tests/Appearance/run.sh build/design/graphite
```

设置导航和窗口行为参照 Apple 的[设置规范](https://developer.apple.com/design/human-interface-guidelines/settings)及 [AppKit 偏好设置工具栏](https://developer.apple.com/documentation/appkit/nswindow/toolbarstyle-swift.enum/preference)。外观和图标参照 Apple 的[深色模式](https://developer.apple.com/design/human-interface-guidelines/dark-mode)和[应用图标规范](https://developer.apple.com/design/human-interface-guidelines/app-icons)。
