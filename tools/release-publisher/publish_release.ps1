<#
.SYNOPSIS
    WatchReader HarmonyOS NEXT PC-side Unified Release Publisher
    (Build -> Sign -> Mandatory 3-Gate Self-Check -> Generate latest.json -> Publish).

.DESCRIPTION
    1. Reads expected bundleName / versionCode / versionName from AppScope/app.json5
       and expected signing certificate SHA-256 from build-profile.json5 (or explicit overrides).
    2. Mirrors the project to an ASCII staging directory (safe for Chinese workspace paths),
       runs core unit tests (unless -SkipUnitTests), and builds signed wearable HAP,
       entry HAP, and APP bundle (unless -SkipBuild).
    3. Runs a strict, non-bypassable Self-Verification Gate on BOTH wearable and entry HAPs
       BEFORE generating latest.json or uploading anything:
       - File existence, non-empty size (>= 100KB), ZIP/HAP magic header (PK\x03\x04), SHA-256
       - hap-sign-tool verify-app & verify-profile + leaf certificate SHA-256 exact match
       - Binary module.json inspection confirming bundleName, versionCode, versionName, module.name
       If ANY check fails, publishing is ABORTED immediately (exit 2).
    4. Generates releases/ota/latest.json (+ latest-wearable.json, latest-entry.json) with UTF-8
       (no BOM) and publishes to Directory, WebDAV, HttpPut, or GitHubRelease.
#>
[CmdletBinding()]
param(
    [ValidateSet("Directory", "WebDAV", "HttpPut", "GitHubRelease")]
    [string]$Target = "Directory",

    [ValidateSet("wearable", "entry")]
    [string]$PrimaryModule = "wearable",

    [string]$WearableHapPath = "",
    [string]$EntryHapPath = "",
    [string]$AppBundlePath = "",
    [string]$StageDir = (Join-Path $env:TEMP "watchreader_release_stage"),
    [switch]$KeepStage,
    [switch]$SkipBuild,
    [switch]$SkipUnitTests,
    [switch]$CopyToDesktop,

    [string]$ExpectedBundleName = "",
    [int]$ExpectedVersionCode = 0,
    [string]$ExpectedVersionName = "",
    [string]$ExpectedSignerSha256 = "",

    [string]$BaseDownloadUrl = "",
    [string]$PublishDir = "",
    [string]$UploadBaseUrl = "",
    [string]$Username = "",
    [string]$Password = "",
    [string]$BearerToken = "",
    [string]$GitHubRepo = "jehzgebzh/WatchReader-HarmonyOS",
    [string]$Changelog = "腕阅 WatchReader HarmonyOS NEXT 多端自适应（手表 + 手机/平板）版本发布"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression.FileSystem

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$appJsonPath = Join-Path $repoRoot "AppScope\app.json5"
$buildProfilePath = Join-Path $repoRoot "build-profile.json5"
$otaOutDir = Join-Path $repoRoot "releases\ota"
$reportPath = Join-Path $repoRoot "releases\publish-report.json"

function Write-Stage([string]$Title) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan
}

function Write-Check([string]$Name, [bool]$Passed, [string]$Detail) {
    if ($Passed) {
        Write-Host "  [PASS] $Name : $Detail" -ForegroundColor Green
    } else {
        Write-Host "  [FAIL] $Name : $Detail" -ForegroundColor Red
    }
}

function Enable-WindowsProxyIfUnset {
    if (-not $env:HTTPS_PROXY -and -not $env:HTTP_PROXY) {
        $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        if ($ie -and $ie.ProxyEnable -eq 1 -and $ie.ProxyServer) {
            $proxyUri = if ($ie.ProxyServer -match '^https?://') { $ie.ProxyServer } else { "http://$($ie.ProxyServer)" }
            $env:HTTP_PROXY = $proxyUri
            $env:HTTPS_PROXY = $proxyUri
            Write-Host "  已自动继承系统代理: $proxyUri" -ForegroundColor DarkGray
        }
    }
}

