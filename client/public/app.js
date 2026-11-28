'use strict';

const $ = (sel) => document.querySelector(sel);
const $$ = (sel) => Array.from(document.querySelectorAll(sel));

const state = {
  status: null,
  busy: false
};

/* ------------------------------------------------------------------ */
/* 通用 UI                                                             */
/* ------------------------------------------------------------------ */

function setPill(kind, text) {
  const pill = $('#connPill');
  pill.classList.remove('ok', 'bad');
  if (kind) pill.classList.add(kind);
  pill.querySelector('span').textContent = text;
}

let toastTimer = null;
function toast(message, kind) {
  const el = $('#toast');
  el.textContent = message;
  el.classList.remove('ok', 'err');
  if (kind) el.classList.add(kind);
  el.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove('show'), 4200);
}

function log(message, kind = 'info') {
  const body = $('#logBody');
  const empty = body.querySelector('.log-empty');
  if (empty) empty.remove();

  const row = document.createElement('div');
  row.className = 'log-item ' + kind;

  const time = document.createElement('span');
  time.className = 'log-time';
  time.textContent = new Date().toLocaleTimeString('zh-CN', { hour12: false });

  const text = document.createElement('span');
  text.className = 'log-text';
  text.textContent = message;

  row.append(time, text);
  body.appendChild(row);
  body.scrollTop = body.scrollHeight;
}

function setBusy(busy) {
  state.busy = busy;
  $$('button').forEach((btn) => {
    if (btn.id === 'clearLogBtn') return;
    btn.disabled = busy;
  });
}

/* ------------------------------------------------------------------ */
/* 状态渲染                                                            */
/* ------------------------------------------------------------------ */

function setStat(id, kind, value, sub) {
  const el = $('#' + id);
  el.classList.remove('ok', 'warn', 'off');
  el.classList.add(kind);
  el.querySelector('[data-field$="-value"]').textContent = value;
  el.querySelector('[data-field$="-sub"]').textContent = sub;
  el.querySelector('[data-field$="-sub"]').title = sub;
}

function setMeta(attr, key, text, kind) {
  const el = document.querySelector(`[data-${attr}="${key}"]`);
  if (!el) return;
  el.textContent = text;
  el.classList.remove('ok', 'warn', 'off');
  if (kind) el.classList.add(kind);
  el.title = text;
}

function shortPath(p, max = 46) {
  if (!p) return '--';
  return p.length > max ? p.slice(0, 18) + '…' + p.slice(-max + 19) : p;
}

