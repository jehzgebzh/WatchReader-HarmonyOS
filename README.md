# WatchReader-HarmonyOS（腕阅鸿蒙手表版）

> [!IMPORTANT]
> **⚠️ 需签名使用（必看）**：本仓库发布的 `.hap` 为**未签名安装包（`-unsigned.hap`）**，HarmonyOS NEXT 量产手表**不支持直接点击安装**。下载后请先使用 **`Auto-Installer`（小白调试助手）** 等工具登录个人华为账号完成**签名并安装**到手表后使用。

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
| 安装要求 | **需自行签名安装**（`-unsigned.hap` + `Auto-Installer`） |
| 默认更新清单 URL | `https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases/latest/download/latest.json` |
| 上游原版仓库 | [jehzgebzh/WatchReader](https://github.com/jehzgebzh/WatchReader) |

---

## 发行包产物说明（GitHub Releases）

每次发版通过本地三项强制自我校验后，仅上传以下两个文件到 GitHub Releases：

| 文件名 | 用途 |
| --- | --- |
| `WatchReader-wearable-vX.Y.Z-codeN-unsigned.hap` | 智能手表端**未签名安装包**（**需签名后使用**，供 `Auto-Installer` 一键自签安装到手表） |
| `latest.json` | 手表端线上更新清单（指向当前最新 `-unsigned.hap` 及 SHA-256 校验值） |

---

## 安装方式（需签名安装）

1. 从 [GitHub Releases](https://github.com/jehzgebzh/WatchReader-HarmonyOS/releases) 下载最新版的 **`WatchReader-wearable-*-unsigned.hap`**；
2. 手表开启 **设置 → 系统和更新 → 开发人员选项 → 无线调试**，确保手表与电脑在同一 Wi-Fi 下；
3. 打开开源工具 **`Auto-Installer`（小白调试助手，`likuai2010/auto-installer`）**，拖入 `.hap` 并登录个人华为账号，自动完成**签名**并安装至手表。

> **提示**：个人华为账号自签有效期通常为 7～14 天，到期打不开时用 `Auto-Installer` 重新签名安装一次即可（保留原有书架与阅读进度）。

---

## 电脑端打包与自动发布脚本

本仓库内置 `tools/release-publisher/` 发布工具（需配合本地 HarmonyOS 工程使用）：

```powershell
# 1. 本地构建 + 手表端强制校验 + 生成 releases/ota/latest.json（不上传）
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1"

# 2. 构建 + 强制校验 + 仅上传 -unsigned.hap 与 latest.json 至 GitHub Releases
powershell -ExecutionPolicy Bypass -File "tools\release-publisher\publish_release.ps1" `
  -Target GitHubRelease `
  -GitHubRepo "jehzgebzh/WatchReader-HarmonyOS" `
  -Changelog "更新说明..."
```