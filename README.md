# WatchReader-HarmonyOS（腕阅鸿蒙手表版）

腕阅 **WatchReader** HarmonyOS NEXT 智能手表专版（`wearable`）线上更新发布仓库。

> **说明**：本仓库为**纯线上更新分发仓库**，仅托管发布脚本、说明文档与 [GitHub Releases](https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases) 安装包及 `latest.json` 更新清单，不包含应用工程源码或签名私钥。

---

## 应用与版本规格

| 项目 | 规格说明 |
| --- | --- |
| 应用包名 (`bundleName`) | `com.watchreader.hos` |
| 当前版本 | `v3.2.9` (`versionCode = 72`) |
| 最低兼容 / 目标 SDK | HarmonyOS `5.0.0(12)` ~ `6.1.1(24)`（ArkTS / Stage 模型） |
| 支持设备 | 智能手表（`wearable`） |
| 默认更新清单 URL | `https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases/latest/download/latest.json` |
| 上游原版仓库 | [jehzgebzh/WatchReader](https://github.com/jehzgebzh/WatchReader) |

---

## 发行包产物说明（GitHub Releases）

每次发版均会通过强制三项自我校验（文件完整性与 SHA-256、鸿蒙签名与证书指纹、`module.json` 包名/版本号与纯 `wearable` 设备类型一致性）后上传以下产物：

| 文件名 | 用途 |
| --- | --- |
| `WatchReader-wearable-vX.Y.Z-codeN-signed.hap` | 智能手表端（`wearable`）官方发布签名包 |
| `WatchReader-wearable-vX.Y.Z-codeN-unsigned.hap` | 智能手表端未签名包（供 `Auto-Installer` 等工具一键自签安装到手表） |
| `WatchReader-vX.Y.Z-codeN-signed.app.zip` | HarmonyOS 智能手表应用总包（解压 `.app` 用于华为 AGC 上架 / 开放式测试） |
| `latest.json` | 智能手表线上更新清单 |

---

## 安装与分享方式

因 HarmonyOS NEXT 不允许普通用户像安卓 APK 那样直接点击 `.hap` 侧载安装，推荐以下方式：

1. **自签侧载（`Auto-Installer`，零门槛分享）**：
   - 从 [GitHub Releases](https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases) 下载 **`WatchReader-wearable-*-unsigned.hap`** 安装包；
   - 打开开源工具 **`Auto-Installer`（小白调试助手，`likuai2010/auto-installer`）**，拖入 `.hap` 并登录个人华为账号，自动完成重签并安装至手表。
2. **华为官方「开放式测试」链接（免电脑、不掉签）**：
   - 将解压后的 `.app` 上传至华为 AppGallery Connect（AGC）「开放式测试」（设备类型仅勾选智能手表），添加测试人员华为账号后通过分享链接直接从华为应用市场安装到手表。
3. **命令行安装（`hdc`，适合调试签名包 / 手表模拟器）**：
   ```powershell
   hdc install -r WatchReader-wearable-v3.2.9-code72-signed.hap
   ```

---

## 电脑端打包与自动发布脚本

本仓库内置 `tools/release-publisher/` 发布工具（需配合本地 HarmonyOS 工程使用）：

```powershell
# 1. 本地构建 + 手表端强制校验 + 生成 releases/ota/latest.json（不上传）
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1"

# 2. 构建 + 手表端强制校验 + 生成 latest.json 并直接发布至 GitHub Releases
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1" `
  -Target GitHubRelease `
  -GitHubRepo "jehzgebzh/WatchReader-HarmonyOS" `
  -Changelog "更新说明..."

# 3. 本地局域网 / hdc rport 测试 OTA（支持 HTTP Range 206 断点续传）
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\serve_ota.ps1" -Port 8765
```