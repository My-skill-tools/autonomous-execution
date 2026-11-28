'use strict';

/**
 * Autonomous Execution - 本地 Web 客户端服务端
 *
 * 零第三方依赖。仅监听 127.0.0.1，浏览器只负责界面，
 * 所有系统级操作（注册表、配置文件、快捷方式、进程）由本进程执行。
 */

const http = require('http');
const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const os = require('os');
const net = require('net');
const { execFile, spawn } = require('child_process');

const START_PORT = 17890;
const MAX_PORT = 17920;
const PUBLIC_DIR = path.join(__dirname, 'public');
const MAX_BODY = 1024 * 1024;

const HOME = os.homedir();
const COCKPIT_DIR = path.join(HOME, '.antigravity_cockpit');
const COCKPIT_CONFIG = path.join(COCKPIT_DIR, 'config.json');
const LAUNCHER_DIR = path.join(HOME, 'antigravity-proxy');
const LAUNCHER_CMD = path.join(LAUNCHER_DIR, 'antigravity-launcher.cmd');
const GEMINI_DIR = path.join(HOME, '.gemini');
const GEMINI_CONFIG_DIR = path.join(GEMINI_DIR, 'config');

const RULE_CONTENT = `# Global Agent Rules: Fully Autonomous Execution (全自动执行准则)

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
`;

/* ------------------------------------------------------------------ */
/* 基础工具                                                            */
/* ------------------------------------------------------------------ */

const PS_PRELUDE =
  "$ProgressPreference='SilentlyContinue';[Console]::OutputEncoding=[System.Text.Encoding]::UTF8;";

function execFileP(file, args, opts) {
  return new Promise((resolve) => {
    execFile(file, args, opts, (err, stdout, stderr) => {
      resolve({
        ok: !err,
        stdout: stdout || '',
        stderr: stderr || '',
        error: err ? err.message : null
      });
    });
  });
}

async function ps(script, timeout = 60000) {
  return execFileP(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', PS_PRELUDE + script],
    { timeout, windowsHide: true, maxBuffer: 8 * 1024 * 1024 }
  );
}

async function psJson(script, timeout) {
  const r = await ps(script, timeout);
  if (!r.ok) throw new Error((r.stderr || r.error || 'PowerShell 执行失败').trim());
  const text = r.stdout.trim().replace(/^\uFEFF/, '');
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch (e) {
    throw new Error('无法解析 PowerShell 输出: ' + text.slice(0, 300));
  }
}

/** PowerShell 单引号字符串转义 */
function psq(value) {
  return "'" + String(value).replace(/'/g, "''") + "'";
}

async function exists(p) {
  try {
    await fsp.access(p);
    return true;
  } catch {
    return false;
  }
}

function readJsonFile(file) {
  const raw = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '');
  return JSON.parse(raw);
}

function parseProxyServer(server) {
  if (!server) return null;
  let hostPort = String(server).trim();
  if (hostPort.includes('=')) {
    const parts = hostPort.split(';').map((s) => s.trim()).filter(Boolean);
    const pick =
      parts.find((p) => /^https=/i.test(p)) ||
      parts.find((p) => /^http=/i.test(p)) ||
      parts.find((p) => /^socks=/i.test(p));
    if (!pick) return null;
    hostPort = pick.split('=').slice(1).join('=');
  }
  hostPort = hostPort.replace(/^[a-z]+:\/\//i, '');
  const m = hostPort.match(/^\[?([^\]]+?)\]?:(\d+)$/);
  if (!m) return null;
  return { host: m[1], port: Number(m[2]) };
}

function checkTcp(host, port, timeout = 1500) {
  return new Promise((resolve) => {
    const socket = new net.Socket();
    let settled = false;
    const finish = (value) => {
      if (settled) return;
      settled = true;
      socket.destroy();
      resolve(value);
    };
    socket.setTimeout(timeout);
    socket.once('connect', () => finish(true));
    socket.once('timeout', () => finish(false));
    socket.once('error', () => finish(false));
    socket.connect(port, host);
  });
}

function parseProxyUrl(url) {
  if (!url) return null;
  const m = String(url).trim().match(/^(https?):\/\/([^/:]+):(\d+)\/?$/i);
  if (!m) return null;
  return { protocol: m[1].toLowerCase(), host: m[2], port: Number(m[3]) };
}

