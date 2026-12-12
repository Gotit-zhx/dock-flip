# 参与 DockFlip 开发

[项目主页](../README.md) · [使用指南](GUIDE.md) · [安全与隐私](SECURITY.md) · [安装与发版](HOMEBREW.md)

## 反馈问题

从「设置 → 关于 → 帮助与反馈」选择对应入口，或直接用中文或英文[提交故障、功能建议或使用问题](https://github.com/Gotit-zhx/dock-flip/issues/new/choose)。描述问题时附上 DockFlip 和 macOS 版本、复现步骤及菜单栏卡片状态。截图请遮住个人信息。涉及安全漏洞，请先阅读[安全与隐私说明](SECURITY.md)。

## 本地构建

应用支持 macOS 13 及以上版本、Apple Silicon 和 Intel。[SwiftPM 配置](../Package.swift)声明的 Swift 工具版本为 5.9，无第三方包依赖。可用 Apple Command Line Tools 构建本机版本。正式安装包验证要求 macOS SDK 26 或更高版本。

在仓库根目录运行以下命令，先验证核心逻辑，再构建应用。无需安装或授予辅助功能权限。

```bash
make test
make build
```

[`make build`](../scripts/build_app.sh) 会生成并校验 `build/DockFlip.app`。本地构建可加载项目签名配置，未配置时默认临时签名。要检查两种架构，可运行 `DOCKFLIP_UNIVERSAL=1 make build`。本地签名与发布版可能不同，macOS 可能要求重新授权。

- `make run` 会构建并打开本地应用。
- `make install` 会**替换** `/Applications/DockFlip.app`，并移除构建目录中的应用副本。
- `make clean` 会删除 `.build/` 和 `build/`，包括本地截图和发布包。需要保留的文件请先另存。

## 按改动选择测试

界面测试需要已登录的 macOS 图形会话。

| 命令 | 检查范围 |
| --- | --- |
| `make test-interactions` | 事件、窗口操作、设置、生命周期及右键菜单。脚本在临时源码副本中替换系统监听等操作 |
| `make test-first-launch` | 模拟首次授权、跳过、撤权、重开和升级，使用隔离的偏好域 |
| `make test-rules-ui` | 应用规则、搜索、空列表和行为选择 |
| `make test-appearance` | 在 `build/appearance/` 中生成中英文、浅深色及辅助功能显示偏好的离屏截图 |
| `make test-native-windows` | 使用已有辅助功能权限对测试子进程的真实窗口执行最小化和还原。运行前请阅读[测试边界](../Tests/NativeWindows/README.md) |

界面变动可对照[当前界面与历史测试](NATIVE_UI.md)。离屏渲染无法验证真实程序坞命中、跨桌面焦点、系统授权及菜单栏背景合成。

## 代码与提交

- [DockFlipCore](../Sources/DockFlipCore/) 包含偏好与规则模型、快捷键、程序坞命中、事件判断、桌面归属和窗口操作。调整收起或还原逻辑时，在 [DockFlipTests](../Sources/DockFlipTests/) 补充场景，覆盖普通最小化与智能收起。
- [DockFlip](../Sources/DockFlip/) 管理应用生命周期、菜单栏卡片、设置窗口、应用规则、权限引导及热键。卡片打开时先记录目标应用，后续切换焦点不应改变配置对象。
- [交互测试](../Tests/Interaction/run.sh)与[首次启动测试](../Tests/FirstLaunch/run.sh)会临时替换部分系统调用。修改监听、热键或窗口接口后，请核对测试替身仍然生效。
- 界面文案放在 [语言资源](../Sources/DockFlipCore/Resources/)中，同步维护 `en.lproj` 和 `zh-Hans.lproj` 的键名与占位符。更改页面和菜单时检查两种语言、浅深色、键盘操作和辅助功能标签。
- 新系统的 API 需要可用性检查，并保留 macOS 13 的实现。避免在事件回调里同步等待主线程，也不要让关闭后的卡片或设置窗口常驻。
- 提交前运行 `make test` 和 `make build`，按改动补充测试。请在 PR 中说明改动、验证结果及仍需实机检查的部分。用户可见的行为发生变化时，同步更新中英文项目介绍、[使用指南](GUIDE.md)和[更新日志](CHANGELOG.md)。
