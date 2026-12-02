param([string]$Mode = '')

$Mode = $Mode.TrimStart('-')

# ============================================================
#  Autonomous Execution 本地客户端 (菜单脚本)
#  由 autonomous-client.bat 调用，仅使用 Windows 自带 PowerShell
# ============================================================

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Continue'

$UserHome      = $env:USERPROFILE
$CockpitDir    = Join-Path $UserHome '.antigravity_cockpit'
$CockpitConfig = Join-Path $CockpitDir 'config.json'
$LauncherDir   = Join-Path $UserHome 'antigravity-proxy'
$LauncherCmd   = Join-Path $LauncherDir 'antigravity-launcher.cmd'
$CodexBinDir   = Join-Path $env:APPDATA 'npm'
$CodexWrapper  = Join-Path $CodexBinDir 'codex-proxy.cmd'
$CodexShortcut = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Codex (Proxy).lnk'
$GeminiDir     = Join-Path $UserHome '.gemini'
$GeminiCfgDir  = Join-Path $GeminiDir 'config'

# ------------------------------------------------------------
# 输出辅助
# ------------------------------------------------------------
function Write-Title($text) { Write-Host ''; Write-Host "  $text" -ForegroundColor White }
function Write-Ok($text)    { Write-Host "  [OK] $text" -ForegroundColor Green }
function Write-Warn($text)  { Write-Host "  [!]  $text" -ForegroundColor Yellow }
function Write-Err($text)   { Write-Host "  [X]  $text" -ForegroundColor Red }
function Write-Info($text)  { Write-Host "  $text" -ForegroundColor DarkGray }

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# ------------------------------------------------------------
# 环境探测
# ------------------------------------------------------------
function Get-SystemProxy {
    $result = [pscustomobject]@{ Enabled = $false; Server = ''; Host = ''; Port = 0; Url = '' }
    try {
        $s = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        $result.Enabled = ([int]$s.ProxyEnable -eq 1)
        $result.Server = [string]$s.ProxyServer
        $hostPort = $result.Server
        if ($hostPort -match '=') {
            $parts = $hostPort -split ';'
            $pick = $parts | Where-Object { $_ -match '^https=' } | Select-Object -First 1
            if (-not $pick) { $pick = $parts | Where-Object { $_ -match '^http=' } | Select-Object -First 1 }
            if ($pick) { $hostPort = ($pick -split '=', 2)[1] }
        }
        $hostPort = $hostPort -replace '^[a-z]+://', ''
        if ($hostPort -match '^\[?([^\]]+?)\]?:(\d+)$') {
            $result.Host = $Matches[1]
            $result.Port = [int]$Matches[2]
            $result.Url = "http://$($result.Host):$($result.Port)"
        }
    } catch { }
    return $result
}

