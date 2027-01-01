# WatchReader-HarmonyOS（腕阅鸿蒙版）

腕阅 **WatchReader** HarmonyOS NEXT 多端自适应（智能手表 + 手机 / 平板）线上更新发布仓库。

> **说明**：本仓库为**纯线上更新分发仓库**，仅托管发布脚本、说明文档与 [GitHub Releases](https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases) 安装包及 `latest.json` 更新清单，不包含应用工程源码或签名私钥。

---

## 应用与版本规格

| 项目 | 规格说明 |
| --- | --- |
| 应用包名 (`bundleName`) | `com.watchreader.harmony` |
| 当前版本 | `v3.2.9` (`versionCode = 72`) |
| 目标 / 兼容 SDK | HarmonyOS NEXT `6.1.1(24)`（ArkTS / Stage 模型） |
| 支持设备 | 智能手表（`wearable`）/ 手机 / 折叠屏 / 平板（`entry`） |
| 默认更新清单 URL | `https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases/latest/download/latest.json` |
| 上游原版仓库 | [jehzgebzh/WatchReader](https://github.com/jehzgebzh/WatchReader) |

---

## 发行包产物说明（GitHub Releases）

每次发版均会通过强制三项自我校验（文件完整性与 SHA-256、鸿蒙签名与证书指纹、`module.json` 包名与版本号一致性）后上传以下产物：

| 文件名 | 用途 |
| --- | --- |
| `WatchReader-wearable-vX.Y.Z-codeN-signed.hap` | 智能手表端（`wearable`）签名安装包 |
| `WatchReader-entry-vX.Y.Z-codeN-signed.hap` | 手机 / 折叠屏 / 平板端（`entry`）签名安装包 |
| `WatchReader-vX.Y.Z-codeN-signed.app` | HarmonyOS 多端应用总包 |
| `latest.json` | 多端统一线上更新清单（含 `packages.wearable` 与 `packages.entry`） |
| `latest-wearable.json` | 手表端独立扁平清单 |
| `latest-entry.json` | 手机 / 平板端独立扁平清单 |

---

## 安装方式

因 HarmonyOS NEXT 限制普通三方应用在应用内直接静默覆盖安装 `.hap`：

1. **应用内在线更新**：打开应用 →「线上自主更新」→ 检查更新并下载（自动校验包名、版本号、字节大小与 SHA-256）→ 点击 **「导出安装包」** 或通过 **「应用市场」** 升级。
2. **命令行安装（`hdc`）**：
   ```powershell
   # 智能手表
   hdc install -r WatchReader-wearable-v3.2.9-code72-signed.hap

   # 手机 / 平板
   hdc install -r WatchReader-entry-v3.2.9-code72-signed.hap
   ```

---

## 电脑端打包与自动发布脚本

本仓库内置 `tools/release-publisher/` 发布工具（需配合本地 HarmonyOS 工程使用）：

```powershell
# 1. 本地构建 + 双端强制校验 + 生成 releases/ota/latest.json（不上传）
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1"

# 2. 构建 + 双端强制校验 + 生成 latest.json 并直接发布至 GitHub Releases
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1" `
  -Target GitHubRelease `
  -GitHubRepo "jehzgebzh/WatchReader-HarmonyOS" `
  -Changelog "更新说明..."

# 3. 本地局域网 / hdc rport 测试 OTA（支持 HTTP Range 206 断点续传）
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\serve_ota.ps1" -Port 8765
```
