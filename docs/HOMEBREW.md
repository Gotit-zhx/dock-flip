# Homebrew 安装、升级与发版说明

## 用户安装

```bash
brew tap gotit-zhx/dock-flip https://github.com/Gotit-zhx/dock-flip.git
brew trust gotit-zhx/dock-flip
brew install --cask dockflip
```

## 升级与卸载

```bash
brew upgrade --cask dockflip
brew uninstall --cask --zap dockflip
```

## 维护者本地打包与更新 Cask

```bash
make release VERSION=1.0.0
./scripts/update_cask.sh 1.0.0 <sha256>
```