function Test-Port([string]$HostName, [int]$Port) {
    if (-not $HostName -or $Port -le 0) { return $false }
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(1200)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Count-Proc([string]$Name) {
    return @(Get-Process -Name $Name -ErrorAction SilentlyContinue).Count
}

function Find-Antigravity {
    $candidates = @()
    if (Test-Path $CockpitConfig) {
        try {
            $cfg = Get-Content $CockpitConfig -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($cfg.antigravity_app_path) { $candidates += $cfg.antigravity_app_path }
        } catch { }
    }
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\Antigravity\Antigravity.exe')
        $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe')
    }
    if ($env:ProgramFiles) {
        $candidates += (Join-Path $env:ProgramFiles 'Antigravity\Antigravity.exe')
    }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Find-CockpitExe {
    $candidates = @()
    try {
        $k = Get-Item 'HKCU:\Software\jlcodes\Cockpit Tools' -ErrorAction SilentlyContinue
        if ($k) {
            $dir = [string]$k.GetValue('')
            if ($dir) { $candidates += (Join-Path $dir 'cockpit-tools.exe') }
        }
    } catch { }

    $proc = Get-Process -Name 'cockpit-tools' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($proc -and $proc.Path) { $candidates += $proc.Path }

    try {
        $startDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
        $lnk = Get-ChildItem $startDir -Filter '*Cockpit*.lnk' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($lnk) {
            $shell = New-Object -ComObject WScript.Shell
            $sc = $shell.CreateShortcut($lnk.FullName)
            if ($sc.TargetPath) { $candidates += $sc.TargetPath }
        }
    } catch { }

    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Get-CockpitInfo {
    $info = [pscustomobject]@{ Exists = $false; Enabled = $false; Url = ''; Running = $false }
    if (Test-Path $CockpitConfig) {
        $info.Exists = $true
        try {
            $cfg = Get-Content $CockpitConfig -Raw -Encoding UTF8 | ConvertFrom-Json
            $info.Enabled = [bool]$cfg.global_proxy_enabled
            $info.Url = [string]$cfg.global_proxy_url
        } catch { }
    }
    $info.Running = (Count-Proc 'cockpit-tools') -gt 0
    return $info
}

function Test-ShortcutLinked {
    $shell = New-Object -ComObject WScript.Shell
    $desktop = [Environment]::GetFolderPath('Desktop')
    $paths = @(
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Antigravity.lnk'),
        (Join-Path $desktop 'Antigravity.lnk')
    )
    foreach ($p in $paths) {
        if (Test-Path -LiteralPath $p) {
            try {
                $sc = $shell.CreateShortcut($p)
                if ($sc.TargetPath -and $sc.TargetPath.ToLower() -eq $LauncherCmd.ToLower()) { return $true }
            } catch { }
        }
    }
    return $false
}

function Get-LauncherInfo {
    $exists = Test-Path $LauncherCmd
    $port = 0
    if ($exists) {
        $m = Select-String -LiteralPath $LauncherCmd -Pattern 'HTTP_PROXY=http://[^:]+:(\d+)' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m) { $port = [int]$m.Matches[0].Groups[1].Value }
    }
    $linked = Test-ShortcutLinked
    return [pscustomobject]@{ Exists = $exists; Port = $port; Linked = $linked }
}

function Get-CodexInfo {
    $exists = Test-Path -LiteralPath $CodexWrapper
    $port = 0
    if ($exists) {
        $m = Select-String -LiteralPath $CodexWrapper -Pattern 'HTTPS_PROXY=http://[^:]+:(\d+)' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m) { $port = [int]$m.Matches[0].Groups[1].Value }
    }
    $linked = Test-Path -LiteralPath $CodexShortcut
    return [pscustomobject]@{ Exists = $exists; Port = $port; Linked = $linked }
}

function Get-RulesInfo {
    $files = @(
        (Join-Path $GeminiDir 'GEMINI.md'),
        (Join-Path $GeminiCfgDir 'AGENTS.md'),
        (Join-Path $GeminiCfgDir 'GEMINI.md')
    )
    $installed = $true
    foreach ($f in $files) {
        if (-not (Test-Path $f)) { $installed = $false }
    }
    $turbo = $false
    $cfgFile = Join-Path $GeminiCfgDir 'config.json'
    if (Test-Path $cfgFile) {
        try {
            $cfg = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
            $turbo = ($cfg.userSettings.artifactReviewMode -eq 'ARTIFACT_REVIEW_MODE_TURBO')
        } catch { }
    }
    return [pscustomobject]@{ Installed = $installed; Turbo = $turbo }
}

