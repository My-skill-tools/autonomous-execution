<#
.SYNOPSIS
    一键配置 Cockpit Tools 全局代理注入（自动从系统代理检测端口）

.DESCRIPTION
    从 Windows 系统代理设置（注册表）自动读取代理地址与端口，
    写入 Cockpit Tools 的 global_proxy_enabled / global_proxy_url 配置。
    仅影响 Cockpit 启动的子进程（Antigravity / Codex / Trae 等），
    不修改系统/用户级环境变量，不影响浏览器、git、npm 等其他程序。

    适用场景：
      - 超实惠加速、Clash Verge、Clash for Windows 等任何开了「系统代理」模式的客户端
      - 通过 Cockpit Tools 切换账号启动 Antigravity 时进不去
      - 不想开 TUN 模式，也不想改系统环境变量

.NOTES
    编码：必须保存为 UTF-8 with BOM，否则 PowerShell 5.1 中文会乱码
#>

[CmdletBinding()]
param(
    [string]$ProxyUrl = "",   # 手动指定代理地址，如 http://127.0.0.1:7897；留空则自动从系统代理检测
    [switch]$Disable          # 关闭 Cockpit 全局代理注入（回滚）
)

$ErrorActionPreference = "Stop"

# ============================================================
# 辅助函数
# ============================================================

function Write-Step($msg) {
    Write-Host "==> $msg" -ForegroundColor Cyan
}

function Write-Ok($msg) {
    Write-Host "  [OK] $msg" -ForegroundColor Green
}

function Write-Warn($msg) {
    Write-Host "  [WARN] $msg" -ForegroundColor Yellow
}

function Write-Err($msg) {
    Write-Host "  [ERR] $msg" -ForegroundColor Red
}

function Test-PortListening($host, $port) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($host, $port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(1500)) {
            $c.EndConnect($ar)
            return $true
        }
        return $false
    } catch {
        return $false
    } finally {
        $c.Close()
    }
}

# ============================================================
# 回滚模式
# ============================================================

if ($Disable) {
    Write-Step "关闭 Cockpit Tools 全局代理注入"

    $configPath = Join-Path $env:USERPROFILE ".antigravity_cockpit\config.json"
    if (-not (Test-Path $configPath)) {
        Write-Err "未找到 Cockpit 配置文件: $configPath"
        exit 1
    }

    # 关闭 Cockpit 进程，防止退出时用内存旧值覆盖磁盘
    $procs = Get-Process -Name "cockpit-tools", "cockpit-cliproxy" -ErrorAction SilentlyContinue
    if ($procs) {
        Write-Step "正在关闭 Cockpit Tools 进程..."
        Stop-Process -Name "cockpit-tools", "cockpit-cliproxy" -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        Write-Ok "已关闭 Cockpit Tools 进程"
    }

    $cfg = Get-Content $configPath -Raw | ConvertFrom-Json
    $cfg.global_proxy_enabled = $false
    $cfg.global_proxy_url = ""
    $cfg | ConvertTo-Json -Depth 10 | Set-Content -Path $configPath -Encoding UTF8

    Write-Ok "已关闭全局代理注入"
    Write-Host ""
    Write-Host "  重新启动 Cockpit Tools 即可生效。" -ForegroundColor Gray
    exit 0
}

# ============================================================
# 1. 获取代理地址（手动指定 或 从系统代理读取）
# ============================================================

Write-Step "检测代理地址"

if ($ProxyUrl) {
    Write-Ok "使用手动指定的代理地址: $ProxyUrl"
} else {
    # 从注册表读取系统代理设置
    $ieSettings = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"

    if (-not $ieSettings.ProxyEnable -or $ieSettings.ProxyEnable -eq 0) {
        Write-Err "系统代理未开启。请先在代理客户端中开启「系统代理」模式，或使用 -ProxyUrl 手动指定。"
        exit 1
    }

    $proxyServer = $ieSettings.ProxyServer
    Write-Ok "检测到系统代理: $proxyServer"

    # ProxyServer 可能是 "host:port" 或 "http=host:port;https=host:port;..." 格式
    if ($proxyServer -match '=') {
        # 多协议格式，优先取 https，其次 http
        $parts = $proxyServer -split ';'
        $httpsPart = $parts | Where-Object { $_ -match '^https=' }
        $httpPart = $parts | Where-Object { $_ -match '^http=' }
        if ($httpsPart) {
            $proxyHostPort = ($httpsPart -split '=', 2)[1]
        } elseif ($httpPart) {
            $proxyHostPort = ($httpPart -split '=', 2)[1]
        } else {
            Write-Err "无法解析 ProxyServer 格式: $proxyServer"
            exit 1
        }
    } else {
        $proxyHostPort = $proxyServer
    }

    $ProxyUrl = "http://$proxyHostPort"
    Write-Ok "解析为代理 URL: $ProxyUrl"
}

