# DockFlip 安全与隐私

[中文主页](README.md) · [English](../SECURITY.md) · [文档目录](../README.md) · [使用指南](GUIDE.md) · [常见问题](FAQ.md) · [Homebrew 与校验](HOMEBREW.md)

## 本地运行原则

DockFlip 仅在你的 Mac 本地运行：

- **不发起网络请求**：不连接远程服务器，不发送使用统计，不自动上传崩溃日志。
- **不读取私密内容**：不记录日常键盘输入，不读取剪贴板内容，不截取屏幕图像。
- **仅响应主动跳转**：仅在你主动点击「设置 → 关于」中的外部链接时，调用默认浏览器打开对应页面。

---

## 辅助功能权限与撤回方式

macOS 要求应用获得**辅助功能**权限后，才能识别点按的程序坞图标，并执行隐藏、最小化、循环切换、还原或关闭窗口等操作。未授权时 DockFlip 仅显示欢迎窗口，关闭即退出。

- **授权引导阶段**：点击「前往系统设置授权」后，DockFlip 仅读取系统设置窗口的位置、尺寸与层级，用于将引导卡贴靠在一侧；不截取屏幕像素，关闭引导卡或完成授权后即停止跟踪。
- **撤回权限**：打开「系统设置 → 隐私与安全性 → 辅助功能」（macOS 27 及以上为「设备控制和数据访问」）并关闭 **DockFlip**。检测到撤权后，DockFlip 会停止事件监听、关闭设置窗口、隐藏图标并停用全局快捷键。

---

## 系统事件与接口范围

| 功能或状态 | 实际处理的信息 |
| --- | --- |
| 启用程序坞点按监听 | 在 HID 与登录会话两层读取左键按下与松开事件，仅在可能触发动作时短暂跟踪拖动。去重仅在内存中核对最近的事件编号、时间戳、来源、坐标与修饰键。 |
| 识别点按的应用 | 查询命中程序坞项的角色、运行状态与包路径，读取前台应用窗口的位置、桌面归属、最小化、全屏与焦点状态。 |
| 隐藏、最小化、循环切换与还原 | 调用系统接口隐藏应用或最小化、置前与还原窗口；应用不支持直接 AX 最小化时，回退到该应用的菜单最小化命令。 |
| 调度中心 / 应用程序窗口右键关闭窗口与桌面 | 识别指针所指窗口预览或空间栏桌面缩略图，核对所属进程、窗口编号与当前桌面归属后调用 `AXCloseButton`，或对暴露 `AXRemoveDesktop` 的普通桌面触发原生移除。两项均可在「设置 → 点击行为」分别关闭。 |
| 录制设置快捷键 | 仅在录制期间接收本应用内的按键事件，结束录制或窗口失焦后停止。 |
| 菜单栏菜单 | 使用 macOS 原生 `NSMenu`，不额外安装外部点击监听。 |
| **复制诊断摘要** | 仅将版本、监听状态、程序坞位置与规则数量写入剪贴板，不读取原有剪贴板内容，也不会上传。 |
| 已暂停 | 立即停止处理程序坞点按（已启用的设置热键仍可用）。选择「退出 DockFlip」可彻底退出进程。 |

---

## 本地存储的数据

所有持久化数据仅保存在你的 Mac 本地：

- **偏好设置**（`~/Library/Preferences/com.dockflip.app.plist`）：默认点击动作、界面语言、图标显隐、全局快捷键及上次打开的设置页签。
- **应用规则**：仅保存你添加的应用包路径与对应行为（移除规则即删除）。运行中应用列表仅在打开选择器期间暂存。
- **智能收起与循环切换状态**：窗口顺序、桌面归属与追踪窗口引用仅存于内存中，退出应用、移除规则、切换模式或撤回权限后清空。
- **重置与登录项**：「恢复默认设置…」清空偏好与应用规则，不改动系统登录项与辅助功能权限。

> [!NOTE]
> **系统兼容性说明**：为核对窗口所属桌面、检测快捷键冲突并恢复当前桌面焦点，DockFlip 使用了部分 WindowServer / SkyLight 私有桥接接口。macOS 大版本更新后如需适配，会随兼容性版本跟进。

<details>
<summary>源码审计索引</summary>

- 欢迎页与引导定位：[`PermissionOnboardingController.swift`](../../Sources/DockFlipApp/PermissionOnboardingController.swift)、[`PermissionGuide.swift`](../../Sources/DockFlipApp/PermissionGuide.swift)
- 生命周期、菜单栏与关于页：[`AppDelegate.swift`](../../Sources/DockFlipApp/AppDelegate.swift)、[`StatusMenuController.swift`](../../Sources/DockFlipApp/StatusMenuController.swift)、[`AboutView.swift`](../../Sources/DockFlipApp/AboutView.swift)
- 事件监听与预览关闭：[`DockEventTapService.swift`](../../Sources/DockFlipCore/DockEventTapService.swift)、[`DockEventTapService+DockClick.swift`](../../Sources/DockFlipCore/DockEventTapService+DockClick.swift)、[`DockEventTapService+ExposeClose.swift`](../../Sources/DockFlipCore/DockEventTapService+ExposeClose.swift)、[`ExposeWindowCloser.swift`](../../Sources/DockFlipCore/ExposeWindowCloser.swift)
- 窗口操作与桌面归属：[`SystemAppFlipper.swift`](../../Sources/DockFlipCore/SystemAppFlipper.swift)、[`WindowMinimizer.swift`](../../Sources/DockFlipCore/WindowMinimizer.swift)、[`WindowRestorer.swift`](../../Sources/DockFlipCore/WindowRestorer.swift)、[`SpaceWindowResolver.swift`](../../Sources/DockFlipCore/SpaceWindowResolver.swift)
- 快捷键与本地存储：[`Shortcuts.swift`](../../Sources/DockFlipCore/Shortcuts.swift)、[`GlobalHotKeyMonitor.swift`](../../Sources/DockFlipApp/GlobalHotKeyMonitor.swift)、[`ShortcutRecorderComponents.swift`](../../Sources/DockFlipApp/ShortcutRecorderComponents.swift)、[`Models.swift`](../../Sources/DockFlipCore/Models.swift)、[`LaunchAtLoginManager.swift`](../../Sources/DockFlipApp/LaunchAtLoginManager.swift)

</details>

---

## 反馈与安全漏洞报告

- **日常问题与反馈**：通过「设置 → 关于 → 反馈」或 [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) 提交。提交前请遮盖截图中的用户名、个人路径与文档内容，避免粘贴原始系统日志。
- **安全漏洞**：请勿在公开 Issue 中披露安全漏洞，通过 [GitHub Security Advisories](https://github.com/Gotit-zhx/dock-flip/security/advisories/new) 私密报告。