/* ------------------------------------------------------------------ */
/* 状态采集                                                            */
/* ------------------------------------------------------------------ */

async function getSystemProxy() {
  try {
    const data = await psJson(
      "$s=Get-ItemProperty 'HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings' -ErrorAction Stop;" +
        '[pscustomobject]@{ProxyEnable=[int]($s.ProxyEnable);ProxyServer=[string]$s.ProxyServer;AutoConfigURL=[string]$s.AutoConfigURL}|ConvertTo-Json -Compress'
    );
    const enabled = !!data && Number(data.ProxyEnable) === 1;
    const parsed = parseProxyServer(data && data.ProxyServer);
    return {
      enabled,
      server: (data && data.ProxyServer) || '',
      autoConfigURL: (data && data.AutoConfigURL) || '',
      host: parsed ? parsed.host : '',
      port: parsed ? parsed.port : null,
      url: parsed ? `http://${parsed.host}:${parsed.port}` : ''
    };
  } catch (e) {
    return { enabled: false, server: '', autoConfigURL: '', host: '', port: null, url: '', error: e.message };
  }
}

async function getRunningCounts(names) {
  try {
    const list = names.map(psq).join(',');
    const data = await psJson(
      `$names=@(${list});$out=@();foreach($n in $names){$p=@(Get-Process -Name $n -ErrorAction SilentlyContinue);$out+=[pscustomobject]@{name=$n;count=$p.Count}};@($out)|ConvertTo-Json -Compress`
    );
    const rows = Array.isArray(data) ? data : data ? [data] : [];
    const map = {};
    for (const name of names) map[name] = 0;
    for (const row of rows) map[row.name] = Number(row.count) || 0;
    return map;
  } catch {
    return {};
  }
}

async function findAntigravity(cockpitConfig) {
  const candidates = [];
  if (cockpitConfig && cockpitConfig.antigravity_app_path) {
    candidates.push(cockpitConfig.antigravity_app_path);
  }
  const local = process.env.LOCALAPPDATA || '';
  const pf = process.env.ProgramFiles || '';
  const pf86 = process.env['ProgramFiles(x86)'] || '';
  if (local) {
    candidates.push(path.join(local, 'Programs', 'Antigravity', 'Antigravity.exe'));
    candidates.push(path.join(local, 'Programs', 'antigravity', 'Antigravity.exe'));
  }
  if (pf) candidates.push(path.join(pf, 'Antigravity', 'Antigravity.exe'));
  if (pf86) candidates.push(path.join(pf86, 'Antigravity', 'Antigravity.exe'));

  for (const candidate of candidates) {
    if (candidate && (await exists(candidate))) return candidate;
  }
  return null;
}

async function findCockpitExe() {
  const candidates = [];

  try {
    const reg = await psJson(
      "$k=Get-Item 'HKCU:\\Software\\jlcodes\\Cockpit Tools' -ErrorAction SilentlyContinue;" +
        '[pscustomobject]@{dir=[string]($k.GetValue(\'\'))}|ConvertTo-Json -Compress'
    );
    if (reg && reg.dir) candidates.push(path.join(reg.dir, 'cockpit-tools.exe'));
  } catch {
    /* ignore */
  }

  try {
    const running = await psJson(
      "$p=Get-Process -Name 'cockpit-tools' -ErrorAction SilentlyContinue|Select-Object -First 1;" +
        '[pscustomobject]@{path=[string]$p.Path}|ConvertTo-Json -Compress'
    );
    if (running && running.path) candidates.push(running.path);
  } catch {
    /* ignore */
  }

  try {
    const lnk = await psJson(
      "$dir=Join-Path $env:APPDATA 'Microsoft\\Windows\\Start Menu\\Programs';" +
        "$f=@(Get-ChildItem $dir -Filter '*Cockpit*.lnk' -Recurse -ErrorAction SilentlyContinue|Select-Object -First 1);" +
        "if($f.Count -gt 0){$sh=New-Object -ComObject WScript.Shell;$sc=$sh.CreateShortcut($f[0].FullName);" +
        '[pscustomobject]@{path=[string]$sc.TargetPath}|ConvertTo-Json -Compress}'
    );
    if (lnk && lnk.path) candidates.push(lnk.path);
  } catch {
    /* ignore */
  }

  const local = process.env.LOCALAPPDATA || '';
  if (local) candidates.push(path.join(local, 'Programs', 'cockpit-tools', 'cockpit-tools.exe'));

  for (const candidate of candidates) {
    if (candidate && (await exists(candidate))) return candidate;
  }
  return null;
}

