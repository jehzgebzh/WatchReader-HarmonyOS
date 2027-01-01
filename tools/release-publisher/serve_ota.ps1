<#
.SYNOPSIS
    Lightweight static HTTP server for serving releases/ota/ (latest.json + verified HAP/APP packages)
    during local LAN or `hdc rport` autonomous HarmonyOS update verification.
    Supports HTTP Range (206 Partial Content) for ResumableHttpDownloader.
#>
param(
    [int]$Port = 8765,
    [string]$RootDir = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not $RootDir) {
    $RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..\..\releases\ota")).Path
}
if (-not (Test-Path $RootDir)) {
    throw "OTA 目录不存在：$RootDir（请先运行 publish_release.ps1）"
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://+:$Port/")
try {
    $listener.Start()
    Write-Host "OTA 静态分发服务已启动（局域网）：http://0.0.0.0:$Port/" -ForegroundColor Green
} catch {
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://127.0.0.1:$Port/")
    $listener.Start()
    Write-Host "监听本机地址：http://127.0.0.1:$Port/（可配合 hdc rport tcp:$Port tcp:$Port 让设备/模拟器访问）" -ForegroundColor Yellow
}

Write-Host "根目录=$RootDir, 端口=$Port" -ForegroundColor Green
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        $reqPath = $ctx.Request.Url.AbsolutePath.TrimStart('/')
        if ([string]::IsNullOrWhiteSpace($reqPath)) { $reqPath = "latest.json" }
        $safeName = [System.IO.Path]::GetFileName($reqPath)
        $targetFile = Join-Path $RootDir $safeName

        if (Test-Path $targetFile -PathType Leaf) {
            $ext = [System.IO.Path]::GetExtension($targetFile).ToLowerInvariant()
            $ctx.Response.ContentType = switch ($ext) {
                ".json" { "application/json; charset=utf-8" }
                ".hap"  { "application/octet-stream" }
                ".app"  { "application/octet-stream" }
                default { "application/octet-stream" }
            }
            $ctx.Response.AddHeader("Accept-Ranges", "bytes")

            $fi = Get-Item $targetFile
            $totalLen = $fi.Length
            $rangeHeader = $ctx.Request.Headers["Range"]
            $startByte = 0L
            $endByte = $totalLen - 1L
            $isPartial = $false

            if ($rangeHeader -and $rangeHeader -match '^bytes=(\d*)-(\d*)$') {
                $sStr = $Matches[1]
                $eStr = $Matches[2]
                if ($sStr.Length -gt 0) {
                    $startByte = [long]$sStr
                    if ($eStr.Length -gt 0) { $endByte = [long]$eStr }
                } elseif ($eStr.Length -gt 0) {
                    $suffix = [long]$eStr
                    $startByte = [Math]::Max(0L, $totalLen - $suffix)
                }
                if ($endByte -ge $totalLen) { $endByte = $totalLen - 1L }
                if ($startByte -lt 0 -or $startByte -gt $endByte -or $startByte -ge $totalLen) {
                    $ctx.Response.StatusCode = 416
                    $ctx.Response.AddHeader("Content-Range", "bytes */$totalLen")
                    $ctx.Response.OutputStream.Close()
                    Write-Host "[416] GET /$safeName Range=$rangeHeader"
                    continue
                }
                $isPartial = $true
            }

            $lengthToSend = $endByte - $startByte + 1L
            $ctx.Response.ContentLength64 = $lengthToSend
            if ($isPartial) {
                $ctx.Response.StatusCode = 206
                $ctx.Response.AddHeader("Content-Range", "bytes $startByte-$endByte/$totalLen")
            } else {
                $ctx.Response.StatusCode = 200
            }

            $fs = [System.IO.File]::OpenRead($targetFile)
            try {
                if ($startByte -gt 0) {
                    $fs.Seek($startByte, [System.IO.SeekOrigin]::Begin) | Out-Null
                }
                $buf = New-Object byte[] 65536
                $remaining = $lengthToSend
                while ($remaining -gt 0) {
                    $toRead = [int][Math]::Min([long]$buf.Length, $remaining)
                    $read = $fs.Read($buf, 0, $toRead)
                    if ($read -le 0) { break }
                    $ctx.Response.OutputStream.Write($buf, 0, $read)
                    $remaining -= $read
                }
            } finally {
                $fs.Close()
            }
            Write-Host "[$($ctx.Response.StatusCode)] GET /$safeName ($lengthToSend/$totalLen bytes)"
        } else {
            $ctx.Response.StatusCode = 404
            $msg = [System.Text.Encoding]::UTF8.GetBytes('{"error":"not found"}')
            $ctx.Response.OutputStream.Write($msg, 0, $msg.Length)
            Write-Host "[404] GET /$safeName"
        }
        $ctx.Response.OutputStream.Close()
    }
} finally {
    $listener.Stop()
}
