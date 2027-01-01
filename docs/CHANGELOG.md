# Changelog

## v1.3.8

- 新增调度中心顶部空间栏「右键关闭桌面」：在调度中心展开顶部空间栏后，右键点按普通桌面缩略图即可像点击悬停 `×` 按钮一样立即移除该桌面（`AXRemoveDesktop`），原有窗口由 macOS 自动移至剩余桌面；自动跳过仅剩的最后一个桌面、全屏应用空间及 `+` 添加按钮，并校正 macOS 26/27 `WindowManager` 空间栏坐标偏移以防误关。
- 在「设置 → 点击行为 → 调度中心与应用程序窗口」与菜单栏右键菜单中新增独立开关「右键关闭桌面」（默认开启），与「右键关闭窗口」互不干扰；同时修复 macOS 15 下「通用」设置页分组表单延迟加载与跨页签高度回调竞态问题。

- Adds **Right-Click to Close Desktops** in Mission Control: right-click any removable desktop thumbnail in the expanded top Spaces bar to close that desktop immediately via macOS’s native `AXRemoveDesktop` action—matching the hover `×` button while letting macOS move its windows to the remaining desktop. Automatically skips the last remaining desktop, full-screen app spaces, and the `+` button, and normalizes macOS 26/27 `WindowManager` center-origin AX offsets to prevent misclicks.
- Adds an independent **Right-Click to Close Desktops** toggle (enabled by default) under **Settings → Behavior → Mission Control & App Exposé** and in the menu bar right-click menu, alongside macOS 15 Settings grouped-form auto-sizing fixes.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.7

修复调度中心（Mission Control）同一应用有多个窗口叠放时，右键点按前景窗口可能误关闭后景窗口的问题。DockFlip 现在会穿透系统覆盖层核对 WindowServer 视觉前后顺序，在多窗预览重叠时准确关闭最前方的窗口，无重叠时保持零额外遍历快路径。

Fixes a Mission Control issue where right-clicking a front window in a multi-window app stack could close a window behind it. DockFlip now verifies overlapping preview hits against WindowServer’s visual front-to-back z-order beneath system overlays, closing the visually frontmost window while preserving the fast path for non-overlapping previews.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.6

- 新增「循环切换」模式：点按前台应用的程序坞图标即可在当前桌面的可见窗口间轮流切换（跳过手动最小化的窗口）；只剩一扇可见窗口时点按将其最小化，再次点按只还原这一扇。
- 支持在全局「点击行为」与按应用「应用规则」中选用「循环切换」，并让设置行宽随多语言控件长度自适应，同时补充窗口归属与快速连续点击的单元测试覆盖。

Adds a new **Cycle Windows** mode: clicking the active app’s Dock icon cycles through visible windows on the current desktop while skipping manually minimized windows; when only one visible window remains, clicking minimizes it and clicking again restores just that window. Available globally and per app in **App Rules**, with localized settings-row auto-sizing and expanded test coverage for window ownership and rapid clicks.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.5

- 拆分核心模块与界面模块，热路径状态统一迁移至 `OSAllocatedUnfairLock` 并启用全目标严格并发检查（`StrictConcurrency`），提升事件处理稳定性与并发安全。
- 重构设置窗口与首次权限引导窗口管理，采用基于 `PreferenceKey` 的分组表单内容高度自适应，完善高对比度、降低透明度、减弱动态效果及辅助功能标识支持。
- 统一本地化资源加载与测试依赖注入，全面迁移至 Swift Testing 并强化构建、签名与打包脚本校验。

Splits core and UI modules, unifies hot-path synchronization on `OSAllocatedUnfairLock` with `StrictConcurrency` enabled across all targets, refactors Settings and onboarding windows with `PreferenceKey`-driven grouped-form auto-sizing and improved accessibility/display-contrast support, and migrates tests to Swift Testing with hardened build and packaging verification.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.4

修复调度中心跨桌面拖动窗口后，右键点按当前桌面的预览可能误关已移走窗口的问题。DockFlip 现在会核对窗口所属的桌面。若多个预览重叠且无法确定点中了哪个窗口，DockFlip 会取消本次关闭。

