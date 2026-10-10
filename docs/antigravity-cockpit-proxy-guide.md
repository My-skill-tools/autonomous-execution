# Antigravity + Cockpit Tools 代理排查与修复方案

> 场景：中国大陆网络环境下，Clash 使用「系统代理」模式，从 **Cockpit Tools** 切换账号启动 Antigravity 时无法进入（登录/初始化卡死，`language_server` 连不上 Google API）。

---

## 1. 根因分析

### 1.1 为什么系统代理对 Antigravity 部分失效

Antigravity 由两部分组成：

| 组件 | 技术栈 | 是否读取 Windows 系统代理 |
| --- | --- | --- |
| 前端 | Electron (Chromium) | 是，自动读取系统代理 |
| 后端 `language_server.exe` | Go 编译 | **否，只识别 `HTTP_PROXY` / `HTTPS_PROXY` 环境变量** |

Clash 开启「系统代理」模式后，只写入了 Windows 系统代理设置（注册表），Antigravity 的 Electron 前端能连通，但 Go 后端的 `language_server.exe` 不认系统代理，直接连接 Google API 超时失败，导致整个应用进不去。

### 1.2 为什么 Cockpit Tools 启动时连「快捷方式启动器」也绕过了

仓库自带的 `install-antigravity-proxy.ps1` 通过**修改快捷方式**实现代理注入，只对「双击桌面/开始菜单图标」的启动链路有效。

Cockpit Tools 是直接以 `Antigravity.exe` 完整路径 **spawn 子进程**（不经过快捷方式），因此启动器对该链路完全无效：

```
cockpit-tools.exe
└── Antigravity.exe            ← Cockpit 直接拉起，无代理环境变量
    └── language_server.exe    ← 继承无代理环境，连不上 Google API
```

> 注意：Cockpit 自身（Tauri/Rust + WebView2）会读取系统代理，所以 Cockpit 的配额刷新等请求正常（200 OK），容易造成「Cockpit 正常但 Antigravity 进不去」的假象。

---

## 2. 排查步骤（可复现）

### 2.1 确认系统代理状态

```powershell
Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" |
    Select-Object ProxyEnable, ProxyServer
```

### 2.2 自动检测系统代理端口

不同代理客户端的默认端口不一样，建议直接从系统代理设置里读取：

```powershell
$ie = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
if ($ie.ProxyEnable) {
    $proxy = $ie.ProxyServer
    Write-Host "系统代理: $proxy"
    # 提取 host:port（兼容 "host:port" 和 "http=host:port;https=host:port" 两种格式）
    if ($proxy -match '=') {
        ($proxy -split ';' | Where-Object { $_ -match 'https=' } | ForEach-Object { ($_ -split '=',2)[1] })
    } else { $proxy }
} else { Write-Host "系统代理未开启" }
```

常见客户端默认 mixed 端口参考：

| 客户端 | 默认端口 |
| --- | --- |
| Clash Verge / Clash Verge Rev | 7897 |
| Clash for Windows | 7890 |
| 超实惠加速 | 7894 |
| V2RayN / NekoBox | 10809 (HTTP) / 10808 (SOCKS) |

### 2.3 确认代理端口监听

```powershell
# 把 7897 换成你实际的代理端口
$c = New-Object System.Net.Sockets.TcpClient
try {
    $a = $c.BeginConnect('127.0.0.1', 7897, $null, $null)
    if ($a.AsyncWaitHandle.WaitOne(1500)) { $c.EndConnect($a); 'LISTENING' }
} finally { $c.Close() }
```

### 2.4 确认 Antigravity 的启动链路（父进程链）

```powershell
Get-CimInstance Win32_Process -Filter "Name='Antigravity.exe' OR Name='language_server.exe'" |
    ForEach-Object {
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($_.ParentProcessId)"
        [PSCustomObject]@{
            Process = "$($_.Name) (PID=$($_.ProcessId))"
            Parent  = "$($parent.Name) (PID=$($_.ParentProcessId))"
            ParentCmd = $parent.CommandLine
        }
    } | Format-Table -Wrap
```

若 `Parent` 是 `cockpit-tools.exe` 且 `ParentCmd` 是裸的 `Antigravity.exe` 路径，说明走的是 Cockpit spawn 链路，快捷方式启动器无效。

### 2.5 读取运行中进程的环境变量（确认是否注入代理）

