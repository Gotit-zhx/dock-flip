# DockFlip 的安全与隐私

[中文主页](README.md) · [English](../SECURITY.md) · [文档目录](../README.md) · [使用指南](GUIDE.md) · [常见问题](FAQ.md) · [Homebrew 与校验](HOMEBREW.md)

## 核心承诺

DockFlip **完全在你的 Mac 本地运行**：

- **零联网**：不连接任何远程服务器，不发送使用统计，不自动上报崩溃日志。
- **不窥探内容**：不记录日常键盘输入，不读取剪贴板，也不截取屏幕画面。
- **按需访问**：只有当你主动点按「设置 → 关于」中的开发者主页、GitHub 仓库或反馈链接时，才会调用默认浏览器打开对应网页。

---

## 为什么需要辅助功能权限？如何撤回？

macOS 规定，只有获得**辅助功能**权限，应用才能识别你点按了程序坞里的哪个图标，并隐藏应用或最小化窗口。未授权时 DockFlip 仅显示欢迎窗口，关闭即退出。

- **授权引导阶段**：点击「前往系统设置授权」后，DockFlip 仅读取系统设置窗口的位置、尺寸和层级，用来把引导卡贴在系统设置旁边，不截取屏幕画面；关闭引导卡或完成授权后立即停止跟踪。
- **随时撤回权限**：打开「系统设置 → 隐私与安全性」→「辅助功能」（macOS 27 及以上为「设备控制和数据访问」），关闭 **DockFlip** 即可。检测到撤权后，DockFlip 会立刻停止监听、关闭设置窗口、隐藏图标并停用全局快捷键。

---

## 系统事件的使用范围

| 使用场景 | DockFlip 实际处理的信息 |
| --- | --- |
| 启用程序坞点击收放 | 在 HID 与登录会话两层接收左键按下与松开，仅在可能触发收放时临时跟踪拖动。去重只在内存中核对最近的事件编号、时间、来源、位置和修饰键。为防止误切桌面，部分点按会短暂拦截，需要交给系统时补发带标记的副本。 |
| 识别点按的应用 | 在程序坞区域查询命中项的类型、运行状态与路径，读取前台应用及窗口的位置、桌面归属、最小化、全屏与焦点状态。 |
| 执行收起与还原 | 通过系统接口隐藏应用、最小化或还原窗口并恢复焦点；目标应用不支持直接最小化时，可能读取其菜单命令以执行最小化。 |
| 右键关闭窗口 | 在调度中心或「应用程序窗口」中，根据指针位置识别目标预览，核对所属进程和窗口编号，再调用该窗口的关闭按钮。可在「设置 → 点击行为」中停用。 |
| 录制设置快捷键 | 仅在设置窗口录制期间接收本应用内的按键变化，结束录制或窗口失焦后立即停止。 |
| 点按菜单栏图标 | 使用 macOS 原生菜单，由系统处理导航与关闭，不会额外监听外部点击。 |
| 选择「复制诊断摘要」 | 仅将版本、监听状态、程序坞位置和规则数量写入剪贴板，不读取你原有的剪贴板内容，也不会自动上传。 |
| 暂停 DockFlip | 立即停止处理程序坞点击（已启用的设置热键仍可用）。如需彻底退出进程，选择「退出 DockFlip」。 |

---

## 本地存储的数据

所有数据均仅保存在你的 Mac 本地，绝不上传：

- **偏好设置**：默认点击行为、界面语言、图标显隐、全局快捷键以及设置窗口上次停留的页签。
- **应用规则**：仅保存你主动添加的应用包路径与对应行为（移除规则即清除）。添加应用时的运行中列表仅在打开选择器期间暂存，关闭即释放。
- **智能收起记录**：窗口顺序、桌面归属与上次智能收起的窗口对象仅存于本次运行内存中；退出应用、移除对应规则或撤回权限后自动清空。
- **重置与登录项**：「恢复默认设置…」会清空所有偏好和应用规则，但不会改动系统管理的登录项与辅助功能权限。

> [!NOTE]
> **系统兼容性说明**：为识别窗口所属桌面、检测快捷键冲突并聚焦当前桌面窗口，DockFlip 使用了部分 macOS 系统底层接口。未来 macOS 大版本更新可能影响桌面识别或焦点恢复，维护者会在新系统适配时跟进。

<details>
<summary>源码核查位置（供审计参考）</summary>

- 欢迎页与引导定位：[`PermissionOnboardingController.swift`](../../Sources/DockFlipApp/PermissionOnboardingController.swift)、[`PermissionGuide.swift`](../../Sources/DockFlipApp/PermissionGuide.swift)
- 菜单栏与关于页：[`AppDelegate.swift`](../../Sources/DockFlipApp/AppDelegate.swift)、[`StatusMenuController.swift`](../../Sources/DockFlipApp/StatusMenuController.swift)、[`AboutView.swift`](../../Sources/DockFlipApp/AboutView.swift)
- 事件监听与预览关闭：[`DockEventTapService.swift`](../../Sources/DockFlipCore/DockEventTapService.swift)、[`DockEventTapService+DockClick.swift`](../../Sources/DockFlipCore/DockEventTapService+DockClick.swift)、[`DockEventTapService+ExposeClose.swift`](../../Sources/DockFlipCore/DockEventTapService+ExposeClose.swift)、[`ExposeWindowCloser.swift`](../../Sources/DockFlipCore/ExposeWindowCloser.swift)
- 窗口操作与桌面归属：[`SystemAppFlipper.swift`](../../Sources/DockFlipCore/SystemAppFlipper.swift)、[`WindowMinimizer.swift`](../../Sources/DockFlipCore/WindowMinimizer.swift)、[`WindowRestorer.swift`](../../Sources/DockFlipCore/WindowRestorer.swift)、[`SpaceWindowResolver.swift`](../../Sources/DockFlipCore/SpaceWindowResolver.swift)
- 快捷键与本地偏好存储：[`Shortcuts.swift`](../../Sources/DockFlipCore/Shortcuts.swift)、[`GlobalHotKeyMonitor.swift`](../../Sources/DockFlipApp/GlobalHotKeyMonitor.swift)、[`ShortcutRecorderComponents.swift`](../../Sources/DockFlipApp/ShortcutRecorderComponents.swift)、[`Models.swift`](../../Sources/DockFlipCore/Models.swift)、[`LaunchAtLoginManager.swift`](../../Sources/DockFlipApp/LaunchAtLoginManager.swift)

</details>

---

## 反馈与安全漏洞报告

- **日常问题与建议**：请通过「设置 → 关于 → 反馈」或 [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) 提交。公开提交前请遮盖截图里的账户名、个人路径或文档内容，不要附上完整偏好文件或原始系统日志。
- **安全漏洞**：**请勿将复现细节发到公开 Issue**。请通过本仓库的 [GitHub Security 私密漏洞报告入口](https://github.com/Gotit-zhx/dock-flip/security/advisories/new) 联系维护者。