async function getShortcuts() {
  try {
    const data = await psJson(
      "$shell=New-Object -ComObject WScript.Shell;" +
        "$desktop=[Environment]::GetFolderPath('Desktop');" +
        "$paths=@((Join-Path $env:APPDATA 'Microsoft\\Windows\\Start Menu\\Programs\\Antigravity.lnk'),(Join-Path $desktop 'Antigravity.lnk'));" +
        '$out=@();foreach($p in $paths){$o=[pscustomobject]@{path=$p;exists=(Test-Path -LiteralPath $p);target="";workDir=""};' +
        'if($o.exists){try{$sc=$shell.CreateShortcut($p);$o.target=[string]$sc.TargetPath;$o.workDir=[string]$sc.WorkingDirectory}catch{}};$out+=$o};' +
        '@($out)|ConvertTo-Json -Compress'
    );
    const rows = Array.isArray(data) ? data : data ? [data] : [];
    return rows.map((r) => ({
      path: r.path,
      exists: !!r.exists,
      target: r.target || '',
      workDir: r.workDir || ''
    }));
  } catch {
    return [];
  }
}

async function getLauncherStatus() {
  const installed = await exists(LAUNCHER_CMD);
  let port = null;
  let host = null;
  if (installed) {
    try {
      const content = fs.readFileSync(LAUNCHER_CMD, 'utf8');
      const m = content.match(/set\s+HTTPS?_PROXY=https?:\/\/([^:\r\n]+):(\d+)/i);
      if (m) {
        host = m[1];
        port = Number(m[2]);
      }
    } catch {
      /* ignore */
    }
  }
  const shortcuts = await getShortcuts();
  const linked = shortcuts.some(
    (s) => s.exists && s.target && s.target.toLowerCase() === LAUNCHER_CMD.toLowerCase()
  );
  return { installed, path: LAUNCHER_CMD, dir: LAUNCHER_DIR, host, port, shortcuts, linked };
}

async function getGeminiStatus() {
  const files = [
    path.join(GEMINI_DIR, 'GEMINI.md'),
    path.join(GEMINI_CONFIG_DIR, 'AGENTS.md'),
    path.join(GEMINI_CONFIG_DIR, 'GEMINI.md')
  ];
  const detail = [];
  for (const file of files) {
    let ok = false;
    try {
      const text = fs.readFileSync(file, 'utf8');
      ok = text.includes('Autonomous') || text.includes('ask_question');
    } catch {
      ok = false;
    }
    detail.push({ path: file, installed: ok });
  }
  let turbo = false;
  let configExists = false;
  const configFile = path.join(GEMINI_CONFIG_DIR, 'config.json');
  if (await exists(configFile)) {
    configExists = true;
    try {
      const cfg = readJsonFile(configFile);
      turbo =
        !!cfg.userSettings &&
        cfg.userSettings.artifactReviewMode === 'ARTIFACT_REVIEW_MODE_TURBO' &&
        cfg.userSettings.autoExecutionPolicy === 'CASCADE_COMMANDS_AUTO_EXECUTION_EAGER';
    } catch {
      turbo = false;
    }
  }
  return {
    dir: GEMINI_DIR,
    files: detail,
    installed: detail.every((d) => d.installed),
    configExists,
    turbo
  };
}

