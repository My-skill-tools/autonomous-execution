<#
.SYNOPSIS
  Codex CLI 代理启动器 - Windows 一键安装脚本

.DESCRIPTION
  解决 OpenAI Codex CLI 无法使用 Windows 系统代理的问题。

  ## 背景
  Codex CLI 是终端程序（Rust / Node 实现），不读取 Windows 的
  WinINET 系统代理设置（注册表 Internet Settings），只识别
  HTTP_PROXY / HTTPS_PROXY / ALL_PROXY 等环境变量。
  因此开启系统代理后，浏览器和 Electron 应用正常，Codex 仍然超时。

  ## 原理
  1. 生成 codex-proxy.cmd，启动前注入进程级代理环境变量
  2. 调用真实的 codex.cmd，参数原样转发
  3. 环境变量只在该控制台进程内有效，关闭即失效
  4. 不写入用户级环境变量，不影响其他程序

.EXAMPLE
  # 自动检测系统代理端口
  powershell -ExecutionPolicy Bypass -File install-codex-proxy.ps1

.EXAMPLE
  # 手动指定端口
  powershell -ExecutionPolicy Bypass -File install-codex-proxy.ps1 -ProxyPort 8004

.EXAMPLE
  # 卸载
  powershell -ExecutionPolicy Bypass -File install-codex-proxy.ps1 -Uninstall

.NOTES
  仓库: https://github.com/My-skill-tools/autonomous-execution
  许可: MIT
#>

param(
    [string]$ProxyHost = '127.0.0.1',
    # 代理端口，0 表示自动从 Windows 系统代理设置读取
    [int]$ProxyPort = 0,
    # 启动器安装目录
    [string]$InstallDir = "$env:USERPROFILE\codex-proxy",
    # 包装器放入的目录（默认 npm 全局目录，已在 PATH 中）
    [string]$BinDir = "$env:APPDATA\npm",
    # 是否创建桌面快捷方式
    [bool]$CreateShortcut = $true,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

# --- 辅助函数 ---

function Write-Step { param([string]$Msg) Write-Host "[*] $Msg" -ForegroundColor Cyan }
function Write-OK   { param([string]$Msg) Write-Host "    [OK] $Msg" -ForegroundColor Green }
function Write-Warn { param([string]$Msg) Write-Host "    [!] $Msg" -ForegroundColor Yellow }
function Write-Fail { param([string]$Msg) Write-Host "    [X] $Msg" -ForegroundColor Red }

function Test-TcpPort {
    param([string]$HostName, [int]$Port)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(1500)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch { return $false }
    finally { $client.Close() }
}

# 从注册表读取系统代理端口（如 127.0.0.1:8004）
function Get-SystemProxyPort {
    $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    try {
        $enabled = (Get-ItemProperty -Path $key -Name ProxyEnable -ErrorAction Stop).ProxyEnable
        if ($enabled -ne 1) { return 0 }
        $server = (Get-ItemProperty -Path $key -Name ProxyServer -ErrorAction Stop).ProxyServer
        if (-not $server) { return 0 }
        if ($server -match ':(\d+)\s*$') { return [int]$Matches[1] }
    } catch { }
    return 0
}

# 查找真实的 codex.cmd，跳过我们生成的代码包装器
function Find-CodexCmd {
    # 注意：用 @() 包住管道结果，保证单元素时仍是数组，避免 += 变成字符串拼接
    $candidates = @(@(
        (Join-Path $env:APPDATA 'npm\codex.cmd'),
        (Join-Path $env:ProgramFiles 'nodejs\codex.cmd')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) })

    $shim = Get-Command 'codex' -CommandType Application -ErrorAction SilentlyContinue |
            Where-Object { $_.Source -match 'codex\.(cmd|exe)$' } |
            Select-Object -First 1
    if ($shim) { $candidates += $shim.Source }

    foreach ($c in $candidates) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        if ((Split-Path -Leaf $c) -eq 'codex-proxy.cmd') { continue }
        return (Resolve-Path -LiteralPath $c).Path
    }
    return $null
}

# --- 卸载流程 ---

$wrapperPath = Join-Path $BinDir 'codex-proxy.cmd'

if ($Uninstall) {
    Write-Host ""
    Write-Host "  Codex Proxy Launcher - Uninstall" -ForegroundColor White
    Write-Host ""

    if (Test-Path -LiteralPath $wrapperPath) {
        $content = Get-Content -LiteralPath $wrapperPath -Raw
        if ($content -match 'Codex Proxy Launcher') {
            Remove-Item -LiteralPath $wrapperPath -Force
            Write-OK "Removed: $wrapperPath"
        } else {
            Write-Warn "Skip (not created by this script): $wrapperPath"
        }
    } else {
        Write-Warn "Wrapper not found: $wrapperPath"
    }

    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Codex (Proxy).lnk'
    if (Test-Path -LiteralPath $lnk) {
        Remove-Item -LiteralPath $lnk -Force
        Write-OK "Removed: $lnk"
    }

    if (Test-Path -LiteralPath $InstallDir) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force
        Write-OK "Removed: $InstallDir"
    }

    Write-Host ""
    Write-Host "  Uninstall complete." -ForegroundColor Green
    Write-Host ""
    exit 0
}