```powershell
$code = @'
using System;
using System.Runtime.InteropServices;
public static class EnvReader {
    [StructLayout(LayoutKind.Sequential)] struct UNICODE_STRING { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h, int cls, out IntPtr info, int len, out int ret);
    [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, int size, out int read);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    public static string[] ReadEnv(int pid) {
        var h = OpenProcess(0x0410, false, pid);
        if (h == IntPtr.Zero) return new string[0];
        try {
            IntPtr pebAddr; int ret;
            if (NtQueryInformationProcess(h, 0, out pebAddr, IntPtr.Size, out ret) != 0) return new string[0];
            byte[] pebBuf = new byte[IntPtr.Size * 2 + 8]; int read;
            if (!ReadProcessMemory(h, pebAddr, pebBuf, pebBuf.Length, out read)) return new string[0];
            IntPtr pbiAddr = IntPtr.Size == 8 ? (IntPtr)BitConverter.ToInt64(pebBuf, IntPtr.Size * 2 + 8) : (IntPtr)BitConverter.ToInt32(pebBuf, IntPtr.Size * 2 + 8);
            byte[] ppBuf = new byte[IntPtr.Size + 8];
            if (!ReadProcessMemory(h, pbiAddr, ppBuf, ppBuf.Length, out read)) return new string[0];
            IntPtr pprAddr = IntPtr.Size == 8 ? (IntPtr)BitConverter.ToInt64(ppBuf, IntPtr.Size) : (IntPtr)BitConverter.ToInt32(ppBuf, IntPtr.Size);
            byte[] pprBuf = new byte[4 * IntPtr.Size + 8];
            if (!ReadProcessMemory(h, pprAddr, pprBuf, pprBuf.Length, out read)) return new string[0];
            IntPtr envAddr = IntPtr.Size == 8 ? (IntPtr)BitConverter.ToInt64(pprBuf, 4 * IntPtr.Size) : (IntPtr)BitConverter.ToInt32(pprBuf, 4 * IntPtr.Size);
            byte[] buf = new byte[65536];
            if (!ReadProcessMemory(h, envAddr, buf, buf.Length, out read)) return new string[0];
            var list = new System.Collections.Generic.List<string>();
            int pos = 0;
            while (pos < read) {
                int end = pos;
                while (end < read && !(buf[end] == 0 && end + 1 < read && buf[end + 1] == 0)) end++;
                if (end >= read) break;
                string s = System.Text.Encoding.Unicode.GetString(buf, pos, end - pos);
                if (s.Length == 0) break;
                list.Add(s); pos = end + 2;
            }
            return list.ToArray();
        } finally { CloseHandle(h); }
    }
}
'@
Add-Type -TypeDefinition $code -Language CSharp
[EnvReader]::ReadEnv(19956) | Where-Object { $_ -match '(?i)proxy' }
```

返回 0 条 proxy 相关变量即实锤「未注入代理」。

---

## 3. 修复方案

### 方案 A（推荐）：开启 Cockpit Tools 全局代理注入

Cockpit Tools 内置 `cockpit-cliproxy` sidecar（Rust），可将 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` 注入到它启动的所有 IDE 子进程。开关位于 `~/.antigravity_cockpit/config.json`。

> **关于"环境变量"的澄清**：这里的注入是**进程级别**的——只在 Cockpit 拉起的子进程里设置变量，不修改系统/用户级环境变量，不影响浏览器、git、npm 等其他程序。等同于在 cmd 里敲 `set HTTP_PROXY=xxx && Antigravity.exe`，进程结束就没了。

#### 方式一：一键脚本（推荐，自动检测端口）

仓库提供 `scripts/setup-cockpit-proxy.ps1`，自动从系统代理设置读取端口并写入 Cockpit 配置，适配 Clash Verge、超实惠加速、Clash for Windows 等所有开了「系统代理」模式的客户端：

```powershell
# 自动检测系统代理端口并配置
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1

# 手动指定代理地址
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1 -ProxyUrl "http://127.0.0.1:7894"

