# DockFlip 的安全与隐私

[项目主页](../README.md) · [使用指南](GUIDE.md) · [安装与发版](HOMEBREW.md) · [更新日志](CHANGELOG.md)

DockFlip 在本机处理输入和偏好，不集成联网统计、崩溃上报或自动更新检查。打开[「关于」页面](../Sources/DockFlip/AboutView.swift)不会发送请求。点按开发者、项目或反馈链接时，默认浏览器会访问 GitHub。DockFlip 不会自动提交反馈、日志或偏好文件。

## 授权与撤回

DockFlip 需要辅助功能权限来识别程序坞图标上的点击，并隐藏应用、最小化或还原窗口。未授权时可以先点「无需授权，先设置点击行为」，也可按 `Esc` 选择「稍后再说」。

点「打开系统设置」后，由你决定是否授权。[引导窗口](../Sources/DockFlip/PermissionOnboardingController.swift)会读取系统设置窗口的位置，在空间足够时移到旁边。应用不会重置已有授权。

如要撤回，在「系统设置 → 隐私与安全 → 设备控制和数据访问」中关闭 DockFlip。旧版系统请前往「隐私与安全性 → 辅助功能」。检测到撤权后，DockFlip 会停止程序坞点击监听，并继续检查权限状态。

## 输入事件的使用范围

| 场景 | 程序处理的信息 |
| --- | --- |
| 启用程序坞点击操作 | [事件监听](../Sources/DockFlipCore/DockEventTapService.swift)处理全局左键按下和松开。可能触发收放时，还会临时跟踪左键拖动。为避免意外切换桌面，有些点击会被暂时拦截。若判断应由程序坞处理，则补发相应的鼠标事件 |
| 识别目标应用 | [窗口控制器](../Sources/DockFlipCore/WindowActionController.swift)在程序坞边缘查询命中对象的类型、运行状态和路径，读取前台应用、窗口层级、位置、桌面归属、最小化、全屏和焦点等状态 |
| 收起与还原 | 通过系统接口隐藏应用、最小化或还原窗口、调整焦点。直接最小化不可用时，可能查询目标应用的菜单结构和快捷键，尝试执行最小化命令 |
| 设置全局快捷键 | [设置热键](../Sources/DockFlip/GlobalHotKeyMonitor.swift)通过系统注册。[录制器](../Sources/DockFlip/ShortcutRecorderComponents.swift)临时处理本应用内的按键和修饰键变化。结束录制、停用快捷键或设置窗口失去焦点时，录制停止 |
| 打开菜单栏卡片 | [卡片](../Sources/DockFlip/AppDelegate.swift)打开时记录当时的前台应用，以免切换焦点时误改其他应用的规则。卡片临时接收应用外的左右键按下通知，以便点按外部时关闭 |
| 暂停 DockFlip | 停止处理程序坞点击，已启用的设置热键仍可使用。要停止整个程序，请选择「退出 DockFlip」 |

DockFlip 不记录日常键盘输入，不读取剪贴板或截取屏幕图像。

## 本地数据

- [偏好设置](../Sources/DockFlipCore/Models.swift)写入系统的 `UserDefaults`，包括默认行为、界面语言、图标显隐和快捷键。[设置窗口](../Sources/DockFlip/SettingsWindowView.swift)还会保存上次查看的页签标识 `dockflip.selectedSettingsPane`。
- [应用规则](../Sources/DockFlip/ApplicationRulesView.swift)只保存应用包路径与所选行为。路径可能包含账户名或卷名，移除规则会清除对应偏好。选择器打开时列出运行中的应用，关闭后释放候选列表。
- 窗口顺序、桌面归属与点击时间只在当前会话的内存中使用。智能收起会临时保留最近一批窗口的辅助功能对象和标识，并尝试订阅窗口的还原与销毁通知。应用退出、撤回授权或移除对应智能规则后清理相关记录。
- 「恢复默认设置…」会移除全部应用规则。登录时打开由 [macOS 登录项服务](../Sources/DockFlip/LaunchAtLoginManager.swift)管理，恢复默认设置不会变更登录项或系统权限。

## 系统接口与兼容性

[桌面与窗口定位](../Sources/DockFlipCore/SpaceWindowResolver.swift)和[快捷键冲突检测](../Sources/DockFlipCore/Shortcuts.swift)会动态加载 SkyLight 等系统接口，查询窗口归属和快捷键，并尝试聚焦当前桌面的窗口。部分接口属于私有框架，系统更新可能影响桌面识别、焦点恢复或冲突检测。

## 安全反馈

「设置 → 关于 → 帮助与反馈」提供「使用提问」「功能建议」和「报告问题」三个入口。也可以直接通过 [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) 提交。公开前请遮住账户、个人路径、文档内容和不希望公开的应用名称。不要上传原始日志、完整偏好文件或签名材料。

如果怀疑存在安全漏洞，请勿把复现细节发到公开 Issue。若仓库的 [Security 页面](https://github.com/Gotit-zhx/dock-flip/security)提供私密报告入口，请使用该入口。否则请先向维护者询问私下联系方式。