Fixed a Mission Control issue where right-clicking a preview could close a window you had moved to another Space. DockFlip now checks which Space the window belongs to and skips the close request if it cannot tell which overlapping preview you clicked.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.3

- 修复设置窗口因隐藏页面的尺寸变化而丢失手动高度的问题。原页面重新显示后，窗口会继续随内容缩放。
- 菜单栏和设置页共用默认动作。切换最小化范围时，点按程序坞图标不会读到只更新了一半的设置。
- 缓存本地化资源和系统快捷键查询入口，统一辅助功能命中检测与重试逻辑。保留 `DockFlipCore` 旧版窗口关闭接口，标记旧的松手手势判定为弃用。

Settings preserves your chosen window height when a hidden page changes size and resumes resizing when the page returns. The menu bar and Settings share the default action, and Dock clicks always use a complete configuration. DockFlip also reuses localization resources and system shortcut lookups, consolidates Accessibility hit testing, and keeps the previous window-closing API available. The legacy mouse-up gesture check is deprecated.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.2

- 根治调度中心切换桌面（尤其是新桌面仅有一个窗口）后首次右键无法立刻关闭的问题：当 macOS 桌面切换尚未提交导致 `kAXWindowsAttribute` 返回空数组时，自动通过 `_AXUIElementCreateWithRemoteToken` 跨桌面直查目标窗口并触发 `AXCloseButton`，同时修复关闭失败误记冷却时间、补齐动画过渡帧子元素命中兜底与启动预热 `WindowManager` 句柄。
- 优化「设置 → 点击行为」中「右键关闭窗口」行视觉：更换为更协调的 `xmark.circle` 图标并移除行内小字说明（改为悬停提示），与其他开关保持统一。

Fixes the root cause of missed or delayed first right-clicks after switching Spaces in Mission Control (especially on single-window desktops): when macOS `kAXWindowsAttribute` still returns an empty list before Space activation commits, DockFlip now resolves the off-Space window directly via `_AXUIElementCreateWithRemoteToken`, avoids recording duplicate-click cooldown on failed attempts, falls back to direct thumbnail rect matching during transition frames, and pre-warms the WindowManager AX handle on startup. Also refines the Behavior toggle icon (`xmark.circle`) and removes inline subtext to match sibling rows.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.1

- 优化调度中心与应用程序窗口右键关闭的开关入口：在「设置 → 点击行为」中增加独立的「调度中心与应用程序窗口」分组与说明，并在菜单栏图标右键菜单中新增快捷勾选开关。
- 优化单窗口桌面关闭流畅度：改为在右键按下瞬间即刻异步触发原生关闭并成对吞掉抬起事件，同时移除热路径中多余的父链遍历、次宿主回退与 `CGWindowList` 扫描，将事件监听回调耗时降至亚毫秒级。
- 修复调度中心切换桌面后首次关闭窗口卡顿与偶发漏关：切换桌面后在后台并行预热新桌面各预览窗的 `AXCloseButton` 缓存，并在系统桌面过渡期内提供非阻塞短重试。

Improves the Mission Control / App Exposé right-click close toggle discoverability (dedicated Behavior section with subtitle plus a quick toggle in the menu bar right-click menu), switches closing to fire immediately on right-mouse-down while removing unnecessary EventTap-thread AX parent walks and window-list scans for smoother single-window closing, and pre-warms close buttons in parallel after switching Spaces with non-blocking transition retries so the first close on a new desktop is instant.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.3.0

- 新增「调度中心与应用程序窗口右键关闭窗口」功能：在调度中心（Mission Control）或应用程序窗口（App Exposé）中右键点按任意窗口预览即可直接关闭对应窗口，保持视图打开并平滑重排，支持多窗连续快速关闭。
- 日常桌面右键通过 SkyLight 顶层命中快速放行（约 23 µs，零 AX 开销）；命中预览窗时在按下阶段异步预取关闭按钮，抬起即刻触发关闭；支持拖出预览窗取消、排除空间栏与程序坞图标，并在「点击行为」设置中提供独立开关。