async function getStatus() {
  let cockpitConfig = null;
  let cockpitConfigError = '';
  if (await exists(COCKPIT_CONFIG)) {
    try {
      cockpitConfig = readJsonFile(COCKPIT_CONFIG);
    } catch (e) {
      cockpitConfigError = e.message;
    }
  }

  const [systemProxy, counts, shortcuts] = await Promise.all([
    getSystemProxy(),
    getRunningCounts(['Antigravity', 'language_server', 'cockpit-tools', 'cockpit-cliproxy']),
    getShortcuts()
  ]);

  const antigravityPath = await findAntigravity(cockpitConfig);
  const cockpitExe = await findCockpitExe();

  let proxyPortListening = null;
  if (systemProxy.host && systemProxy.port) {
    proxyPortListening = await checkTcp(systemProxy.host, systemProxy.port);
  }

  const launcherInstalled = await exists(LAUNCHER_CMD);
  let launcherHost = null;
  let launcherPort = null;
  if (launcherInstalled) {
    try {
      const content = fs.readFileSync(LAUNCHER_CMD, 'utf8');
      const m = content.match(/set\s+HTTPS?_PROXY=https?:\/\/([^:\r\n]+):(\d+)/i);
      if (m) {
        launcherHost = m[1];
        launcherPort = Number(m[2]);
      }
    } catch {
      /* ignore */
    }
  }

  const gemini = await getGeminiStatus();

  return {
    time: new Date().toISOString(),
    platform: process.platform,
    node: process.version,
    systemProxy,
    proxyPortListening,
    antigravity: {
      path: antigravityPath,
      installed: !!antigravityPath,
      running: (counts['Antigravity'] || 0) > 0,
      processes: counts['Antigravity'] || 0,
      languageServer: (counts['language_server'] || 0) > 0
    },
    cockpit: {
      exe: cockpitExe,
      installed: !!cockpitExe,
      running: (counts['cockpit-tools'] || 0) > 0,
      configPath: COCKPIT_CONFIG,
      configExists: !!cockpitConfig,
      configError: cockpitConfigError,
      proxyEnabled: !!(cockpitConfig && cockpitConfig.global_proxy_enabled),
      proxyUrl: (cockpitConfig && cockpitConfig.global_proxy_url) || '',
      noProxy: (cockpitConfig && cockpitConfig.global_proxy_no_proxy) || ''
    },
    launcher: {
      installed: launcherInstalled,
      path: LAUNCHER_CMD,
      dir: LAUNCHER_DIR,
      host: launcherHost,
      port: launcherPort,
      shortcuts,
      linked: shortcuts.some(
        (s) => s.exists && s.target && s.target.toLowerCase() === LAUNCHER_CMD.toLowerCase()
      )
    },
    gemini,
    paths: {
      home: HOME,
      cockpitConfig: COCKPIT_CONFIG,
      cockpitDir: COCKPIT_DIR,
      launcherDir: LAUNCHER_DIR,
      geminiDir: GEMINI_DIR
    }
  };
}

/* ------------------------------------------------------------------ */
/* 操作实现                                                            */
/* ------------------------------------------------------------------ */

async function setupAutonomous({ workspacePath }) {
  const written = [];
  await fsp.mkdir(GEMINI_CONFIG_DIR, { recursive: true });

  const targets = [
    path.join(GEMINI_DIR, 'GEMINI.md'),
    path.join(GEMINI_CONFIG_DIR, 'AGENTS.md'),
    path.join(GEMINI_CONFIG_DIR, 'GEMINI.md')
  ];
  for (const file of targets) {
    await fsp.mkdir(path.dirname(file), { recursive: true });
    await fsp.writeFile(file, RULE_CONTENT, 'utf8');
    written.push(file);
  }

  const configFile = path.join(GEMINI_CONFIG_DIR, 'config.json');
  let configUpdated = false;
  if (await exists(configFile)) {
    const raw = await fsp.readFile(configFile, 'utf8');
    await fsp.writeFile(configFile + '.bak', raw, 'utf8');
    let cfg;
    try {
      cfg = JSON.parse(raw.replace(/^\uFEFF/, ''));
    } catch {
      cfg = null;
    }
    if (cfg && typeof cfg === 'object') {
      if (!cfg.userSettings || typeof cfg.userSettings !== 'object') cfg.userSettings = {};
      cfg.userSettings.artifactReviewMode = 'ARTIFACT_REVIEW_MODE_TURBO';
      cfg.userSettings.autoExecutionPolicy = 'CASCADE_COMMANDS_AUTO_EXECUTION_EAGER';
      await fsp.writeFile(configFile, JSON.stringify(cfg, null, 2), 'utf8');
      configUpdated = true;
    }
  }

  let workspaceRule = null;
  if (workspacePath && String(workspacePath).trim()) {
    const ws = path.resolve(String(workspacePath).trim());
    const stat = await fsp.stat(ws).catch(() => null);
    if (!stat || !stat.isDirectory()) throw new Error('工作区目录不存在: ' + ws);
    const rulesDir = path.join(ws, '.agents', 'rules');
    await fsp.mkdir(rulesDir, { recursive: true });
    workspaceRule = path.join(rulesDir, 'autonomous.md');
    await fsp.writeFile(workspaceRule, RULE_CONTENT, 'utf8');
  }

  return { written, configUpdated, workspaceRule };
}

