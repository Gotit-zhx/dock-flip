# DockFlip 的安全与隐私

[返回项目主页](../README.md) · [使用指南](GUIDE.md) · [安装与校验](HOMEBREW.md) · [更新日志](CHANGELOG.md)

**一句话先说清楚**：DockFlip **完全在你的 Mac 本地运行**，不联网、不发统计、不报崩溃、不看你打的字、不读剪贴板，也不会截屏。

打开[「关于」页面](../Sources/DockFlip/AboutView.swift)不会向任何服务器发请求；只有当你主动点按开发者主页、GitHub 仓库或反馈链接时，才会用默认浏览器打开 GitHub。程序绝不会自动上传反馈、日志或本地偏好文件。

---

## 为什么需要辅助功能权限？如何随时撤回？

DockFlip 需要辅助功能权限来识别程序坞点按并隐藏应用或最小化窗口。未授权时只显示欢迎窗口，关闭该窗口会退出应用。

点「前往系统设置授权」后，[授权引导](../Sources/DockFlip/PermissionOnboardingController.swift)只用窗口所属进程、编号、层级、可见性、位置和尺寸等元数据，用于把指引卡放在系统设置旁边。定位过程不截取屏幕内容。关闭指引卡或完成授权后停止跟踪。权限开关由你在系统设置中操作。

**撤销权限**时，打开「系统设置 → 隐私与安全性」，在「设备控制和数据访问」（macOS 27 及以上）或「辅助功能」（较早版本）中关闭 DockFlip。检测到撤权后，DockFlip 会停止监听，关闭设置窗口，隐藏菜单栏和程序坞图标，停用全局快捷键并回到授权引导。

---

## 输入事件的使用范围

| 使用场景 | 程序实际处理的信息 |
| --- | --- |
| 启用程序坞点击操作 | [事件监听](../Sources/DockFlipCore/DockEventTapService.swift)接收全局左键按下与松开；可能触发收放时临时跟踪左键拖动。为避免误切桌面，部分点击会短暂拦截，若判断应交给程序坞处理则原样补发鼠标事件 |
| 识别点中了哪个应用 | [窗口控制器](../Sources/DockFlipCore/WindowActionController.swift)在程序坞边缘查询命中对象的类型、运行状态和路径，读取前台应用以及窗口层级、位置、桌面归属、最小化、全屏与焦点状态 |
| 收起与还原窗口 | 通过系统接口执行隐藏应用、最小化/还原窗口和调整焦点；直接最小化不可用时，可能读取目标应用的菜单结构与快捷键以执行最小化命令 |
| 设置全局快捷键 | [设置热键](../Sources/DockFlip/GlobalHotKeyMonitor.swift)通过系统注册；[录制器](../Sources/DockFlip/ShortcutRecorderComponents.swift)仅在录制期间接收本应用内的按键变化，结束录制或窗口失焦立即停止 |
| 点按菜单栏图标 | [标准菜单](../Sources/DockFlip/AppDelegate.swift)由 macOS 处理导航和收起。DockFlip 不会为了关闭菜单另行监听外部点击 |
| 选择「复制诊断摘要」 | 把版本、监听状态、程序坞位置和规则数量等信息写入系统剪贴板，不读取原有内容，也不自动上传 |
| 暂停 DockFlip | 立即停止处理程序坞点击（已启用的设置热键仍可用）。想完全退出进程，选「退出 DockFlip」即可 |

DockFlip **不记录日常键盘输入，不读取剪贴板，不截取屏幕画面**。

---

## 电脑本地存了哪些数据？

- **偏好设置**：通过系统 `UserDefaults` 保存在本机（见 [Models.swift](../Sources/DockFlipCore/Models.swift)），包含默认点击行为、界面语言、图标显隐、快捷键，以及[设置窗口](../Sources/DockFlip/SettingsWindowView.swift)上次停留的页签 `dockflip.selectedSettingsPane`。
- **应用规则**：[ApplicationRulesView.swift](../Sources/DockFlip/ApplicationRulesView.swift) 仅保存你添加的应用包路径和对应行为（路径里可能含你的账户名或磁盘卷名，移除规则即清除）。添加应用时的候选列表只在打开选择器期间暂存，关闭后释放。
- **智能收起记录**：窗口顺序、桌面归属、点击时间和智能收起的窗口对象仅存于本次运行的内存中；退出应用、撤回权限或移除对应智能规则后自动清理。
- **重置与登录项**：「恢复默认设置…」会清空所有应用规则与偏好，但不会动由 [macOS 登录项服务](../Sources/DockFlip/LaunchAtLoginManager.swift)管理的开机自启和系统权限。

---

## 系统接口与兼容性说明

[桌面与窗口定位](../Sources/DockFlipCore/SpaceWindowResolver.swift)和[快捷键冲突检测](../Sources/DockFlipCore/Shortcuts.swift)会动态加载 SkyLight 等系统接口来查询窗口所属桌面、快捷键冲突并聚焦当前桌面窗口。由于部分接口属于 macOS 私有框架，未来大版本系统更新可能会影响桌面识别或焦点恢复，维护者会在新系统适配时跟进。

---

## 反馈与安全漏洞报告

- 日常提问、功能建议和一般问题可以通过「设置 → 关于 → 反馈」或 [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) 提交。公开提交前请遮盖截图里的账户名、个人路径、文档内容或不愿公开的应用名，不要附原始系统日志或完整偏好文件。
- **怀疑存在安全漏洞**：**请不要把复现细节发到公开 Issue**。请直接通过本仓库的 [GitHub Security 私密漏洞报告入口](https://github.com/Gotit-zhx/dock-flip/security/advisories/new) 提交，维护者会私下与你跟进处理。
