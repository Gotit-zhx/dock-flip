# Homebrew 安装、升级与发版说明

## 用户安装

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

## 升级与卸载

正式包沿用相同的应用标识和签名身份，方便系统保留已有授权。升级前请先退出旧版。如果系统要求再次授权，请在「隐私与安全性 → 辅助功能」中确认。普通卸载保留偏好，使用 --zap 会同时清除偏好和应用规则。

```bash
brew upgrade --cask dockflip
brew uninstall --cask dockflip
# 仅在需要同时清除偏好时，改用以下命令
# brew uninstall --cask --zap dockflip
```

## 维护者本地打包与更新 Cask

```bash
make release VERSION=1.0.0
./scripts/update_cask.sh 1.0.0 <sha256>
```