function render(status) {
  state.status = status;

  const sp = status.systemProxy || {};
  if (sp.enabled && sp.url) {
    setStat('stat-proxy', 'ok', sp.url, '系统代理已开启');
  } else if (sp.enabled) {
    setStat('stat-proxy', 'warn', '已开启但无法解析', sp.server || 'ProxyServer 为空');
  } else {
    setStat('stat-proxy', 'off', '未开启', sp.server ? 'ProxyServer: ' + sp.server : '建议在 Clash 中开启系统代理');
  }

  if (sp.port) {
    if (status.proxyPortListening) {
      setStat('stat-port', 'ok', `${sp.host}:${sp.port}`, '端口正在监听');
    } else {
      setStat('stat-port', 'off', `${sp.host}:${sp.port}`, '端口未监听，请启动代理客户端');
    }
  } else {
    setStat('stat-port', 'warn', '未知', '未检测到系统代理端口');
  }

  const ag = status.antigravity || {};
  if (ag.installed) {
    const running = ag.running ? `运行中 (${ag.processes} 进程)` : '未运行';
    setStat('stat-antigravity', ag.running ? 'ok' : 'warn', '已安装', `${running} · ${shortPath(ag.path, 38)}`);
  } else {
    setStat('stat-antigravity', 'off', '未找到', '请先安装 Google Antigravity');
  }

  const ck = status.cockpit || {};
  if (!ck.configExists) {
    setStat('stat-cockpit', 'off', '无配置', '请先启动一次 Cockpit Tools');
  } else if (ck.proxyEnabled) {
    setStat('stat-cockpit', 'ok', '已开启', ck.proxyUrl || '未填写代理地址');
  } else {
    setStat('stat-cockpit', 'warn', '未开启', ck.running ? 'Cockpit 运行中' : 'Cockpit 未运行');
  }

  const ln = status.launcher || {};
  if (ln.installed) {
    const portText = ln.port ? `${ln.host || '127.0.0.1'}:${ln.port}` : '端口未知';
    setStat('stat-launcher', ln.linked ? 'ok' : 'warn', '已安装', ln.linked ? portText : `${portText} · 快捷方式未接管`);
  } else {
    setStat('stat-launcher', 'warn', '未安装', 'Antigravity 直连可能失败');
  }

  const gm = status.gemini || {};
  if (gm.installed && gm.turbo) {
    setStat('stat-rules', 'ok', '已注入', '规则 + Turbo 策略均生效');
  } else if (gm.installed) {
    setStat('stat-rules', 'warn', '规则已注入', gm.configExists ? 'Turbo 策略未开启' : '无 config.json，跳过 Turbo 策略');
  } else {
    setStat('stat-rules', 'off', '未注入', '建议写入全局规则');
  }

  const files = gm.files || [];
  setMeta('rule', 'gemini', files[0] && files[0].installed ? '已写入' : '未写入', files[0] && files[0].installed ? 'ok' : 'off');
  setMeta('rule', 'agents', files[1] && files[1].installed ? '已写入' : '未写入', files[1] && files[1].installed ? 'ok' : 'off');
  setMeta('rule', 'config-gemini', files[2] && files[2].installed ? '已写入' : '未写入', files[2] && files[2].installed ? 'ok' : 'off');
  setMeta('rule', 'turbo', gm.turbo ? '已开启' : gm.configExists ? '未开启' : '无配置文件', gm.turbo ? 'ok' : 'warn');

  setMeta('launcher', 'file', ln.installed ? shortPath(ln.path, 44) : '未创建', ln.installed ? 'ok' : 'off');
  setMeta(
    'launcher',
    'shortcuts',
    ln.installed ? (ln.linked ? '已指向启动器' : '未指向启动器') : '--',
    ln.installed ? (ln.linked ? 'ok' : 'warn') : 'off'
  );
  setMeta('launcher', 'exe', ag.path ? shortPath(ag.path, 44) : '未找到', ag.path ? 'ok' : 'off');

  setMeta('cockpit', 'config', ck.configExists ? shortPath(ck.configPath, 44) : '未找到', ck.configExists ? 'ok' : 'off');
  setMeta(
    'cockpit',
    'state',
    ck.proxyEnabled ? '已开启 · ' + (ck.proxyUrl || '无地址') : '未开启',
    ck.proxyEnabled ? 'ok' : 'warn'
  );
  setMeta('cockpit', 'process', ck.running ? '运行中' : '未运行', ck.running ? 'ok' : 'warn');

  $('#updatedAt').textContent = '更新于 ' + new Date(status.time).toLocaleTimeString('zh-CN', { hour12: false });

  const portInput = $('#proxyPort');
  if (!portInput.dataset.touched && sp.port) portInput.value = sp.port;

  const cockpitInput = $('#cockpitProxyUrl');
  if (!cockpitInput.dataset.touched && sp.url) cockpitInput.value = sp.url;
}

async function loadStatus(options = {}) {
  try {
    const res = await fetch('/api/status', { cache: 'no-store' });
    const data = await res.json();
    if (!data.ok) throw new Error(data.error || '读取状态失败');
    render(data.status);
    setPill('ok', '已连接');
    if (!options.silent) log('状态已刷新', 'info');
    return data.status;
  } catch (e) {
    setPill('bad', '连接失败');
    log('读取状态失败: ' + e.message, 'err');
    if (!options.silent) toast('读取状态失败: ' + e.message, 'err');
    return null;
  }
}

/* ------------------------------------------------------------------ */
/* 操作                                                                */
/* ------------------------------------------------------------------ */

async function callAction(action, params = {}) {
  const res = await fetch('/api/action', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ action, ...params })
  });
  const data = await res.json();
  if (!data.ok) throw new Error(data.error || '操作失败');
  return data.result;
}

function summarize(action, result) {
  switch (action) {
    case 'setup_autonomous': {
      const parts = [`已写入 ${result.written.length} 个全局规则文件`];
      if (result.configUpdated) parts.push('Turbo 策略已更新');
      if (result.workspaceRule) parts.push('工作区规则: ' + result.workspaceRule);
      return parts.join('；');
    }
    case 'install_launcher': {
      const okCount = (result.shortcuts || []).filter((s) => s.ok).length;
      return `启动器已安装 (${result.host}:${result.port})，${okCount} 个快捷方式已接管`;
    }
    case 'uninstall_launcher':
      return result.removed ? '启动器已卸载，快捷方式已恢复' : result.note;
    case 'cockpit_proxy':
      return result.note + (result.stoppedProcesses ? `（已关闭 ${result.stoppedProcesses} 个 Cockpit 进程）` : '');
    case 'launch_antigravity':
      return result.note + (result.target ? ' → ' + result.target : '');
    case 'launch_cockpit':
      return result.note + ' → ' + result.target;
    case 'open_folder':
      return '已打开目录: ' + result.dir;
    default:
      return '操作完成';
  }
}

