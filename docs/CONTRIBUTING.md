# 参与 DockFlip 开发与贡献

[返回项目主页](../README.md) · [使用指南](GUIDE.md) · [安全与隐私](SECURITY.md) · [安装与发版](HOMEBREW.md)

不管是随手修一处文档错别字、提一个更顺手的交互想法，还是提交 Swift 代码补丁，都很欢迎你一起把 DockFlip 打磨得更好。

---

## 非代码贡献同样欢迎

- 可从「设置 → 关于 → 反馈」提问或建议，也可以在 [GitHub Issues](https://github.com/Gotit-zhx/dock-flip/issues/new/choose) 用中文或英文留言。描述问题时顺手附上 DockFlip 与 macOS 版本、复现步骤和菜单栏状态，截图前记得遮掉个人隐私信息。
- **文档与翻译改进**：如果你发现引导里有看不懂的说法，或英文文案不够地道，直接提 Issue 或 PR 即可。
- **安全漏洞**：请勿发公开 Issue，详见 [安全与隐私说明](SECURITY.md#反馈与安全漏洞报告)。

---

## 本地构建

DockFlip 支持 macOS 13+（Apple Silicon 与 Intel），在 [Package.swift](../Package.swift) 中声明 Swift 5.9，**零第三方包依赖**。本机只要装了 Apple Command Line Tools 就能直接编译测试；正式安装包验证要求 macOS SDK 26 或更高版本。

在仓库根目录运行下面两条命令即可跑完核心测试并构建应用（无需安装或开启辅助功能权限）：

```bash
make test
make build
```

[`make build`](../scripts/build_app.sh) 会生成并校验 `build/DockFlip.app`（本地未配签名身份时默认用临时签名；本地签名与正式发布版不同，首次试跑可能需要重新授权）。

常用命令速查：
- `make lint-hot-path`：检查事件监听热路径边界（`make test` 会自动先执行此项）。
- `make bench-core`：在优化编译下运行核心热路径微基准测试。
- `DOCKFLIP_UNIVERSAL=1 make build`：检查双架构（arm64 + x86_64）通用构建。
- `make run`：构建并直接打开本地应用。
- `make install`：构建并**替换** `/Applications/DockFlip.app`，随后移除构建目录里的副本。
- `make clean`：清空 `.build/` 和 `build/`（包含本地截图和发布包，有需要留存的文件请先另存）。

---

## 按改动范围选择测试

界面相关测试需要在已登录的 macOS 图形桌面会话中运行：

| 命令 | 覆盖内容 |
| --- | --- |
| `make test-interactions` | 事件判断、窗口收放、设置、生命周期以及菜单栏的常规菜单、快捷菜单和诊断菜单（在临时源码副本中替换系统监听） |
| `make test-first-launch` | 在隔离偏好域中模拟首次授权、未授权时关闭退出、撤权、重开与升级流程 |
| `make test-rules-ui` | 应用规则列表、搜索、空状态与行为选择 |
| `make test-appearance` | 在 `build/appearance/` 生成中英文、浅深色与辅助功能偏好的离屏截图 |
| `make test-native-windows` | 借助已有辅助功能权限对测试子进程的真实窗口执行最小化与还原（运行前请先看[测试边界](../Tests/NativeWindows/README.md)） |

界面改动可对照 [原生界面外观记录](NATIVE_UI.md)。离屏渲染无法覆盖真实程序坞命中、跨桌面焦点、系统授权弹窗和菜单栏背景合成，涉及这些部分时请在 PR 中注明需要实机复核。

---

## 代码结构与提交约定

- **[DockFlipCore](../Sources/DockFlipCore/)**：偏好与应用规则模型、快捷键、程序坞命中、事件判断、桌面归属与窗口操作。改动收放/还原逻辑时，请同步在 [DockFlipTests](../Sources/DockFlipTests/) 补充用例（覆盖普通最小化与智能收起）。
- **[DockFlip](../Sources/DockFlip/)** 管理应用生命周期、菜单栏的原生菜单、权限引导、设置和热键。右键菜单切换默认动作，单独规则在「应用规则」中编辑。
- **测试替身同步**：[交互测试](../Tests/Interaction/run.sh)与[首次启动测试](../Tests/FirstLaunch/run.sh)会临时替换部分系统调用；改动监听、热键或窗口接口后请确认测试替身仍然生效。
- **中英文文案同步**：界面文案集中在 [语言资源](../Sources/DockFlipCore/Resources/)，修改时请同步维护 `en.lproj` 和 `zh-Hans.lproj` 的键名与占位符，并检查浅深色模式、键盘导航和辅助功能标签。
- 使用新 API 时通过 `@available` 检查版本并兼容 macOS 13。避免在事件回调中同步等待主线程，关闭后要释放授权指引和设置窗口。
- **提交 PR 前**：至少运行 `make test` 和 `make build`，按需补充测试；如果改动影响了用户可见行为，请顺手更新中英文 README、[使用指南](GUIDE.md)和[更新日志](CHANGELOG.md)，并按 [PR 模板](../.github/PULL_REQUEST_TEMPLATE.md) 说明验证情况。