# --- 安装流程 ---

Write-Host ""
Write-Host "============================================" -ForegroundColor White
Write-Host "  Codex CLI Proxy Launcher - Installer"       -ForegroundColor White
Write-Host "============================================" -ForegroundColor White
Write-Host ""

if (-not (Test-Path -LiteralPath $BinDir)) {
    Write-Fail "Bin directory not found: $BinDir"
    Write-Fail "Install Codex CLI first (npm install -g @openai/codex), or pass -BinDir."
    exit 1
}

# 步骤 1: 解析代理端口
if ($ProxyPort -le 0) {
    $ProxyPort = Get-SystemProxyPort
    if ($ProxyPort -gt 0) {
        Write-OK "Detected system proxy port: $ProxyPort"
    } else {
        Write-Fail "No system proxy detected. Pass -ProxyPort explicitly (e.g. -ProxyPort 7897)."
        exit 1
    }
}

# mixed 端口同时支持 HTTP CONNECT，统一用 http:// 避免部分实现不支持 socks5
$HttpProxyUrl = "http://${ProxyHost}:$ProxyPort"
Write-Host "  Proxy: $HttpProxyUrl"
Write-Host ""

# 步骤 2: 检查代理端口
Write-Step "Checking proxy listener at ${ProxyHost}:$ProxyPort..."
if (Test-TcpPort $ProxyHost $ProxyPort) {
    Write-OK "Proxy is listening."
} else {
    Write-Warn "Proxy not listening now. Start your proxy client before running codex-proxy."
}

# 步骤 3: 查找 codex.cmd
Write-Step "Locating codex CLI..."
$codexCmd = Find-CodexCmd
if (-not $codexCmd) {
    Write-Fail "codex.cmd not found in PATH. Install it with: npm install -g @openai/codex"
    exit 1
}
Write-OK "Found: $codexCmd"

# 步骤 4: 生成包装器
Write-Step "Creating wrapper: $wrapperPath"
$wrapperContent = @"
@echo off
REM ============================================
REM Codex Proxy Launcher (generated)
REM Injects process-level proxy env vars, then
REM delegates to the real codex.cmd. Nothing is
REM written to user/system environment variables.
REM ============================================

set HTTP_PROXY=$HttpProxyUrl
set HTTPS_PROXY=$HttpProxyUrl
set http_proxy=$HttpProxyUrl
set https_proxy=$HttpProxyUrl
set ALL_PROXY=$HttpProxyUrl
set all_proxy=$HttpProxyUrl
set NO_PROXY=localhost,127.0.0.1,::1
set no_proxy=localhost,127.0.0.1,::1

call "$codexCmd" %*
exit /b %ERRORLEVEL%
"@
Set-Content -LiteralPath $wrapperPath -Value $wrapperContent -Encoding ASCII
Write-OK "Wrapper ready."

# 步骤 5: 桌面快捷方式
if ($CreateShortcut) {
    Write-Step "Creating desktop shortcut..."
    $lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Codex (Proxy).lnk'
    try {
        $shell = New-Object -ComObject WScript.Shell
        $sc = $shell.CreateShortcut($lnk)
        $sc.TargetPath = $wrapperPath
        $sc.WorkingDirectory = $env:USERPROFILE
        $sc.IconLocation = "$env:SystemRoot\System32\cmd.exe,0"
        $sc.Save()
        Write-OK "Shortcut: $lnk"
    } catch {
        Write-Warn "Failed to create shortcut: $($_.Exception.Message)"
    }
}

# 步骤 6: 验证包装器可调用
Write-Step "Verifying wrapper..."
$probe = & "$env:SystemRoot\System32\cmd.exe" /c "`"$wrapperPath`" --version" 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-OK "codex-proxy --version -> $probe"
} else {
    Write-Warn "Verification returned exit code $LASTEXITCODE : $probe"
}

Write-Host ""
Write-Host "============================================" -ForegroundColor Green
Write-Host "  Installation complete!" -ForegroundColor Green
Write-Host "============================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Usage:" -ForegroundColor White
Write-Host "    codex-proxy            # 在任意终端中替代 codex" -ForegroundColor Gray
Write-Host "    codex-proxy exec ...   # 参数原样转发" -ForegroundColor Gray
Write-Host ""
Write-Host "  Note:" -ForegroundColor White
Write-Host "    - 直接运行 codex 仍不读系统代理，必须走 codex-proxy" -ForegroundColor Gray
Write-Host "    - 仅在当前控制台进程内生效，关闭窗口即恢复" -ForegroundColor Gray
Write-Host ""
Write-Host "  Uninstall:" -ForegroundColor White
Write-Host "    powershell -ExecutionPolicy Bypass -File install-codex-proxy.ps1 -Uninstall" -ForegroundColor Gray
Write-Host ""