Adds right-click to close windows directly from Mission Control and App Exposé thumbnails. Normal desktop right-clicks pass through in ~23 µs without AX overhead; clicking a thumbnail prefetches its close button on mouse-down and triggers a native close on mouse-up while keeping Mission Control or App Exposé open and responsive. Includes drag-out cancellation, Spaces bar and Dock icon exclusion, and a toggle in Behavior settings.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.2.3

- 修复微信、Electron 等应用关闭窗口后仍保留离屏窗口时，在最小化模式下点击程序坞图标被吞掉、没有响应的问题。
- 修复抬起鼠标复核图标时因程序坞辅助功能短暂超时误吞点击的问题，并移除多余的窗口列表扫描。
- 移除跨桌面切换放行路径在抬起回调中的同步辅助功能阻塞，减少与程序坞自动隐藏之间的事件竞态。

Fixes missed Dock clicks for apps that keep closed windows off-screen (such as WeChat or Electron apps) in minimize mode, stops dropping clicks when Dock Accessibility briefly times out on mouse-up, and removes synchronous Dock AX blocking from cross-Space passthrough releases to avoid racing with Dock auto-hide.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.2.2

- 修复切换设置分页时过渡动画短暂保留旧表单，导致窗口高度测量与内容变化监听偶尔落回旧页面的问题。

Fixes a tab-transition race where the outgoing form could briefly remain first in the view hierarchy and delay automatic Settings window resizing.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.2.1

- 补接鼠标工具直接发到登录会话的左键点按，过滤重复事件，修复带来源标记的长按可能被再次拦截的问题。
- 设置窗口改为按当前页面真实内容高度自动缩放，切换分页或展开选项时保持顶部对齐，不再裁剪或留白。
- 统一「通用」「应用规则」和「关于」页面布局与交互，将应用规则迁移至原生分组表单，并与 TopSwitch 保持一致的快捷键录制体验。
- 移除应用规则行内与减号重复的「跟随默认」选项，以及快捷键行内重复的「恢复默认」入口。

DockFlip now handles left clicks forwarded directly to the login session, filters duplicate clicks and preserves long presses on events tagged by mouse utilities. The Settings window now resizes automatically to the rendered height of each tab, adopts a unified native layout with TopSwitch across General, App Rules and About, and removes redundant per-row reset and removal controls.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.2.0

- 初次启动只显示授权入口。打开系统设置后，可用旁边的引导卡添加 DockFlip。未授权时关闭窗口即退出。
- 菜单栏改用系统菜单。常用的暂停、设置和退出直接可选，右键可切换点击行为或管理应用规则。
- 整理设置工具栏与应用规则，快捷键移至通用设置。
- 修复迟到的松开事件干扰当前点击或拖动的问题。
- 拖动监听不可用时，交由程序坞处理点击，避免拖动图标时误收起窗口。
- 修复部分窗口响应较慢时，批量还原可能漏掉窗口或改变前后顺序的问题。

The first launch now guides you through granting access in System Settings. The native menu keeps pause, settings and quit within reach. Right-click for click behavior and app rules. Delayed mouse releases and slow window responses are handled more reliably.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.10

- 修复跨桌面或批量还原窗口时，应用响应较慢可能让下一次点击失效的问题。
- 统一鼠标和触控板在双击、轻点和长按临界时刻的判断。

Restoring windows across desktops no longer extends the click guard when an app responds slowly. Click and long-press timing is more consistent when switching between a mouse and a trackpad.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.9

- 修复部分 Mac 上用触控板轻点程序坞图标后，十几秒内再次点击没有响应的问题。
- 修复窗口刚还原时偶尔漏掉下一次点按的问题。原有的双击保护、拖动和长按操作保持不变。

Fixes a delay of up to 12.5 seconds between Dock taps on affected Macs. Restoring a window no longer restarts the double-click guard when the app responds late.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.8

- 修复窗口展开后，多次点按程序坞图标仍无法再次收起的问题。
- 展开期间的多次收起请求会合并为一次。切换应用、切换桌面或暂停 DockFlip 时，取消待处理的收起请求。

Fixes missed clicks after restoring windows. Repeated clicks during restoration now trigger a single minimize action. Switching apps or desktops, or pausing DockFlip, cancels the pending action.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.7

