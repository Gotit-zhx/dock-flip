# DockFlip Documentation

[Overview](../README.md) · [简体中文](zh-Hans/README.md) · [Website](https://gotit-zhx.github.io/dock-flip/) · [Changelog](CHANGELOG.md)

## User Documentation

For installation, setup, configuration, and troubleshooting:

| Document | Summary |
| --- | --- |
| [User Guide](GUIDE.md) | First-time setup, Accessibility permissions, menu bar controls, click modes, App Rules, Spaces, and shortcuts |
| [FAQ & Troubleshooting](FAQ.md) | Permissions & privacy, Gatekeeper prompts, click troubleshooting, fullscreen & multi-Space behavior, comparisons |
| [Homebrew & SHA-256 Verification](HOMEBREW.md) | Install, upgrade, uninstall via Homebrew Cask, plus manual `.dmg` SHA-256 verification |
| [Security & Privacy](SECURITY.md) | Accessibility event scope, local-only data storage, source audit map, and private vulnerability reporting |
| [Changelog](CHANGELOG.md) | Version history, improvements, and bug fixes (bilingual) |
| [AI / LLM Index](../llms.txt) | Machine-readable [`llms.txt`](../llms.txt) and [`llms-full.txt`](../llms-full.txt) references |

### 中文文档（Simplified Chinese）

- [中文主页](zh-Hans/README.md) · [使用指南](zh-Hans/GUIDE.md) · [常见问题（FAQ）](zh-Hans/FAQ.md) · [Homebrew 与校验](zh-Hans/HOMEBREW.md) · [安全与隐私](zh-Hans/SECURITY.md)

### Animated Previews

- English: [Hide App](assets/demo-hide.svg) · [Minimize](assets/demo-minimize.svg) · [Smart Minimize](assets/demo-smart-minimize.svg) · [Companion Suite](assets/series-companion.svg)
- 中文：[隐藏应用](assets/demo-hide-zh.svg) · [最小化窗口](assets/demo-minimize-zh.svg) · [智能收起](assets/demo-smart-minimize-zh.svg) · [上下边缘搭档](assets/series-companion-zh.svg)

## Development & Maintenance

For local builds, contributions, and maintainer workflows:

- [Contributing & Local Build](CONTRIBUTING.md) — build commands, Swift Testing suites, module layout, and PR workflow
- [Release & Signing Flow](CONTRIBUTING.md#maintainer-release-process) — versioning, GitHub Actions release, local verification, and post-release cleanup
- [Agent Engineering Guide](../AGENTS.md) — concurrency, lock safety, hot-path boundaries, and sister-repo standards

### Maintainer Notes (Chinese)

Internal QA plans and operational trackers maintained in Chinese:

- [GEO & SEO 现状与维护索引](GEO_SEO.md) — 官网/JSON-LD/`llms.txt` 现状与发版同步清单
- [原生界面外观检查](NATIVE_UI.md) — 浅深色与辅助功能外观核查记录
- [交互测试方案](UX_TEST_PLAN.md) — 交互边界与回归测试方案

## Companion App

[**TopSwitch**](https://github.com/Gotit-zhx/top-switch) lets you scroll anywhere on the top menu bar to switch Spaces or native `⌘Tab` apps. Both tools are independent and work great separately or together. [Download TopSwitch](https://github.com/Gotit-zhx/top-switch/releases/latest)

---

[@Gotit-zhx](https://github.com/Gotit-zhx) · [MIT License](../LICENSE)