# 解析 host 和 port 用于端口检测
if ($ProxyUrl -match '^(?:https?://)?([^:/]+):(\d+)') {
    $proxyHost = $Matches[1]
    $proxyPort = [int]$Matches[2]
} else {
    Write-Err "无法解析代理地址: $ProxyUrl"
    exit 1
}

# ============================================================
# 2. 验证代理端口是否在监听
# ============================================================

Write-Step "验证代理端口 $proxyPort 是否在监听"

if (Test-PortListening $proxyHost $proxyPort) {
    Write-Ok "端口 $proxyPort 监听正常"
} else {
    Write-Warn "端口 $proxyPort 未在监听，请确认代理客户端是否已启动并开启系统代理"
    Write-Host "  继续执行配置（代理客户端后续启动后仍可生效）" -ForegroundColor Gray
}

# ============================================================
# 3. 检查 Cockpit 配置文件
# ============================================================

Write-Step "检查 Cockpit Tools 配置"

$configPath = Join-Path $env:USERPROFILE ".antigravity_cockpit\config.json"
if (-not (Test-Path $configPath)) {
    Write-Err "未找到 Cockpit 配置文件: $configPath"
    Write-Host "  请先安装并启动一次 Cockpit Tools 生成配置文件。" -ForegroundColor Gray
    exit 1
}
Write-Ok "配置文件: $configPath"

# ============================================================
# 4. 备份配置
# ============================================================

Write-Step "备份当前配置"

$backupPath = "$configPath.bak"
Copy-Item $configPath $backupPath -Force
Write-Ok "已备份到: $backupPath"

# ============================================================
# 5. 关闭 Cockpit 进程
# ============================================================

Write-Step "关闭 Cockpit Tools 进程（防止内存旧值覆盖磁盘配置）"

$procs = Get-Process -Name "cockpit-tools", "cockpit-cliproxy" -ErrorAction SilentlyContinue
if ($procs) {
    Stop-Process -Name "cockpit-tools", "cockpit-cliproxy" -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 1
    Write-Ok "已关闭 Cockpit Tools 进程"
} else {
    Write-Ok "Cockpit Tools 未在运行，无需关闭"
}

# ============================================================
# 6. 修改配置
# ============================================================

Write-Step "写入代理配置"

$cfg = Get-Content $configPath -Raw | ConvertFrom-Json
$cfg.global_proxy_enabled = $true
$cfg.global_proxy_url = $ProxyUrl
# 保留已有的 no_proxy 设置，若为空则设默认值
if (-not $cfg.global_proxy_no_proxy) {
    $cfg.global_proxy_no_proxy = "127.0.0.1,localhost,::1"
}
$cfg | ConvertTo-Json -Depth 10 | Set-Content -Path $configPath -Encoding UTF8

Write-Ok "global_proxy_enabled = true"
Write-Ok "global_proxy_url     = $ProxyUrl"

# ============================================================
# 7. 完成
# ============================================================

Write-Host ""
Write-Host "  配置完成！" -ForegroundColor Green
Write-Host ""
Write-Host "  接下来：" -ForegroundColor Cyan
Write-Host "    1. 重新启动 Cockpit Tools"
Write-Host "    2. 从 Cockpit 里启动 / 切换 Antigravity"
Write-Host "    3. Antigravity 即可正常连接 Google API"
Write-Host ""
Write-Host "  影响范围：仅 Cockpit 启动的子进程（Antigravity / Codex / Trae 等）"
Write-Host "           不修改系统环境变量，不影响浏览器、git、npm 等其他程序"
Write-Host ""
Write-Host "  回滚方法：运行 .\setup-cockpit-proxy.ps1 -Disable" -ForegroundColor Gray