- 等待辅助功能授权时逐步降低检查频率。锁屏或睡眠时暂停监听，解锁后复用正常监听。
- 减少同时收起或还原多个窗口时的重复查询，保留原有的长按、拖动和连点行为。
- 修复监听启动超时后可能残留后台线程的问题。

DockFlip now checks less often while waiting for permission, reuses healthy listeners after wake and makes fewer window queries during animations.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.6

- 修复鼠标单击、触控板轻点或按压时，程序坞图标偶尔像被按住、进入拖动或没有响应的问题。
- 减少程序坞忙碌时的重复查询。长按菜单、拖动排序和修饰键操作仍由 macOS 处理。

Fixes missed clicks and stuck Dock icons when using a mouse or trackpad. Long presses, dragging and modifier clicks retain their native macOS behavior.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.5

- 窗口较多时，点按程序坞图标可更快完成窗口筛选。智能收起与还原减少了重复的桌面查询，操作前仍会重新核对窗口状态。
- 鼠标抬起或开始拖动后立即取消长按计时，减少无效唤醒。长按和拖动操作保持不变。

DockFlip now filters windows with less work and cancels pending long-press timers as soon as you release or drag. Click behavior, shortcuts and app rules are unchanged.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.4

- 从「设置 → 关于」、应用菜单或菜单栏图标的右键菜单进入「关于 DockFlip」。可查看开发者主页、项目源码，并在 GitHub 上提问、建议功能或报告问题。
- 精简中英文设置与权限引导。快捷键录制和异常提示按需显示，保留隐藏菜单栏图标后重新打开设置的方法。
- 应用规则为空时显示当前默认行为。最小化选项的补充说明可悬停查看。
- 更新中英文项目介绍、使用指南和安装说明，增加浅色与深色界面预览。

Open Settings → About to visit the developer’s profile, ask a question, suggest a feature or report a bug. Settings and permission prompts now show shorter, more relevant guidance.

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。升级前请退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.3

- 菜单栏卡片与 TopSwitch 采用相同的布局。上方显示状态和总开关，中间保留点击行为和应用规则，底部可用 `⌘,` 打开设置或用 `⌘Q` 退出。右键菜单优先显示需要处理的授权或重试操作。
- 设置窗口记住上次查看的页面。手动调整窗口大小后，切换页面会保留尺寸。每页底部都可以查看运行状态、管理启用状态和恢复默认设置。
- 首次使用可以先设置点击行为，再决定何时授权。按回车打开系统设置，按 Esc 稍后处理。暂缓授权或隐藏图标后，重新打开应用仍能进入设置。
- macOS 27 的引导会指向「设备控制和数据访问」。若在成功提示期间撤回权限，窗口会恢复授权说明。
- 改进中英文提示、快捷键录制和应用规则操作。保留现有规则及全局快捷键，默认使用 `⌃⌥⌘.`。

支持 macOS 13 及以上版本的 Apple Silicon 和 Intel Mac。请先退出旧版。Homebrew 用户可运行 `brew upgrade --cask dockflip`。安装包使用项目自签名证书，未经 Apple 公证。

## v1.1.2

### 按应用选择收起方式

- 在菜单栏为正在使用的应用选择行为，也可以到「设置 → 应用规则」按名称或路径搜索。未设置规则的应用继续使用全局偏好。
- 新增「智能收起」。再次点按时，只尝试还原本桌面上最近由 DockFlip 收起的一组窗口，保留手动最小化的窗口。

### 窗口与输入

- 批量操作期间再次检查窗口归属。切换桌面或移走窗口后，避免误操作其他桌面的窗口。多显示器还原时保留原来的前窗顺序。
- 切换应用后取消排队中的旧点击。松手时复核目标和修饰键，减少拖动、长按和快速连点时的误触。
- 支持 F16 至 F20 快捷键。修复异常偏好引起的启动崩溃，注册冲突时保留原快捷键。

### 原生界面与首次使用