function Get-CertSha256FromPemFile([string]$PemFilePath) {
    if (-not (Test-Path $PemFilePath -PathType Leaf)) {
        throw "证书文件不存在：$PemFilePath"
    }
    $text = [System.IO.File]::ReadAllText($PemFilePath, [System.Text.Encoding]::UTF8)
    $matches = [regex]::Matches($text, '-----BEGIN CERTIFICATE-----\s*([A-Za-z0-9+/=\r\n]+?)\s*-----END CERTIFICATE-----')
    if ($matches.Count -eq 0) {
        throw "无法在证书文件中找到 PEM 证书块：$PemFilePath"
    }
    $firstFp = ""
    foreach ($m in $matches) {
        $b64 = ($m.Groups[1].Value -replace '\s+', '')
        $certBytes = [Convert]::FromBase64String($b64)
        $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 (,$certBytes)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hashBytes = $sha.ComputeHash($cert.RawData)
            $fp = ([System.BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
        } finally {
            $sha.Dispose()
        }
        if (-not $firstFp) { $firstFp = $fp }
        $isCa = $false
        foreach ($ext in $cert.Extensions) {
            if ($ext -is [System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]) {
                $isCa = $ext.CertificateAuthority
            }
        }
        # Prefer the leaf (end-entity) certificate regardless of chain ordering
        if (-not $isCa) { return $fp }
    }
    return $firstFp
}

function Save-PublishReport([hashtable]$ReportObj) {
    $dir = Split-Path -Parent $reportPath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $json = $ReportObj | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($reportPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-HttpUpload {
    param(
        [string]$Url,
        [string]$FilePath,
        [string]$ContentType
    )
    $headers = @{}
    if ($BearerToken) {
        $headers["Authorization"] = "Bearer $BearerToken"
    } elseif ($Username) {
        $pair = "${Username}:${Password}"
        $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($pair))
        $headers["Authorization"] = "Basic $b64"
    }
    Invoke-RestMethod -Uri $Url -Method Put -InFile $FilePath -ContentType $ContentType -Headers $headers | Out-Null
}

function Resolve-GhExecutable {
    $pluginGh = "C:\Users\chenqi\.gemini\config\plugins\github\skills\github\scripts\gh.cmd"
    if (Test-Path $pluginGh -PathType Leaf) { return $pluginGh }
    $ghCmd = Get-Command gh -ErrorAction SilentlyContinue
    if ($ghCmd) { return $ghCmd.Source }
    $sysGh = "C:\Program Files\GitHub CLI\gh.exe"
    if (Test-Path $sysGh -PathType Leaf) { return $sysGh }
    throw "未找到 GitHub CLI (gh)，请安装或连接 Antigravity GitHub 插件后重试"
}

# 0. Load HarmonyOS toolchain environment & Windows proxy
$setupEnvScript = Join-Path $repoRoot "tools\setup-env.ps1"
if (Test-Path $setupEnvScript -PathType Leaf) {
    . $setupEnvScript
}
Enable-WindowsProxyIfUnset

$javaExe = if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME "bin\java.exe" } else { (Get-Command java -ErrorAction Stop).Source }
$hapSignTool = if ($env:HOS_SDK_HOME) { Join-Path $env:HOS_SDK_HOME "default\openharmony\toolchains\lib\hap-sign-tool.jar" } else { "" }
if (-not $hapSignTool -or -not (Test-Path $hapSignTool -PathType Leaf)) {
    throw "未找到 hap-sign-tool.jar：$hapSignTool（请确认 HOS_SDK_HOME 配置正确）"
}

# Parse AppScope/app.json5
if (-not (Test-Path $appJsonPath -PathType Leaf)) {
    throw "未找到 AppScope/app.json5：$appJsonPath"
}
$appJsonText = [System.IO.File]::ReadAllText($appJsonPath, [System.Text.Encoding]::UTF8)
if (-not $ExpectedBundleName) {
    if ($appJsonText -match '"bundleName"\s*:\s*"([^"]+)"') { $ExpectedBundleName = $Matches[1] }
}
if ($ExpectedVersionCode -le 0) {
    if ($appJsonText -match '"versionCode"\s*:\s*(\d+)') { $ExpectedVersionCode = [int]$Matches[1] }
}
if (-not $ExpectedVersionName) {
    if ($appJsonText -match '"versionName"\s*:\s*"([^"]+)"') { $ExpectedVersionName = $Matches[1] }
}

if (-not $ExpectedBundleName -or $ExpectedVersionCode -le 0 -or -not $ExpectedVersionName) {
    throw "无法从 AppScope/app.json5 解析 bundleName / versionCode / versionName"
}

# Derive expected signer SHA-256 from build-profile.json5 -> material.certpath
if (-not $ExpectedSignerSha256) {
    if (-not (Test-Path $buildProfilePath -PathType Leaf)) {
        throw "未找到 build-profile.json5：$buildProfilePath"
    }
    $bpText = [System.IO.File]::ReadAllText($buildProfilePath, [System.Text.Encoding]::UTF8)
    if ($bpText -match '"certpath"\s*:\s*"([^"]+)"') {
        $relCert = $Matches[1] -replace '/', '\'
        $certFile = if ([System.IO.Path]::IsPathRooted($relCert)) { $relCert } else { Join-Path $repoRoot $relCert }
        $ExpectedSignerSha256 = Get-CertSha256FromPemFile -PemFilePath $certFile
    } else {
        throw "无法在 build-profile.json5 中找到 signingConfigs.material.certpath，请显式传入 -ExpectedSignerSha256"
    }
} else {
    $ExpectedSignerSha256 = ($ExpectedSignerSha256 -replace ':', '').Trim().ToLowerInvariant()
}

Write-Stage "阶段 1/3 · HarmonyOS NEXT 统一构建与签名"
Write-Host "  目标包名   : $ExpectedBundleName"
Write-Host "  期望版本   : v$ExpectedVersionName (versionCode=$ExpectedVersionCode)"
Write-Host "  期望证书   : $ExpectedSignerSha256"
Write-Host "  主清单模块 : $PrimaryModule"
Write-Host "  发布目标   : $Target"

$builtInStage = $false
if (-not $SkipBuild) {
    if (-not (Test-Path $StageDir)) {
        New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
    }
    $excludeDirs = @(
        'upstream_watchreader',
        '.hvigor',
        'oh_modules',
        'build',
        'releases',
        'test_assets',
        'docs',
        '.git'
    )
    $robocopyArgs = @($repoRoot, $StageDir, '/MIR', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/XD') + $excludeDirs
    Write-Host "  同步工程到纯英文构建目录: $StageDir"
    & robocopy @robocopyArgs | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "robocopy 同步构建目录失败 (EXIT=$LASTEXITCODE)"
    }
    $global:LASTEXITCODE = 0

    Push-Location $StageDir
    try {
        Write-Host "  执行: ohpm install --all"
        & ohpm install --all
        if ($LASTEXITCODE -ne 0) { throw "ohpm install --all 失败 (EXIT=$LASTEXITCODE)" }

        if (-not $SkipUnitTests) {
            Write-Host "  执行: hvigorw test --mode module -p module=core -p product=default --no-daemon"
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                $unitOut = & hvigorw test --mode module -p module=core -p product=default --no-daemon 2>&1
                $unitCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevPref
            }
            $unitText = ($unitOut | Out-String)
            if ($unitCode -ne 0 -or $unitText -match '> hvigor ERROR:|AssertException') {
                $unitOut | ForEach-Object { Write-Host "$_" }
                throw "core 单元测试未通过 (EXIT=$unitCode)，已中止发布"
            }
            Write-Host "  core 单元测试全部通过" -ForegroundColor Green
        }

        Write-Host "  执行: hvigorw assembleHap wearable@default"
        & hvigorw assembleHap --mode module -p module=wearable@default -p product=default --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "wearable@default 构建失败 (EXIT=$LASTEXITCODE)" }

        Write-Host "  执行: hvigorw assembleHap entry@default"
        & hvigorw assembleHap --mode module -p module=entry@default -p product=default --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "entry@default 构建失败 (EXIT=$LASTEXITCODE)" }

        Write-Host "  执行: hvigorw assembleApp"
        & hvigorw assembleApp --mode project -p product=default --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "assembleApp 构建失败 (EXIT=$LASTEXITCODE)" }
    } finally {
        Pop-Location
    }
    $builtInStage = $true
}