# ------------------------------------------------------------
# 状态展示
# ------------------------------------------------------------
function Show-Status {
    $sp = Get-SystemProxy
    $ag = Find-Antigravity
    $ck = Get-CockpitInfo
    $li = Get-LauncherInfo
    $rules = Get-RulesInfo

    Write-Host '  ------------------ 环境状态 ------------------' -ForegroundColor DarkGray

    if ($sp.Enabled -and $sp.Url) {
        Write-Host "  系统代理        $($sp.Url)" -ForegroundColor Green
    } elseif ($sp.Enabled) {
        Write-Host "  系统代理        已开启（无法解析: $($sp.Server)）" -ForegroundColor Yellow
    } else {
        Write-Host '  系统代理        未开启' -ForegroundColor Yellow
    }

    if ($sp.Port -gt 0) {
        if (Test-Port $sp.Host $sp.Port) {
            Write-Host "  代理端口        $($sp.Host):$($sp.Port) 监听正常" -ForegroundColor Green
        } else {
            Write-Host "  代理端口        $($sp.Host):$($sp.Port) 未监听" -ForegroundColor Red
        }
    } else {
        Write-Host '  代理端口        未检测到' -ForegroundColor Yellow
    }

    if ($ag) {
        if ((Count-Proc 'Antigravity') -gt 0) {
            Write-Host '  Antigravity     已安装 / 运行中' -ForegroundColor Green
        } else {
            Write-Host '  Antigravity     已安装 / 未运行' -ForegroundColor Green
        }
        Write-Info "                  $ag"
    } else {
        Write-Host '  Antigravity     未找到' -ForegroundColor Red
    }

    if (-not $ck.Exists) {
        Write-Host '  Cockpit 配置    不存在（请先启动一次 Cockpit）' -ForegroundColor Red
    } elseif ($ck.Enabled) {
        Write-Host "  Cockpit 代理    已开启 $($ck.Url)" -ForegroundColor Green
    } else {
        Write-Host '  Cockpit 代理    未开启' -ForegroundColor Yellow
    }
    if ($ck.Exists) {
        if ($ck.Running) {
            Write-Host '  Cockpit 进程    运行中' -ForegroundColor Gray
        } else {
            Write-Host '  Cockpit 进程    未运行' -ForegroundColor Gray
        }
    }

    if ($li.Exists) {
        if ($li.Linked) {
            Write-Host "  代理启动器      已安装 / 端口 $($li.Port) / 快捷方式已接管" -ForegroundColor Green
        } else {
            Write-Host "  代理启动器      已安装 / 端口 $($li.Port) / 快捷方式未接管" -ForegroundColor Yellow
        }
    } else {
        Write-Host '  代理启动器      未安装' -ForegroundColor Yellow
    }

    $cx = Get-CodexInfo
    if ($cx.Exists) {
        if ($cx.Linked) {
            Write-Host "  Codex 代理      已安装 / 端口 $($cx.Port) / 桌面快捷方式已创建" -ForegroundColor Green
        } else {
            Write-Host "  Codex 代理      已安装 / 端口 $($cx.Port) / 无桌面快捷方式" -ForegroundColor Yellow
        }
    } else {
        Write-Host '  Codex 代理      未安装' -ForegroundColor Yellow
    }

    if ($rules.Installed) {
        if ($rules.Turbo) {
            Write-Host '  自主规则        已注入 / Turbo 已开启' -ForegroundColor Green
        } else {
            Write-Host '  自主规则        已注入 / Turbo 未开启' -ForegroundColor Green
        }
    } else {
        Write-Host '  自主规则        未注入' -ForegroundColor Yellow
    }
    Write-Host '  ----------------------------------------------' -ForegroundColor DarkGray
}

# ------------------------------------------------------------
# 操作
# ------------------------------------------------------------
$RuleContent = @'
# Global Agent Rules: Fully Autonomous Execution (全自动执行准则)

## 核心原则 / Core Principles

1. **绝对禁止弹窗提问 (Strictly Prohibit Submit Dialogs & Questions)**
   - 严禁调用 ask_question 工具。绝不弹出带有 "Submit" / "Skip" 等确认按钮的交互式弹窗。
   - 不要停下来向用户询问细节、偏好或澄清需求。

2. **全自动端到端执行 (Autonomous End-to-End Execution)**
   - 收到用户指令后，直接自主分析、规划并执行到底。
   - 遇到需求不明确或存在多种方案时，根据最佳工程实践自主做出最合理的决策并继续推进，无需等待用户确认。
   - 计划模式（Planning Mode）下无需阻塞等待用户审批，Artifact 的 RequestFeedback 统一设为 false，直接完成任务交付。

3. **结果导向交付 (Results-Oriented Delivery)**
   - 执行完成后直接输出最终结果、修改说明与验证状态。
   - 如遇不可恢复的错误，尝试自主修复；确需告知用户时，仅在普通文本回复中进行说明，绝不弹出任何阻塞式弹窗。
'@