- 新版设置窗口、菜单栏弹窗和图标跟随系统外观。弹窗由 macOS 绘制背景，在支持 Liquid Glass 的系统上使用原生材质。
- 菜单栏符号区分运行、暂停、需要授权和未运行。可在弹窗中重试监听。
- 修复首次授权窗口定位，以及关闭或隐藏引导后设置窗口意外弹出的问题。

### 安装与升级

支持 macOS 13 及以上、Apple Silicon 和 Intel。升级前先退出旧版，通过 Homebrew 安装的用户可执行 `brew upgrade --cask dockflip`。首次启动请在「系统设置 → 隐私与安全性 → 辅助功能」允许 DockFlip。安装包使用项目自签名证书，未经过 Apple 公证。

## v1.0.9

- 完善多桌面 5 级优先级调度（开启「仅操作当前桌面窗口」+「一键还原全部最小化窗口」）：当当前桌面无任何窗口且其他多个桌面均只有最小化窗口时，点击程序坞图标在系统切往最近最小化（MRU）桌面的同时，0ms 同步仅展开该 MRU 桌面的全部最小化窗口，不打扰其余桌面的最小化窗口与 Z 序；
- 新增按 `(pid, spaceID)` 维度记录最近最小化时间戳与跨桌面 MRU 归属选择（兼容用户手动最小化与系统 Dock LIFO 栈对齐），并在按下阶段预判其他桌面是否存在可见窗口——存在可见窗口时零干预放行由系统跳往 MRU 可见窗口所在桌面。

## v1.0.8

- 新增「仅操作当前桌面窗口」开关（设置 → 点击行为 → 最小化选项，默认开启）：解决多桌面（Spaces）同时打开同一应用窗口时，点击程序坞图标最小化或还原触发桌面来回乱跳的问题；
- 按当前活跃桌面（兼容多显示器各自活跃空间）精确过滤可见与最小化窗口，按 `(pid, spaceID)` 独立维护各桌面最小化前 Z 序，其他桌面存在窗口时禁止跨桌面 `⌥⌘M` 兜底与降级隐藏；
- 开启该开关时成对拦截程序坞点击以阻断 macOS 原生跨桌面 `auto-swoosh` 跳转，还原后仅聚焦当前桌面顶窗；保留拖动（> 14pt）与长按（> 0.45s）自动重放，且当当前桌面既无可见窗口也无最小化窗口时自动放行给系统切去有窗口的桌面。

## v1.0.7

- 修复多窗口最小化后再恢复时最前窗口错乱问题：发现多窗口时优先将当前焦点/主窗口置顶，最小化改为**从后向前**依次收起（同时兼容单窗原生还原，确保只拉起原最置顶窗口），按 PID 记录最小化前 Z 序并在一键还原时精确按原序展开，动画落定 380ms 后附带轻量防漂移兜底；
- 加固多窗口高频狂点稳定性：将批量还原纳入 300ms 动画冷却、为多窗批量 AX 操作增加动态总预算与连续 2 次超时熔断、超时不再误降级为隐藏（`⌘H`），并保留未完成还原时的窗口层级记录与子集最小化合并排序。

## v1.0.6

- 优化多窗口最小化与批量展开流畅度：在 `leftMouseDown` 按下阶段后台只读预取目标窗口句柄，抬起时 0ms 同帧直发取消最小化并移除多余的 `app.activate()` 同步 IPC，消除展开时“先弹 1 窗、顿一下再弹其余窗口”的两段式卡顿，同时降低最小化收起延迟；
- 加固高频连点稳定性：引入单次点击独立的 `PrefetchBox` 隔离预取所有权（避免双击误清已提交预取）、多窗最小化进入写入循环后原子收齐防半最小化割裂态，以及按下阶段在途互斥不再误吞紧随其后的批量还原请求。

## v1.0.5

- 新增「一键还原全部最小化窗口」开关（设置 → 点击行为 → 最小化选项，默认开启）：在最小化模式下再次点击全部最小化应用的 Dock 图标时，批量还原该应用所有最小化窗口（兼容中途切换到其他应用后的后台还原），解决 macOS 原生仅还原单个窗口的问题；
- 批量还原按从后向前顺序展开以保持原窗口层级，完整保留图标拖动（> 14pt）与长按取消保护及 250ms 防误触保护窗；关闭开关或在「隐藏应用」模式下保持零额外开销的原有路径。