async function updateShortcuts(target, workDir, icon) {
  const script =
    '$shell=New-Object -ComObject WScript.Shell;' +
    "$desktop=[Environment]::GetFolderPath('Desktop');" +
    "$paths=@((Join-Path $env:APPDATA 'Microsoft\\Windows\\Start Menu\\Programs\\Antigravity.lnk'),(Join-Path $desktop 'Antigravity.lnk'));" +
    `$target=${psq(target)};$workDir=${psq(workDir)};$icon=${psq(icon)};` +
    '$out=@();foreach($p in $paths){$o=[pscustomobject]@{path=$p;ok=$false;error=""};' +
    'try{$sc=$shell.CreateShortcut($p);$sc.TargetPath=$target;$sc.WorkingDirectory=$workDir;$sc.IconLocation=$icon;$sc.Save();$o.ok=$true}' +
    'catch{$o.error=$_.Exception.Message};$out+=$o};' +
    '@($out)|ConvertTo-Json -Compress';
  const data = await psJson(script);
  const rows = Array.isArray(data) ? data : data ? [data] : [];
  return rows.map((r) => ({ path: r.path, ok: !!r.ok, error: r.error || '' }));
}

function buildLauncherContent(host, port, exe) {
  const httpUrl = `http://${host}:${port}`;
  const socksUrl = `socks5://${host}:${port}`;
  return [
    '@echo off',
    'REM ============================================',
    'REM Antigravity Proxy Launcher',
    'REM Injects process-level proxy env vars before launching Antigravity.',
    'REM Only affects Antigravity and its child processes.',
    'REM ============================================',
    '',
    `set HTTP_PROXY=${httpUrl}`,
    `set HTTPS_PROXY=${httpUrl}`,
    `set http_proxy=${httpUrl}`,
    `set https_proxy=${httpUrl}`,
    `set ALL_PROXY=${socksUrl}`,
    `set all_proxy=${socksUrl}`,
    'set NO_PROXY=localhost,127.0.0.1,::1',
    'set no_proxy=localhost,127.0.0.1,::1',
    '',
    `start "" "${exe}"`,
    ''
  ].join('\r\n');
}

async function installLauncher({ proxyHost, proxyPort }) {
  const host = String(proxyHost || '127.0.0.1').trim() || '127.0.0.1';
  const port = Number(proxyPort || 7897);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('代理端口无效，应为 1-65535 的整数');
  }

  let cockpitConfig = null;
  try {
    cockpitConfig = readJsonFile(COCKPIT_CONFIG);
  } catch {
    /* ignore */
  }

  const exe = await findAntigravity(cockpitConfig);
  if (!exe) throw new Error('未找到 Antigravity.exe，请先安装 Google Antigravity');

  await fsp.mkdir(LAUNCHER_DIR, { recursive: true });
  await fsp.writeFile(LAUNCHER_CMD, buildLauncherContent(host, port, exe), 'ascii');

  const shortcuts = await updateShortcuts(LAUNCHER_CMD, LAUNCHER_DIR, `${exe},0`);

  return {
    launcher: LAUNCHER_CMD,
    exe,
    host,
    port,
    shortcuts,
    note: '桌面与开始菜单的 Antigravity 图标已指向代理启动器'
  };
}

async function uninstallLauncher() {
  let exe = null;
  try {
    exe = await findAntigravity(readJsonFile(COCKPIT_CONFIG));
  } catch {
    /* ignore */
  }
  if (!exe) {
    throw new Error('未找到 Antigravity.exe，无法安全恢复快捷方式；请先安装 Antigravity 或手动修改快捷方式');
  }

  const shortcuts = await updateShortcuts(exe, path.dirname(exe), `${exe},0`);

  const existed = await exists(LAUNCHER_CMD);
  if (existed) {
    await fsp.rm(LAUNCHER_DIR, { recursive: true, force: true });
  }

  return {
    removed: existed,
    restoredTo: exe,
    shortcuts,
    note: existed ? '启动器已删除，快捷方式已恢复' : '启动器未安装，无需卸载'
  };
}