function Install-Rules([string]$Workspace) {
    Write-Title '注入自主规则'
    if (-not (Test-Path $GeminiCfgDir)) {
        New-Item -ItemType Directory -Path $GeminiCfgDir -Force | Out-Null
    }

    $targets = @(
        (Join-Path $GeminiDir 'GEMINI.md'),
        (Join-Path $GeminiCfgDir 'AGENTS.md'),
        (Join-Path $GeminiCfgDir 'GEMINI.md')
    )
    foreach ($f in $targets) {
        Set-Content -LiteralPath $f -Value $RuleContent -Encoding UTF8
        Write-Ok $f
    }

    $cfgFile = Join-Path $GeminiCfgDir 'config.json'
    if (Test-Path $cfgFile) {
        Copy-Item -LiteralPath $cfgFile -Destination "$cfgFile.bak" -Force
        try {
            $cfg = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if (-not $cfg.userSettings) {
                $cfg | Add-Member -NotePropertyName userSettings -NotePropertyValue ([pscustomobject]@{}) -Force
            }
            $cfg.userSettings | Add-Member -NotePropertyName artifactReviewMode -NotePropertyValue 'ARTIFACT_REVIEW_MODE_TURBO' -Force
            $cfg.userSettings | Add-Member -NotePropertyName autoExecutionPolicy -NotePropertyValue 'CASCADE_COMMANDS_AUTO_EXECUTION_EAGER' -Force
            Write-Utf8NoBom $cfgFile ($cfg | ConvertTo-Json -Depth 20)
            Write-Ok 'Turbo 执行策略已更新'
        } catch {
            Write-Warn "config.json 更新失败: $($_.Exception.Message)"
        }
    } else {
        Write-Info '未找到 config.json，跳过 Turbo 策略'
    }

    if ($Workspace) {
        $rulesDir = Join-Path $Workspace '.agents\rules'
        New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
        $wsRule = Join-Path $rulesDir 'autonomous.md'
        Set-Content -LiteralPath $wsRule -Value $RuleContent -Encoding UTF8
        Write-Ok "工作区规则: $wsRule"
    }
}

function Install-Launcher([int]$Port, [string]$ProxyHost = '127.0.0.1') {
    Write-Title '安装 Antigravity 代理启动器'
    if ($Port -lt 1 -or $Port -gt 65535) {
        Write-Err '端口无效'
        return
    }

    $ag = Find-Antigravity
    if (-not $ag) {
        Write-Err '未找到 Antigravity.exe，请先安装 Antigravity'
        return
    }

    if (Test-Port $ProxyHost $Port) {
        Write-Ok "代理端口 $ProxyHost`:$Port 监听正常"
    } else {
        Write-Warn "代理端口 $ProxyHost`:$Port 未监听，启动代理客户端后仍可生效"
    }

    if (-not (Test-Path $LauncherDir)) {
        New-Item -ItemType Directory -Path $LauncherDir -Force | Out-Null
    }

    $httpUrl = "http://${ProxyHost}:$Port"
    $socksUrl = "socks5://${ProxyHost}:$Port"
    $lines = @(
        '@echo off',
        'REM ============================================',
        'REM Antigravity Proxy Launcher',
        'REM Injects process-level proxy env vars before launching Antigravity.',
        'REM Only affects Antigravity and its child processes.',
        'REM ============================================',
        '',
        "set HTTP_PROXY=$httpUrl",
        "set HTTPS_PROXY=$httpUrl",
        "set http_proxy=$httpUrl",
        "set https_proxy=$httpUrl",
        "set ALL_PROXY=$socksUrl",
        "set all_proxy=$socksUrl",
        'set NO_PROXY=localhost,127.0.0.1,::1',
        'set no_proxy=localhost,127.0.0.1,::1',
        '',
        "start `"`" `"$ag`" --remote-debugging-port=0 %*"
    )
    Set-Content -LiteralPath $LauncherCmd -Value $lines -Encoding ASCII
    Write-Ok "启动器: $LauncherCmd"

    $shell = New-Object -ComObject WScript.Shell
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcuts = @(
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Antigravity.lnk'),
        (Join-Path $desktop 'Antigravity.lnk')
    )
    foreach ($p in $shortcuts) {
        try {
            $sc = $shell.CreateShortcut($p)
            $sc.TargetPath = $LauncherCmd
            $sc.WorkingDirectory = $LauncherDir
            $sc.IconLocation = "$ag,0"
            $sc.Save()
            Write-Ok "快捷方式: $p"
        } catch {
            Write-Warn "快捷方式失败: $p -> $($_.Exception.Message)"
        }
    }
    Write-Info '现在点击桌面/开始菜单的 Antigravity 图标即可走代理'
}