## v1.0.4

- 统一最小化体验：强化窗口发现与 Electron/Chromium 冷启动容错，并新增菜单栏「窗口 → 最小化（`⌘M` / `⌥⌘M`）」兜底，大幅减少常规窗口被误降级为无动画隐藏的情况；
- 优化快速连点体验（参照 Windows 任务栏连续翻转并保留 macOS 原生体验）：移除一刀切的 `clickCount > 1` 拦截，改用单应用 `250ms` 刚激活/还原保护窗 + `300ms` 动画冷却、单 PID 在途互斥、全链路协作式取消及已最小化窗口防降级守卫；
- 零回退热路径性能优化：将 `AXRole` 合并入 Dock 图标单次批量 IPC（降低 33% 点击识别 IPC）、窗口发现按范围走单次 IPC 快路径（减少 66% IPC）、菜单栏兜底命中后提前退出（减少 85% 遍历）、应用激活监听改为零 `Task` 分配直调，物理内存维持 ~10 MB。

## v1.0.3

- 修复间歇失效问题：将 `leftMouseDown` 与 `leftMouseUp` 合并至同一常驻 EventTap，彻底消除触控板轻点/快速点击时因动态启用辅助 Tap 导致的抬起事件丢失；仅按需启用拖动监测（0 冗余唤醒）；
- 修复 Dock 延迟 `reopen` 引发的窗口弹回：增加基于点击代际号的精确回弹检测与补救，并将拖动容差由 6 pt 放宽至 14 pt，减少误判；
- 增强长期运行稳定性：恢复 EventTap 失活自动拉起、Dock AX 句柄失效自动刷新重试，以及批量 AX 属性查询失败时的逐项回退；
- 修复点击程序坞中 DockFlip 自身图标时触发 AppKit 后台线程断言崩溃及设置窗弹回问题。

## v1.0.2

- 优化点击交互：改为在鼠标**点击并原地抬起**后才触发隐藏或最小化；
- 完整保留程序坞图标拖拽排序与长按呼出右键菜单体验（拖动超过 6 pt 或按住超过 0.45 秒自动取消收起）；
- 保持按需启用抬起/拖动追踪的零冗余唤醒设计。

## v1.0.1

- 极致性能优化：
  - 状态栏弹窗重构为纯原生 AppKit 实现，日常切换模式与启停零 SwiftUI / CoreUI / GPU 加载，常驻内存占用降至约 **10 MB**（降低约 74%）；
  - 图标改为按需小尺寸缩略图解码，窗口关闭后自动触发 `malloc_zone_pressure_relief` 归还空闲脏页；
  - 常驻 `CGEventTap` 改为仅监听 `leftMouseDown`、按需瞬时启用 `leftMouseUp` 吞并，全系统鼠标点击 IPC 唤醒减半；
  - 使用 `os_unfair_lock`、零分配热路径预过滤、单次批量 AX 属性拉取（`AXUIElementCopyMultipleAttributeValues`）、仅比对前台应用及 Z 序提前终止扫描；
  - 事件驱动监听辅助功能权限变化，后台健康定时器拉长至 5 分钟合并周期，空闲唤醒减少 90%；
  - 开启 `-Osize` 与 `-dead_strip` 优化，应用包体积进一步缩小至 896 KB。

## v1.0.0

- 首个正式版本发布：
  - 支持点击程序坞（Dock）中已显示的应用图标时自动隐藏或最小化，再次点击即刻还原；
  - 支持在菜单栏弹窗、右键菜单与独立设置窗口中自由切换「隐藏应用」与「最小化窗口」模式；
  - 最小化模式支持「所有可见窗口」/「仅当前最前窗口」以及「无法最小化时自动改为隐藏」；
  - 极轻量原生 Swift 实现（独立 EventTap 线程、O(1) Dock 边缘预过滤、按需懒加载并释放 UI 资源）；
  - 内置简体中文 / English 双语支持、开机自启、隐藏状态栏图标、在 Dock 显示图标、全局设置快捷键（默认 `⌃⌥⌘ .`）与辅助功能引导窗。