# 回滚（关闭注入）
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1 -Disable
```

脚本会自动完成：检测系统代理 → 验证端口监听 → 备份配置 → 关闭 Cockpit → 写入配置。

#### 方式二：手动修改配置

```jsonc
// ~/.antigravity_cockpit/config.json
// 修改前
"global_proxy_enabled": false,
"global_proxy_url": "",
// 修改后（端口按实际代理客户端调整）
"global_proxy_enabled": true,
"global_proxy_url": "http://127.0.0.1:7897",
```

手动执行步骤：

```powershell
# 1. 备份配置
Copy-Item "$env:USERPROFILE\.antigravity_cockpit\config.json" `
          "$env:USERPROFILE\.antigravity_cockpit\config.json.bak" -Force

# 2. 先退出 Cockpit（防止退出时用内存旧值覆盖磁盘修改）
Stop-Process -Name "cockpit-tools","cockpit-cliproxy" -Force

# 3. 修改配置（端口 7897 换成你实际的代理端口）
$p = "$env:USERPROFILE\.antigravity_cockpit\config.json"
$cfg = Get-Content $p -Raw
$cfg = $cfg -replace '"global_proxy_enabled": false', '"global_proxy_enabled": true'
$cfg = $cfg -replace '"global_proxy_url": ""', '"global_proxy_url": "http://127.0.0.1:7897"'
Set-Content -Path $p -Value $cfg -Encoding UTF8

# 4. 重新启动 Cockpit Tools，从 Cockpit 里「启动」或「切换」Antigravity
```

**生效链路：**

```
cockpit-tools.exe
└── Antigravity.exe            ← Cockpit 注入 HTTP_PROXY/HTTPS_PROXY/ALL_PROXY
    └── language_server.exe    ← 继承代理，正常连接 Google API
```

**影响范围：** 仅 Cockpit 启动的 AI 工具（Antigravity / Codex / Trae 等），不影响浏览器、CLI 与系统其他程序。代理端口按实际 Clash 配置调整（默认 7897）。

**回滚：** 将 `global_proxy_enabled` 改回 `false`、`global_proxy_url` 改回空字符串，重启 Cockpit 即可。

### 方案 B：快捷方式代理启动器（仅适用于直接双击启动）

即仓库 `scripts/install-antigravity-proxy.ps1`。适用于「双击桌面/开始菜单图标」启动 Antigravity 的用户，**不适用于 Cockpit Tools 启动链路**（Cockpit 直接 spawn `Antigravity.exe`，不经过快捷方式）。

若两种启动方式都使用，可同时部署方案 A 与方案 B，互不冲突。

### 方案 C：用户级环境变量（不推荐）

```powershell
[Environment]::SetEnvironmentVariable('HTTP_PROXY',  'http://127.0.0.1:7897', 'User')
[Environment]::SetEnvironmentVariable('HTTPS_PROXY', 'http://127.0.0.1:7897', 'User')
[Environment]::SetEnvironmentVariable('ALL_PROXY',   'socks5://127.0.0.1:7897', 'User')
[Environment]::SetEnvironmentVariable('NO_PROXY',    'localhost,127.0.0.1,::1', 'User')
```

所有新启动的程序都会继承代理，影响全局（浏览器、git、npm 等），仅作为兜底方案。

---

## 4. 验证

1. 从 Cockpit 启动 Antigravity 后，用 **2.5 的 PEB 方法**读取新进程环境变量，应出现：
   ```
   HTTP_PROXY=http://127.0.0.1:7897
   HTTPS_PROXY=http://127.0.0.1:7897
   ```
2. 确认 `language_server.exe` 的父进程链为 `Antigravity.exe ← cockpit-tools.exe`。
3. Antigravity 界面正常进入登录/主界面，无网络错误。

---

## 5. 注意事项

- **编码：** PowerShell 5.1 读取无 BOM 的 UTF-8 脚本会按 ANSI 解码，中文注释会导致解析错乱（报 `Missing expression`）。修改 `.ps1` 后需保留/添加 UTF-8 BOM：`[System.IO.File]::WriteAllText($p, $c, (New-Object System.Text.UTF8Encoding $true))`。
- **桌面重定向：** 若桌面被重定向（如 `D:\...\Desktop`），快捷方式脚本写入 `%USERPROFILE%\Desktop` 会失败，需改用 `[Environment]::GetFolderPath('Desktop')` 获取真实桌面路径。
- **沙箱环境：** 在受限 Shell（如自动化沙箱）中启动 Cockpit 等 GUI 常驻程序会因文件写入被拦截而退出，需在正常桌面环境手动启动。
- **代理端口：** Clash Verge 默认 mixed 端口为 7897，V2Ray 等可能不同，以实际监听端口为准。