$artifactRoot = if ($builtInStage) { $StageDir } else { $repoRoot }
if (-not $WearableHapPath) {
    $WearableHapPath = Join-Path $artifactRoot "wearable\build\default\outputs\default\wearable-default-signed.hap"
}
if (-not $EntryHapPath) {
    $EntryHapPath = Join-Path $artifactRoot "entry\build\default\outputs\default\entry-default-signed.hap"
}
if (-not $AppBundlePath) {
    $defaultAppCandidate = Join-Path $artifactRoot "build\outputs\default\watchreader_release_stage-default-signed.app"
    if (Test-Path $defaultAppCandidate -PathType Leaf) {
        $AppBundlePath = $defaultAppCandidate
    } else {
        $foundApp = Get-ChildItem -Path (Join-Path $artifactRoot "build\outputs\default") -Filter "*-signed.app" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($foundApp) { $AppBundlePath = $foundApp.FullName }
    }
}

# ============================================================================
# Stage 2: Mandatory 3-Gate Self-Verification on BOTH wearable and entry HAPs
# ============================================================================
Write-Stage "阶段 2/3 · 双端安装包强制自我校验（不通过严禁发包）"

$checkRecords = @()
$allPassed = $true
$verifiedModules = [ordered]@{}

function Record-Check([string]$Name, [bool]$Passed, [string]$Detail) {
    Write-Check -Name $Name -Passed $Passed -Detail $Detail
    $script:checkRecords += [ordered]@{
        name   = $Name
        passed = $Passed
        detail = $Detail
    }
    if (-not $Passed) { $script:allPassed = $false }
}