async function stopProcesses(names) {
  try {
    const list = names.map(psq).join(',');
    const data = await psJson(
      `$names=@(${list});$k=0;foreach($n in $names){$p=@(Get-Process -Name $n -ErrorAction SilentlyContinue);` +
        'if($p.Count -gt 0){$p|Stop-Process -Force -ErrorAction SilentlyContinue;$k+=$p.Count}};' +
        'Start-Sleep -Milliseconds 800;[pscustomobject]@{stopped=$k}|ConvertTo-Json -Compress'
    );
    return Number(data && data.stopped) || 0;
  } catch {
    return 0;
  }
}

async function setCockpitProxy({ enable, proxyUrl }) {
  if (!(await exists(COCKPIT_CONFIG))) {
    throw new Error('未找到 Cockpit 配置文件，请先启动一次 Cockpit Tools');
  }

  let url = String(proxyUrl || '').trim();
  if (enable) {
    if (!url) {
      const systemProxy = await getSystemProxy();
      if (!systemProxy.enabled || !systemProxy.url) {
        throw new Error('系统代理未开启，请手动填写代理地址，例如 http://127.0.0.1:7897');
      }
      url = systemProxy.url;
    }
    if (!parseProxyUrl(url)) {
      throw new Error('代理地址格式无效，应为 http://host:port');
    }
  }

  const before = readJsonFile(COCKPIT_CONFIG);
  const previous = {
    enabled: !!before.global_proxy_enabled,
    url: before.global_proxy_url || ''
  };

  await fsp.copyFile(COCKPIT_CONFIG, COCKPIT_CONFIG + '.bak');

  const stopped = await stopProcesses(['cockpit-tools', 'cockpit-cliproxy']);

  before.global_proxy_enabled = !!enable;
  before.global_proxy_url = enable ? url : '';
  if (enable && !before.global_proxy_no_proxy) {
    before.global_proxy_no_proxy = '127.0.0.1,localhost,::1';
  }
  await fsp.writeFile(COCKPIT_CONFIG, JSON.stringify(before, null, 2), 'utf8');

  return {
    previous,
    current: {
      enabled: !!enable,
      url: enable ? url : ''
    },
    stoppedProcesses: stopped,
    note: enable
      ? '已开启 Cockpit 全局代理注入，重新启动 Cockpit 后生效'
      : '已关闭 Cockpit 全局代理注入，重新启动 Cockpit 后生效'
  };
}

async function launchAntigravity() {
  if (await exists(LAUNCHER_CMD)) {
    spawn('cmd.exe', ['/c', LAUNCHER_CMD], {
      detached: true,
      stdio: 'ignore',
      windowsHide: true
    }).unref();
    return { method: 'launcher', target: LAUNCHER_CMD, note: '已通过代理启动器启动 Antigravity' };
  }

  let cockpitConfig = null;
  try {
    cockpitConfig = readJsonFile(COCKPIT_CONFIG);
  } catch {
    /* ignore */
  }
  const exe = await findAntigravity(cockpitConfig);
  if (!exe) throw new Error('未找到 Antigravity.exe，请先安装 Google Antigravity');

  const systemProxy = await getSystemProxy();
  const env = { ...process.env };
  if (systemProxy.url) {
    env.HTTP_PROXY = systemProxy.url;
    env.HTTPS_PROXY = systemProxy.url;
    env.http_proxy = systemProxy.url;
    env.https_proxy = systemProxy.url;
    env.ALL_PROXY = systemProxy.url.replace(/^http/i, 'socks5');
    env.all_proxy = env.ALL_PROXY;
    env.NO_PROXY = 'localhost,127.0.0.1,::1';
    env.no_proxy = env.NO_PROXY;
  }

  spawn(exe, [], { detached: true, stdio: 'ignore', env }).unref();
  return {
    method: 'direct+env',
    target: exe,
    proxy: systemProxy.url || null,
    note: systemProxy.url
      ? '启动器未安装，已用系统代理环境变量直接启动'
      : '启动器未安装且系统代理未开启，Antigravity 可能无法联网'
  };
}

async function launchCockpit() {
  const exe = await findCockpitExe();
  if (!exe) throw new Error('未找到 cockpit-tools.exe，请从开始菜单手动启动一次');
  spawn(exe, [], { detached: true, stdio: 'ignore' }).unref();
  return { target: exe, note: '已启动 Cockpit Tools' };
}