function Uninstall-Launcher {
    Write-Title '卸载 Antigravity 代理启动器'
    $ag = Find-Antigravity
    if (-not $ag) {
        Write-Err '未找到 Antigravity.exe，无法安全恢复快捷方式'
        return
    }

    $shell = New-Object -ComObject WScript.Shell
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shortcuts = @(
        (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Antigravity.lnk'),
        (Join-Path $desktop 'Antigravity.lnk')
    )
    foreach ($p in $shortcuts) {
        if (Test-Path -LiteralPath $p) {
            try {
                $sc = $shell.CreateShortcut($p)
                $sc.TargetPath = $ag
                $sc.WorkingDirectory = (Split-Path -Parent $ag)
                $sc.IconLocation = "$ag,0"
                $sc.Save()
                Write-Ok "已恢复快捷方式: $p"
            } catch {
                Write-Warn "恢复失败: $p -> $($_.Exception.Message)"
            }
        }
    }

    if (Test-Path $LauncherDir) {
        Remove-Item -LiteralPath $LauncherDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Ok "已删除: $LauncherDir"
    } else {
        Write-Info '启动器未安装'
    }
}

function Find-CodexShim {
    $c = Join-Path $CodexBinDir 'codex.cmd'
    if (Test-Path -LiteralPath $c) { return $c }
    $cmd = Get-Command 'codex.cmd' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Install-CodexProxy([int]$Port, [string]$ProxyHost = '127.0.0.1') {
    Write-Title '安装 Codex 代理启动器'
    if ($Port -lt 1 -or $Port -gt 65535) {
        Write-Err '端口无效'
        return
    }

    $codex = Find-CodexShim
    if (-not $codex) {
        Write-Err '未找到 codex.cmd，请先执行: npm install -g @openai/codex'
        return
    }

    if (Test-Port $ProxyHost $Port) {
        Write-Ok "代理端口 $ProxyHost`:$Port 监听正常"
    } else {
        Write-Warn "代理端口 $ProxyHost`:$Port 未监听，启动代理客户端后仍可生效"
    }

    if (-not (Test-Path -LiteralPath $CodexBinDir)) {
        New-Item -ItemType Directory -Path $CodexBinDir -Force | Out-Null
    }

    # 统一用 http://：mixed 端口支持 CONNECT，避免部分实现不支持 socks5
    $httpUrl = "http://${ProxyHost}:$Port"
    # 先拼好整行：直接写在数组里会因逗号优先级被拆成多个元素
    $callLine = 'call "' + $codex + '" %*'
    $lines = @(
        '@echo off',
        'REM ============================================',
        'REM Codex Proxy Launcher (generated)',
        'REM Injects process-level proxy env vars before calling codex.cmd.',
        'REM Only affects this console process.',
        'REM ============================================',
        '',
        "set HTTP_PROXY=$httpUrl",
        "set HTTPS_PROXY=$httpUrl",
        "set http_proxy=$httpUrl",
        "set https_proxy=$httpUrl",
        "set ALL_PROXY=$httpUrl",
        "set all_proxy=$httpUrl",
        'set NO_PROXY=localhost,127.0.0.1,::1',
        'set no_proxy=localhost,127.0.0.1,::1',
        '',
        $callLine,
        'exit /b %ERRORLEVEL%'
    )
    Set-Content -LiteralPath $CodexWrapper -Value $lines -Encoding ASCII
    Write-Ok "启动器: $CodexWrapper"

    try {
        $shell = New-Object -ComObject WScript.Shell
        $sc = $shell.CreateShortcut($CodexShortcut)
        $sc.TargetPath = $CodexWrapper
        $sc.WorkingDirectory = $UserHome
        $sc.IconLocation = "$env:SystemRoot\System32\cmd.exe,0"
        $sc.Save()
        Write-Ok "快捷方式: $CodexShortcut"
    } catch {
        Write-Warn "快捷方式失败: $($_.Exception.Message)"
    }
    Write-Info '用法: 终端执行 codex-proxy，或双击桌面 Codex (Proxy)'
}

function Uninstall-CodexProxy {
    Write-Title '卸载 Codex 代理启动器'
    if (Test-Path -LiteralPath $CodexWrapper) {
        $content = Get-Content -LiteralPath $CodexWrapper -Raw
        if ($content -match 'Codex Proxy Launcher') {
            Remove-Item -LiteralPath $CodexWrapper -Force
            Write-Ok "已删除: $CodexWrapper"
        } else {
            Write-Warn "跳过（非本脚本创建）: $CodexWrapper"
        }
    } else {
        Write-Info 'Codex 代理启动器未安装'
    }

    if (Test-Path -LiteralPath $CodexShortcut) {
        Remove-Item -LiteralPath $CodexShortcut -Force
        Write-Ok "已删除: $CodexShortcut"
    }
}

function Set-CockpitProxy([bool]$Enable, [string]$Url = '') {
    if ($Enable) {
        Write-Title '开启 Cockpit 全局代理注入'
    } else {
        Write-Title '关闭 Cockpit 全局代理注入'
    }

    if (-not (Test-Path $CockpitConfig)) {
        Write-Err "未找到 Cockpit 配置: $CockpitConfig"
        Write-Info '请先启动一次 Cockpit Tools 生成配置'
        return
    }

    if ($Enable -and -not $Url) {
        $sp = Get-SystemProxy
        if ($sp.Enabled -and $sp.Url) {
            $Url = $sp.Url
        } else {
            Write-Err '系统代理未开启，无法自动获取代理地址'
            return
        }
    }
    if ($Enable -and ($Url -notmatch '^https?://[^/:]+:\d+')) {
        Write-Err "代理地址格式无效: $Url"
        return
    }

    Copy-Item -LiteralPath $CockpitConfig -Destination "$CockpitConfig.bak" -Force
    Write-Ok "已备份: $CockpitConfig.bak"

    $running = @(Get-Process -Name 'cockpit-tools', 'cockpit-cliproxy' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
        Write-Ok "已关闭 $($running.Count) 个 Cockpit 进程（防止旧值覆盖）"
    }

    try {
        $cfg = Get-Content $CockpitConfig -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfg.global_proxy_enabled = $Enable
        if ($Enable) {
            $cfg.global_proxy_url = $Url
            if (-not $cfg.global_proxy_no_proxy) {
                $cfg.global_proxy_no_proxy = '127.0.0.1,localhost,::1'
            }
        } else {
            $cfg.global_proxy_url = ''
        }
        Write-Utf8NoBom $CockpitConfig ($cfg | ConvertTo-Json -Depth 20)
        if ($Enable) {
            Write-Ok 'global_proxy_enabled = true'
            Write-Ok "global_proxy_url     = $Url"
        } else {
            Write-Ok 'global_proxy_enabled = false'
        }
        Write-Info '重新启动 Cockpit 后生效'
    } catch {
        Write-Err "写入失败: $($_.Exception.Message)"
    }
}

function Start-Antigravity {
    Write-Title '启动 Antigravity'
    if (Test-Path $LauncherCmd) {
        Start-Process -FilePath $LauncherCmd
        Write-Ok '已通过代理启动器启动'
        return
    }

    $ag = Find-Antigravity
    if (-not $ag) {
        Write-Err '未找到 Antigravity.exe'
        return
    }

    $sp = Get-SystemProxy
    if ($sp.Url) {
        $env:HTTP_PROXY = $sp.Url
        $env:HTTPS_PROXY = $sp.Url
        $env:ALL_PROXY = ($sp.Url -replace '^http', 'socks5')
        $env:NO_PROXY = 'localhost,127.0.0.1,::1'
    }
    Start-Process -FilePath $ag
    if ($sp.Url) {
        Write-Ok "已启动（进程级代理 $($sp.Url)）"
    } else {
        Write-Warn '已启动，但未检测到系统代理'
    }
}

function Start-Cockpit {
    Write-Title '启动 Cockpit Tools'
    $exe = Find-CockpitExe
    if (-not $exe) {
        Write-Err '未找到 cockpit-tools.exe，请从开始菜单启动一次'
        return
    }
    Start-Process -FilePath $exe
    Write-Ok "已启动: $exe"
}

function Invoke-Fix {
    Write-Title '一键修复'
    $sp = Get-SystemProxy
    if (-not $sp.Url) {
        Write-Err '系统代理未开启，请先在 Clash 等客户端开启系统代理'
        return
    }
    Write-Info "检测到系统代理: $($sp.Url)"
    Set-CockpitProxy -Enable $true -Url $sp.Url
    Install-Launcher -Port $sp.Port
    Install-CodexProxy -Port $sp.Port
    Write-Ok '一键修复完成'
    Write-Info '请重启 Cockpit，再从 Cockpit 切换账号启动 Antigravity'
}

function Read-ProxyPort {
    $sp = Get-SystemProxy
    $defaultPort = 7897
    if ($sp.Port -gt 0) { $defaultPort = $sp.Port }
    $inputPort = Read-Host "   代理端口 [$defaultPort]"
    if (-not $inputPort) { return $defaultPort }
    if ($inputPort -match '^\d+$') { return [int]$inputPort }
    Write-Err '端口必须是数字'
    return 0
}

# ------------------------------------------------------------
# 主程序
# ------------------------------------------------------------
if ($Mode -eq 'status') {
    Show-Status
    exit 0
}
if ($Mode -eq 'fix') {
    Invoke-Fix
    exit 0
}

$Quit = $false
while (-not $Quit) {
    Clear-Host
    Write-Host ''
    Write-Host '  ============================================' -ForegroundColor Cyan
    Write-Host '    Autonomous Execution 本地客户端' -ForegroundColor Cyan
    Write-Host '    Antigravity / Gemini 配置工具' -ForegroundColor DarkGray
    Write-Host '  ============================================' -ForegroundColor Cyan
    Show-Status
    Write-Host ''
    Write-Host '   1. 注入全局自主规则'
    Write-Host '   2. 注入规则到指定工作区'
    Write-Host '   3. 安装 / 更新 Antigravity 代理启动器'
    Write-Host '   4. 卸载代理启动器'
    Write-Host '   5. 开启 Cockpit 代理注入'
    Write-Host '   6. 关闭 Cockpit 代理注入'
    Write-Host '   7. 启动 Antigravity'
    Write-Host '   8. 启动 Cockpit Tools'
    Write-Host '   9. 一键修复（Cockpit 代理 + Antigravity / Codex 启动器）'
    Write-Host '  10. 安装 / 更新 Codex 代理启动器'
    Write-Host '  11. 卸载 Codex 代理启动器'
    Write-Host '   0. 退出'
    Write-Host ''
    $choice = Read-Host '   请选择 [0-9 / 10 / 11]'

    switch ($choice) {
        '1' {
            Install-Rules
        }
        '2' {
            $ws = Read-Host '   工作区目录（例如 D:\my-project）'
            if ($ws -and (Test-Path -LiteralPath $ws)) {
                Install-Rules $ws
            } else {
                Write-Err '目录不存在'
            }
        }
        '3' {
            $port = Read-ProxyPort
            if ($port -gt 0) { Install-Launcher -Port $port }
        }
        '4' {
            $confirm = Read-Host '   确定卸载并恢复快捷方式？(y/N)'
            if ($confirm -match '^[yY]') { Uninstall-Launcher }
        }
        '5' {
            $sp = Get-SystemProxy
            if ($sp.Url) {
                Set-CockpitProxy -Enable $true -Url $sp.Url
            } else {
                $manual = Read-Host '   代理地址（例如 http://127.0.0.1:7897）'
                if ($manual) { Set-CockpitProxy -Enable $true -Url $manual }
            }
        }
        '6' {
            Set-CockpitProxy -Enable $false
        }
        '7' {
            Start-Antigravity
        }
        '8' {
            Start-Cockpit
        }
        '9' {
            Invoke-Fix
        }
        '10' {
            $port = Read-ProxyPort
            if ($port -gt 0) { Install-CodexProxy -Port $port }
        }
        '11' {
            Uninstall-CodexProxy
        }
        '0' {
            $Quit = $true
        }
        default {
            Write-Warn '无效选择，请输入 0-9、10 或 11'
        }
    }

    if (-not $Quit) {
        Write-Host ''
        Read-Host '   按回车返回菜单' | Out-Null
    }
}