$tmpVerifyDir = Join-Path $env:TEMP ("wr_verify_" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $tmpVerifyDir | Out-Null

try {
    $targets = @(
        @{ Module = "wearable"; HapPath = $WearableHapPath; DeviceTypes = @("wearable") },
        @{ Module = "entry";    HapPath = $EntryHapPath;    DeviceTypes = @("phone", "tablet", "2in1") }
    )

    foreach ($t in $targets) {
        $modName = $t.Module
        $hapPath = $t.HapPath
        Write-Host "`n  --- 校验模块: $modName ($hapPath) ---" -ForegroundColor White

        # Check 1: File existence, size >= 100KB, ZIP magic header (PK\x03\x04), SHA-256
        $hapExists = Test-Path $hapPath -PathType Leaf
        $hapSize = 0L
        $hapSha256 = ""
        $magicValid = $false

        if ($hapExists) {
            $hapSize = (Get-Item $hapPath).Length
            $magicBytes = New-Object byte[] 4
            $fs = [System.IO.File]::OpenRead($hapPath)
            try { $readCnt = $fs.Read($magicBytes, 0, 4) } finally { $fs.Close() }
            $magicValid = ($readCnt -eq 4 -and $magicBytes[0] -eq 0x50 -and $magicBytes[1] -eq 0x4B -and $magicBytes[2] -eq 0x03 -and $magicBytes[3] -eq 0x04)
            $hapSha256 = (Get-FileHash -Path $hapPath -Algorithm SHA256).Hash.ToLowerInvariant()
        }

        $integrityOk = $hapExists -and ($hapSize -ge 100KB) -and $magicValid -and ($hapSha256.Length -eq 64)
        Record-Check -Name "[$modName] 文件完整性校验" -Passed $integrityOk -Detail $(
            if ($integrityOk) { "size=$hapSize bytes, magic=PK, sha256=$hapSha256" }
            elseif (-not $hapExists) { "HAP 文件不存在：$hapPath" }
            elseif (-not $magicValid) { "文件头非有效 HAP/ZIP 格式" }
            else { "文件体积异常（仅 $hapSize bytes）" }
        )

        # Check 2: hap-sign-tool verify-app + verify-profile + leaf cert SHA-256 match
        $actualSignerSha256 = ""
        $sigOk = $false
        $sigDetail = ""
        if ($integrityOk) {
            $outCer = Join-Path $tmpVerifyDir "${modName}_cert.cer"
            $outP7b = Join-Path $tmpVerifyDir "${modName}_profile.p7b"
            $outProfJson = Join-Path $tmpVerifyDir "${modName}_profile.json"

            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            $verifyAppOut = & $javaExe -jar $hapSignTool verify-app -inFile $hapPath -outCertChain $outCer -outProfile $outP7b 2>&1 | Out-String
            $verifyAppCode = $LASTEXITCODE
            $ErrorActionPreference = $prevPref

            if ($verifyAppCode -eq 0 -and (Test-Path $outCer) -and (Test-Path $outP7b)) {
                $prevPref = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                $verifyProfOut = & $javaExe -jar $hapSignTool verify-profile -inFile $outP7b -outFile $outProfJson 2>&1 | Out-String
                $verifyProfCode = $LASTEXITCODE
                $ErrorActionPreference = $prevPref

                if ($verifyProfCode -eq 0 -and (Test-Path $outProfJson)) {
                    $actualSignerSha256 = Get-CertSha256FromPemFile -PemFilePath $outCer
                    $profText = [System.IO.File]::ReadAllText($outProfJson, [System.Text.Encoding]::UTF8)
                    $bundleInProf = ($profText -match [regex]::Escape($ExpectedBundleName))
                    if ($actualSignerSha256 -eq $ExpectedSignerSha256 -and $bundleInProf) {
                        $sigOk = $true
                        $sigDetail = "verify-app 与 verify-profile 均通过，证书指纹一致 ($actualSignerSha256)"
                    } elseif (-not $bundleInProf) {
                        $sigDetail = "Profile 中未包含期望包名 $ExpectedBundleName"
                    } else {
                        $sigDetail = "证书指纹不匹配！实际=$actualSignerSha256，期望=$ExpectedSignerSha256"
                    }
                } else {
                    $sigDetail = "verify-profile 失败 (EXIT=$verifyProfCode)：$($verifyProfOut.Trim())"
                }
            } else {
                $sigDetail = "verify-app 失败 (EXIT=$verifyAppCode)：$($verifyAppOut.Trim())"
            }
        } else {
            $sigDetail = "跳过：文件完整性校验未通过"
        }
        Record-Check -Name "[$modName] 鸿蒙签名与证书指纹校验" -Passed $sigOk -Detail $sigDetail

        # Check 3: Binary module.json check inside HAP ZIP
        $metaOk = $false
        $metaDetail = ""
        if ($integrityOk) {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($hapPath)
            try {
                $entry = $zip.GetEntry("module.json")
                if ($null -eq $entry) {
                    $metaDetail = "HAP 内部缺少 module.json"
                } else {
                    $sr = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
                    try { $modJsonText = $sr.ReadToEnd() } finally { $sr.Close() }
                    $modObj = $modJsonText | ConvertFrom-Json
                    $actualPkg = [string]$modObj.app.bundleName
                    $actualCode = [int]$modObj.app.versionCode
                    $actualName = [string]$modObj.app.versionName
                    $actualModName = [string]$modObj.module.name

                    $okPkg = ($actualPkg -eq $ExpectedBundleName)
                    $okCode = ($actualCode -eq $ExpectedVersionCode)
                    $okName = ($actualName -eq $ExpectedVersionName)
                    $okMod = ($actualModName -eq $modName)

                    if ($okPkg -and $okCode -and $okName -and $okMod) {
                        $metaOk = $true
                        $metaDetail = "bundleName=$actualPkg, module=$actualModName, versionName=$actualName, versionCode=$actualCode"
                    } else {
                        $errs = @()
                        if (-not $okPkg) { $errs += "bundleName不符($actualPkg!=$ExpectedBundleName)" }
                        if (-not $okMod) { $errs += "module不符($actualModName!=$modName)" }
                        if (-not $okCode) { $errs += "versionCode不符($actualCode!=$ExpectedVersionCode)" }
                        if (-not $okName) { $errs += "versionName不符($actualName!=$ExpectedVersionName)" }
                        $metaDetail = $errs -join "；"
                    }
                }
            } finally {
                $zip.Dispose()
            }
        } else {
            $metaDetail = "跳过：文件完整性校验未通过"
        }
        Record-Check -Name "[$modName] 包名与版本号一致校验" -Passed $metaOk -Detail $metaDetail

        $verifiedModules[$modName] = [ordered]@{
            moduleName   = $modName
            deviceTypes  = $t.DeviceTypes
            sourcePath   = $hapPath
            sizeBytes    = $hapSize
            sha256       = $hapSha256
            signerSha256 = $actualSignerSha256
        }
    }
} finally {
    if (Test-Path $tmpVerifyDir) {
        Remove-Item -Recurse -Force $tmpVerifyDir -ErrorAction SilentlyContinue
    }
}

$timestampIso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
if (-not $allPassed) {
    Save-PublishReport @{
        status      = "ABORTED_SELF_CHECK_FAILED"
        publishedAt = $timestampIso
        target      = $Target
        checks      = $checkRecords
    }
    Write-Host ""
    Write-Host "!!! 自我校验未通过：已立即中止发包，未生成 latest.json，未推送任何安装包 !!!" -ForegroundColor Red
    Write-Host "    校验报告已写入：$reportPath" -ForegroundColor Yellow
    exit 2
}

# ============================================================================
# Stage 3: Generate latest.json (+ module manifests) & Publish
# ============================================================================
Write-Stage "阶段 3/3 · 生成更新清单并推送发布（Target=$Target）"

if (-not (Test-Path $otaOutDir)) { New-Item -ItemType Directory -Force -Path $otaOutDir | Out-Null }

function Get-EffectiveUrl([string]$FileName) {
    if ($BaseDownloadUrl) {
        return "$($BaseDownloadUrl.TrimEnd('/'))/$FileName"
    } elseif ($Target -eq "GitHubRelease" -and $GitHubRepo) {
        return "https://github.com/$GitHubRepo/releases/download/v$ExpectedVersionName/$FileName"
    } elseif ($UploadBaseUrl) {
        return "$($UploadBaseUrl.TrimEnd('/'))/$FileName"
    }
    return $FileName
}

$packagesMap = [ordered]@{}
$uploadAssets = @()
$unsignedAssets = @()
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

foreach ($modName in @("wearable", "entry")) {
    $info = $verifiedModules[$modName]
    $releaseHapName = "WatchReader-${modName}-v${ExpectedVersionName}-code${ExpectedVersionCode}-signed.hap"
    $otaHapPath = Join-Path $otaOutDir $releaseHapName
    if ($info.sourcePath -ne $otaHapPath) {
        Copy-Item -Force $info.sourcePath $otaHapPath
    }
    $uploadAssets += $otaHapPath

    # Also export unsigned HAP (for fans using Auto-Installer / custom re-signing)
    $unsignedCandidate = Join-Path $artifactRoot "${modName}\build\default\outputs\default\${modName}-default-unsigned.hap"
    if (Test-Path $unsignedCandidate -PathType Leaf) {
        $releaseUnsignedName = "WatchReader-${modName}-v${ExpectedVersionName}-code${ExpectedVersionCode}-unsigned.hap"
        $otaUnsignedPath = Join-Path $otaOutDir $releaseUnsignedName
        if ($unsignedCandidate -ne $otaUnsignedPath) {
            Copy-Item -Force $unsignedCandidate $otaUnsignedPath
        }
        $uploadAssets += $otaUnsignedPath
        $unsignedAssets += $otaUnsignedPath
        Write-Host "  已导出未签名安装包（供 Auto-Installer 自签使用）: $releaseUnsignedName"
    }

    if ($CopyToDesktop) {
        $desktopHap = Join-Path ([Environment]::GetFolderPath('Desktop')) $releaseHapName
        Copy-Item -Force $info.sourcePath $desktopHap
        Write-Host "  已同步至电脑桌面：$desktopHap"
    }

    $hapUrl = Get-EffectiveUrl -FileName $releaseHapName
    $packagesMap[$modName] = [ordered]@{
        moduleName      = $modName
        deviceTypes     = $info.deviceTypes
        hapFileName     = $releaseHapName
        hapUrl          = $hapUrl
        packageFileName = $releaseHapName
        packageUrl      = $hapUrl
        sizeBytes       = $info.sizeBytes
        sha256          = $info.sha256
        signerSha256    = $info.signerSha256
    }
}

$otaAppPath = ""
if ($AppBundlePath -and (Test-Path $AppBundlePath -PathType Leaf)) {
    $releaseAppName = "WatchReader-v${ExpectedVersionName}-code${ExpectedVersionCode}-signed.app"
    $otaAppPath = Join-Path $otaOutDir $releaseAppName
    if ($AppBundlePath -ne $otaAppPath) {
        Copy-Item -Force $AppBundlePath $otaAppPath
    }
    if ($Target -eq "GitHubRelease") {
        # GitHub Releases rejects bare `.app` asset extension (HTTP 422); wrap as `.app.zip`
        $appZipPath = "$otaAppPath.zip"
        if (Test-Path $appZipPath) { Remove-Item -Force $appZipPath }
        Compress-Archive -Path $otaAppPath -DestinationPath $appZipPath -Force
        $uploadAssets += $appZipPath
        Write-Host "  已打包 APP 总包供 GitHub Releases 上传: $(Split-Path -Leaf $appZipPath)"
    } else {
        $uploadAssets += $otaAppPath
    }
}

function Build-ManifestObject([string]$MainModName, [bool]$IncludePackagesMap) {
    $p = $packagesMap[$MainModName]
    $obj = [ordered]@{
        schemaVersion            = 1
        bundleName               = $ExpectedBundleName
        packageName              = $ExpectedBundleName
        versionCode              = $ExpectedVersionCode
        versionName              = $ExpectedVersionName
        minCompatibleVersionCode = 1
        hapFileName              = $p.hapFileName
        hapUrl                   = $p.hapUrl
        packageFileName          = $p.packageFileName
        packageUrl               = $p.packageUrl
        sizeBytes                = $p.sizeBytes
        sha256                   = $p.sha256
        signerSha256             = $p.signerSha256
        changelog                = $Changelog
        publishedAt              = $timestampIso
    }
    if ($IncludePackagesMap) {
        $obj["packages"] = $packagesMap
    }
    return $obj
}

$latestManifestObj = Build-ManifestObject -MainModName $PrimaryModule -IncludePackagesMap $true
$wearableManifestObj = Build-ManifestObject -MainModName "wearable" -IncludePackagesMap $false
$entryManifestObj = Build-ManifestObject -MainModName "entry" -IncludePackagesMap $false

$otaLatestPath = Join-Path $otaOutDir "latest.json"
$otaWearableManifestPath = Join-Path $otaOutDir "latest-wearable.json"
$otaEntryManifestPath = Join-Path $otaOutDir "latest-entry.json"

[System.IO.File]::WriteAllText($otaLatestPath, ($latestManifestObj | ConvertTo-Json -Depth 6), $utf8NoBom)
[System.IO.File]::WriteAllText($otaWearableManifestPath, ($wearableManifestObj | ConvertTo-Json -Depth 6), $utf8NoBom)
[System.IO.File]::WriteAllText($otaEntryManifestPath, ($entryManifestObj | ConvertTo-Json -Depth 6), $utf8NoBom)

$uploadAssets += @($otaLatestPath, $otaWearableManifestPath, $otaEntryManifestPath)
Write-Host "  已生成清单: $otaLatestPath"
Write-Host "  已生成清单: $otaWearableManifestPath"
Write-Host "  已生成清单: $otaEntryManifestPath"

$publishedLocation = $otaOutDir
switch ($Target) {
    "Directory" {
        if ($PublishDir) {
            if (-not (Test-Path $PublishDir)) { New-Item -ItemType Directory -Force -Path $PublishDir | Out-Null }
            foreach ($f in $uploadAssets) {
                Copy-Item -Force $f (Join-Path $PublishDir (Split-Path -Leaf $f))
            }
            $publishedLocation = $PublishDir
            Write-Host "  已复制到发布目录：$PublishDir" -ForegroundColor Green
        }
    }
    { $_ -in @("WebDAV", "HttpPut") } {
        if (-not $UploadBaseUrl) { throw "$Target 发布需要指定 -UploadBaseUrl" }
        $base = $UploadBaseUrl.TrimEnd('/')
        foreach ($f in $uploadAssets) {
            $name = Split-Path -Leaf $f
            $ct = if ($name.EndsWith(".json")) { "application/json; charset=utf-8" } else { "application/octet-stream" }
            Invoke-HttpUpload -Url "$base/$name" -FilePath $f -ContentType $ct
        }
        $publishedLocation = "$base/latest.json"
        Write-Host "  $Target 发布成功：$publishedLocation" -ForegroundColor Green
    }
    "GitHubRelease" {
        if (-not $GitHubRepo) { throw "GitHubRelease 发布需要指定 -GitHubRepo（例如 jehzgebzh/WatchReader-HarmonyOS）" }
        $ghExe = Resolve-GhExecutable
        $tag = "v$ExpectedVersionName"
        $tmpNotesFile = Join-Path $env:TEMP ("wr_release_notes_" + [Guid]::NewGuid().ToString("N") + ".md")
        try {
            $notesBuilder = New-Object System.Text.StringBuilder
            [void]$notesBuilder.AppendLine($Changelog)
            [void]$notesBuilder.AppendLine("")
            [void]$notesBuilder.AppendLine("### 安装包校验信息 (SHA-256)")
            foreach ($modName in @("wearable", "entry")) {
                $p = $packagesMap[$modName]
                [void]$notesBuilder.AppendLine("- ``$($p.hapFileName)`` ($($p.sizeBytes) bytes) — ``$($p.sha256)``")
            }
            if ($otaAppPath) {
                $appAssetPath = if ($Target -eq "GitHubRelease" -and (Test-Path "$otaAppPath.zip")) { "$otaAppPath.zip" } else { $otaAppPath }
                $appFi = Get-Item $appAssetPath
                $appSha = (Get-FileHash -Path $appAssetPath -Algorithm SHA256).Hash.ToLowerInvariant()
                [void]$notesBuilder.AppendLine("- ``$($appFi.Name)`` ($($appFi.Length) bytes) — ``$appSha``")
            }
            if ($unsignedAssets.Count -gt 0) {
                [void]$notesBuilder.AppendLine("")
                [void]$notesBuilder.AppendLine("### 未签名安装包（供 Auto-Installer 等自签工具重签使用）")
                foreach ($uf in $unsignedAssets) {
                    $uFi = Get-Item $uf
                    $uSha = (Get-FileHash -Path $uf -Algorithm SHA256).Hash.ToLowerInvariant()
                    [void]$notesBuilder.AppendLine("- ``$($uFi.Name)`` ($($uFi.Length) bytes) — ``$uSha``")
                }
            }
            [System.IO.File]::WriteAllText($tmpNotesFile, $notesBuilder.ToString(), $utf8NoBom)

            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            & $ghExe release view $tag --repo $GitHubRepo 2>&1 | Out-Null
            $tagExists = ($LASTEXITCODE -eq 0)
            $ErrorActionPreference = $prevPref

            if ($tagExists) {
                Write-Host "  Release $tag 已存在，覆盖上传资产..."
                & $ghExe release upload $tag @uploadAssets --repo $GitHubRepo --clobber
                if ($LASTEXITCODE -ne 0) { throw "gh release upload 失败 (EXIT=$LASTEXITCODE)" }
                & $ghExe release edit $tag --repo $GitHubRepo --notes-file $tmpNotesFile --latest | Out-Null
                if ($LASTEXITCODE -ne 0) { throw "gh release edit 失败 (EXIT=$LASTEXITCODE)" }
            } else {
                Write-Host "  创建新 Release $tag 并上传资产..."
                & $ghExe release create $tag @uploadAssets --repo $GitHubRepo --title "WatchReader HarmonyOS $tag" --notes-file $tmpNotesFile --latest
                if ($LASTEXITCODE -ne 0) { throw "gh release create 失败 (EXIT=$LASTEXITCODE)" }
            }
        } finally {
            if (Test-Path $tmpNotesFile) { Remove-Item -Force $tmpNotesFile -ErrorAction SilentlyContinue }
        }
        $publishedLocation = "https://github.com/$GitHubRepo/releases/latest/download/latest.json"
        Write-Host "  GitHub Release 发布成功：$publishedLocation" -ForegroundColor Green
    }
}

Save-PublishReport @{
    status            = "PUBLISHED_VERIFIED"
    publishedAt       = $timestampIso
    target            = $Target
    publishedLocation = $publishedLocation
    manifest          = $latestManifestObj
    checks            = $checkRecords
}

if ($builtInStage -and -not $KeepStage -and (Test-Path $StageDir)) {
    Remove-Item -Recurse -Force $StageDir -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "=== HarmonyOS 发布完成（双端自我校验全通过） ===" -ForegroundColor Green
Write-Host "  latest.json : $otaLatestPath"
Write-Host "  wearable    : $($packagesMap['wearable'].hapFileName) ($($packagesMap['wearable'].sha256))"
Write-Host "  entry       : $($packagesMap['entry'].hapFileName) ($($packagesMap['entry'].sha256))"
Write-Host "  Report      : $reportPath"
exit 0