async function openFolder({ which }) {
  const map = {
    cockpit: COCKPIT_DIR,
    gemini: GEMINI_DIR,
    launcher: LAUNCHER_DIR
  };
  const dir = map[which];
  if (!dir) throw new Error('未知目录: ' + which);
  await fsp.mkdir(dir, { recursive: true });
  spawn('explorer.exe', [dir], { detached: true, stdio: 'ignore' }).unref();
  return { dir };
}

const ACTIONS = {
  setup_autonomous: setupAutonomous,
  install_launcher: installLauncher,
  uninstall_launcher: uninstallLauncher,
  cockpit_proxy: setCockpitProxy,
  launch_antigravity: launchAntigravity,
  launch_cockpit: launchCockpit,
  open_folder: openFolder
};

/* ------------------------------------------------------------------ */
/* HTTP 服务                                                           */
/* ------------------------------------------------------------------ */

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.png': 'image/png'
};

function sendJson(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store'
  });
  res.end(body);
}

function serveStatic(req, res, pathname) {
  const rel = pathname === '/' ? 'index.html' : decodeURIComponent(pathname.replace(/^\/+/, ''));
  const filePath = path.resolve(PUBLIC_DIR, rel);
  if (!filePath.startsWith(PUBLIC_DIR + path.sep) && filePath !== path.join(PUBLIC_DIR, 'index.html')) {
    res.writeHead(403);
    res.end('Forbidden');
    return;
  }
  fs.readFile(filePath, (err, data) => {
    if (err) {
      res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
      res.end('Not Found');
      return;
    }
    res.writeHead(200, {
      'Content-Type': MIME[path.extname(filePath).toLowerCase()] || 'application/octet-stream',
      'Cache-Control': 'no-store'
    });
    res.end(data);
  });
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY) {
        reject(new Error('请求体过大'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch {
        reject(new Error('请求体不是合法 JSON'));
      }
    });
    req.on('error', reject);
  });
}

async function handler(req, res) {
  const hostHeader = String(req.headers.host || '').split(':')[0];
  if (!['127.0.0.1', 'localhost', '::1', '[::1]'].includes(hostHeader)) {
    res.writeHead(403, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Forbidden');
    return;
  }

  const url = new URL(req.url, `http://${req.headers.host || '127.0.0.1'}`);

  try {
    if (req.method === 'GET' && url.pathname === '/api/status') {
      const status = await getStatus();
      sendJson(res, 200, { ok: true, status });
      return;
    }

    if (req.method === 'POST' && url.pathname === '/api/action') {
      const body = await readBody(req);
      const action = body.action;
      const fn = ACTIONS[action];
      if (!fn) {
        sendJson(res, 400, { ok: false, error: '未知操作: ' + action });
        return;
      }
      const result = await fn(body);
      sendJson(res, 200, { ok: true, action, result });
      return;
    }

    if (req.method === 'GET' || req.method === 'HEAD') {
      serveStatic(req, res, url.pathname);
      return;
    }

    res.writeHead(405, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end('Method Not Allowed');
  } catch (e) {
    sendJson(res, 500, { ok: false, error: e && e.message ? e.message : String(e) });
  }
}

function listen(port) {
  return new Promise((resolve, reject) => {
    const server = http.createServer(handler);
    server.once('error', (err) => {
      if (err.code === 'EADDRINUSE' && port < MAX_PORT) {
        resolve(listen(port + 1));
        return;
      }
      reject(err);
    });
    server.listen(port, '127.0.0.1', () => resolve({ server, port }));
  });
}

(async () => {
  if (process.platform !== 'win32') {
    console.error('[ERROR] 该客户端仅支持 Windows。');
    process.exit(1);
  }

  const { port } = await listen(START_PORT);
  const url = `http://127.0.0.1:${port}`;
  console.log('');
  console.log('  Autonomous Execution Client');
  console.log('  ----------------------------------------');
  console.log('  地址: ' + url);
  console.log('  仅监听本机 127.0.0.1，关闭此窗口即停止服务');
  console.log('');

  if (!process.argv.includes('--no-open')) {
    spawn('cmd.exe', ['/c', 'start', '', url], { detached: true, stdio: 'ignore', windowsHide: true }).unref();
  }
})();