const HANDLERS = {
  async setup_global() {
    return callAction('setup_autonomous', { workspacePath: '' });
  },
  async setup_workspace() {
    const workspacePath = $('#workspacePath').value.trim();
    if (!workspacePath) throw new Error('请先填写工作区目录，或使用「写入全局规则」');
    return callAction('setup_autonomous', { workspacePath });
  },
  async install_launcher() {
    const proxyHost = $('#proxyHost').value.trim() || '127.0.0.1';
    const proxyPort = Number($('#proxyPort').value || 7897);
    return callAction('install_launcher', { proxyHost, proxyPort });
  },
  async uninstall_launcher() {
    if (!confirm('确定卸载代理启动器并恢复 Antigravity 快捷方式吗？')) return undefined;
    return callAction('uninstall_launcher');
  },
  async launch_antigravity() {
    return callAction('launch_antigravity');
  },
  async cockpit_enable() {
    const proxyUrl = $('#cockpitProxyUrl').value.trim();
    return callAction('cockpit_proxy', { enable: true, proxyUrl });
  },
  async cockpit_disable() {
    if (!confirm('确定关闭 Cockpit 全局代理注入吗？')) return undefined;
    return callAction('cockpit_proxy', { enable: false });
  },
  async launch_cockpit() {
    return callAction('launch_cockpit');
  },
  async open_cockpit() {
    return callAction('open_folder', { which: 'cockpit' });
  },
  async open_gemini() {
    return callAction('open_folder', { which: 'gemini' });
  },
  async open_launcher() {
    return callAction('open_folder', { which: 'launcher' });
  }
};

async function runAction(name, btn) {
  if (state.busy) return;
  const handler = HANDLERS[name];
  if (!handler) return;

  setBusy(true);
  const label = btn ? btn.textContent : name;
  if (btn) btn.textContent = '执行中...';

  try {
    const result = await handler();
    if (result === undefined) {
      if (btn) btn.textContent = label;
      setBusy(false);
      return;
    }
    const message = summarize(actionToApi(name), result);
    log(message, 'ok');
    toast(message, 'ok');
    await loadStatus({ silent: true });
  } catch (e) {
    log(`操作失败 (${label}): ${e.message}`, 'err');
    toast(e.message, 'err');
  } finally {
    if (btn) btn.textContent = label;
    setBusy(false);
  }
}

function actionToApi(name) {
  const map = {
    setup_global: 'setup_autonomous',
    setup_workspace: 'setup_autonomous',
    install_launcher: 'install_launcher',
    uninstall_launcher: 'uninstall_launcher',
    launch_antigravity: 'launch_antigravity',
    cockpit_enable: 'cockpit_proxy',
    cockpit_disable: 'cockpit_proxy',
    launch_cockpit: 'launch_cockpit',
    open_cockpit: 'open_folder',
    open_gemini: 'open_folder',
    open_launcher: 'open_folder'
  };
  return map[name] || name;
}

/* ------------------------------------------------------------------ */
/* 事件绑定                                                            */
/* ------------------------------------------------------------------ */

document.addEventListener('DOMContentLoaded', () => {
  $$('[data-action]').forEach((btn) => {
    btn.addEventListener('click', () => runAction(btn.dataset.action, btn));
  });

  $('#refreshBtn').addEventListener('click', () => loadStatus());

  $('#clearLogBtn').addEventListener('click', () => {
    const body = $('#logBody');
    body.innerHTML = '<div class="log-empty">等待操作...</div>';
  });

  $('#proxyPort').addEventListener('input', (e) => {
    e.target.dataset.touched = '1';
  });

  $('#cockpitProxyUrl').addEventListener('input', (e) => {
    e.target.dataset.touched = '1';
  });

  log('客户端已连接本地服务', 'ok');
  loadStatus({ silent: true });
  setInterval(() => loadStatus({ silent: true }), 30000);
});
