<p align="center">
  <img src="assets/logo.png" alt="RimePulse Logo" width="128" height="128" />
</p>

<h1 align="center">RimePulse</h1>

<p align="center">
  面向 macOS 鼠须管（Squirrel / Rime）的原生轻量词库管理与高频新词养护工具
</p>

---

## 核心特性

- **原生轻量**：基于 Swift 6 / SwiftUI 与 AppKit 原生构建，无 Electron 负担，后台低功耗常驻菜单栏（关闭主窗口后自动隐藏 Dock 图标）。
- **无损管理 Rime 码表**：直接读写 `~/Library/Rime/*.dict.yaml`，100% 兼容普通模式与分组模式（`dict_grouped: true`），保留 YAML 头部、注释、权重与备注。
- **五笔自动取码与同码预览**：内置 86/98/新世纪五笔词组取码规则与英文编码建议，添词时实时预览全词库同码词条，支持单表查重与一键清理。
- **后台高频新词发现**：通过 Rime `commit_notifier` Lua 脚本与系统 `.listenOnly` 英文监听双通道（自动跳过密码框与黑名单应用），捕获高频未收录词条，结合近 7 天趋势图与可选 AI 筛选去噪/分组推荐，一键入库并触发鼠须管热部署。

## 系统要求

- **macOS 14.0+（Sonoma）**（Apple Silicon `arm64`）
- **Xcode 16+**（Swift 6）
- 已安装 [鼠须管（Squirrel）](https://rime.im/)

## 构建与使用

项目提供了 `Makefile` 常用命令：

```bash
# 编译 Debug 版本
make build

# 编译并运行 Debug 版本
make run

# 运行核心领域层（RimePulseCore）单元测试
make test

# 编译 Release 版本并安装到 /Applications/RimePulse.app
make install

# 清理临时构建缓存
make clean
```

## 项目结构

- `Packages/RimePulseCore`：纯 Swift 领域层（`.dict.yaml` 解析回写、`WubiEncoder`、`DictIndex`、`FrequencyStore`、`SquirrelDeployer` 等），无 UI 依赖、可独立单元测试。
- `RimePulse`：macOS 原生 SwiftUI + AppKit 应用层（主窗口、菜单栏常驻、偏好设置、双通道捕获服务与 `Assets.xcassets` 图标资源）。
- `assets/`：项目 Logo 源图（`logo.png` 全幅直角版与 `logo-transparent.png` 透明背景版）。
- `DESIGN.md`：完整的架构与产品设计文档。
