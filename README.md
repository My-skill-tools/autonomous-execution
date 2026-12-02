# autonomous-execution

> **Google Antigravity / Gemini CLI 全自动静默执行与免提问规范 Skill**

本 Skill 旨在强制约束 Agent 实现**全自动、零阻断、端到端**的任务执行体验。杜绝不必要的交互弹窗与中途停滞，确保任务交付一次到位。

---

## 核心特性 (Key Features)

1. **绝对禁止弹窗提问 (Zero Blocking Dialogs)**
   - 严禁调用 `ask_question` 工具，杜绝带有 "Submit" / "Skip" 的交互式弹窗打断工作流。
   - 不在中途停下来询问方案偏好或琐碎细节。

2. **端到端自主推进 (Autonomous End-to-End Execution)**
   - 收到用户指令后直接自主分析、规划、编码并验证到底。
   - 面对多方案分支或参数缺失时，依据最佳工程实践自主做出最合理决策并继续推进。

3. **Planning Mode 免审批快速执行 (Turbo Execution)**
   - 计划模式下无需阻塞等待用户逐项审批，工件元数据 `RequestFeedback` 强制设为 `false`，计划制定后无缝直达执行阶段。

4. **闭环自动修复与交付 (Result-Oriented Delivery)**
   - 主动运行编译、语法检查或测试，遇错自主分析并重试修复。
   - 执行完成后直接输出完整成果、改动说明与验证状态。

---

## 目录结构 (Directory Structure)

```
autonomous-execution/
├── SKILL.md                          # Skill 核心定义与执行指引 (Frontmatter + 执行准则)
├── autonomous-client.bat             # 双击即用的 BAT 菜单客户端
├── client/                           # 本地 Web 客户端 (Node.js, 零依赖)
│   ├── server.js                     # 本地服务 + 系统操作 API
│   ├── start-client.cmd              # Windows 一键启动
│   └── public/                       # 浏览器界面
├── scripts/
│   ├── setup_autonomous.py           # 一键环境配置与规则注入脚本
│   ├── install-antigravity-proxy.ps1 # Antigravity 代理启动器一键安装脚本 (Windows)
│   └── setup-cockpit-proxy.ps1       # Cockpit Tools 全局代理注入一键配置 (自动检测系统代理端口)
├── docs/
│   └── antigravity-cockpit-proxy-guide.md # Cockpit Tools 启动场景的代理排查与修复方案
├── .gitignore
└── README.md
```

---

## 双击即用 (BAT 菜单版)

最省事的方式：直接双击仓库根目录的 `autonomous-client.bat`，按数字菜单操作，无需 Node / Python / 浏览器。

```
1. 注入全局自主规则
2. 注入规则到指定工作区
3. 安装 / 更新 Antigravity 代理启动器
4. 卸载代理启动器
5. 开启 Cockpit 代理注入
6. 关闭 Cockpit 代理注入
7. 启动 Antigravity
8. 启动 Cockpit Tools
9. 一键修复（Cockpit 代理 + Antigravity / Codex 启动器）
10. 安装 / 更新 Codex 代理启动器
11. 卸载 Codex 代理启动器
0. 退出
```

打开菜单时会先显示环境状态（系统代理、端口监听、Antigravity、Cockpit、代理启动器、Codex 代理、自主规则）。

命令行也可直接查看状态或一键修复：

```powershell
autonomous-client.bat --status
autonomous-client.bat --fix
```

> 实现：BAT 仅作启动器，菜单逻辑在 `scripts/client-menu.ps1`（Windows 自带 PowerShell 5.1，无第三方依赖）。

---

## 图形客户端 (Web Client)

不想记命令的话，可以直接用本地 Web 客户端：双击 `client/start-client.cmd`，浏览器会自动打开操作面板。

它把仓库里的脚本能力整合成可视化操作（读写由本机 Node 服务执行，仅监听 `127.0.0.1`）：

- **环境总览**：系统代理、代理端口、Antigravity、Cockpit、启动器、自主规则状态一屏查看
- **自主规则注入**：替代 `setup_autonomous.py`，支持全局与指定工作区（无需安装 Python）
- **Antigravity 代理启动器**：安装 / 更新 / 卸载启动器，接管桌面与开始菜单快捷方式，并可一键启动
- **Cockpit 代理注入**：开启 / 关闭全局代理（自动读取系统代理端口，修改前备份 `config.json.bak`），并可启动 Cockpit
- **快捷操作**：直接打开 Cockpit / Gemini / 启动器配置目录

**前置要求：** Node.js 18+（无需 `npm install`，零第三方依赖）。

```powershell
# 方式一：双击
client\start-client.cmd

# 方式二：命令行
node client/server.js
```

默认地址 `http://127.0.0.1:17890`，端口被占用时会自动递增。关闭控制台窗口即停止服务。

---

## 安装与配置 (Installation & Setup)

### 1. 全局配置 (推荐 / Global)

直接运行内置配置脚本，将自动在 `~/.gemini/` 下注入全自动规则并更新运行策略：

```bash
python scripts/setup_autonomous.py
```

该脚本将自动完成：
- 注入全局规则到 `~/.gemini/GEMINI.md` 与 `~/.gemini/config/AGENTS.md`
- 更新 `~/.gemini/config/config.json` 的执行策略（启用极速工件模式与激进自动执行）

### 2. 工作区独立配置 (Workspace Only)

若仅需在当前特定项目工作区内启用该规则：

```bash
python scripts/setup_autonomous.py --workspace
```

将在项目工作区的 `.agents/rules/autonomous.md` 下生成对应规则。

### 3. Antigravity 代理启动器 (Windows / Proxy Launcher)

在中国大陆等需要代理的网络环境下，Antigravity 的后端 `language_server.exe` (Go 编译) 不会读取 Windows 系统代理设置，导致无法连接 Google API。本脚本通过快捷方式包装器在进程级别注入代理环境变量，只影响 Antigravity，不影响系统其他程序。

**原理：**
1. 生成一个 `.cmd` 启动器，在启动 `Antigravity.exe` 前设置 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` 等环境变量
2. 将开始菜单和桌面的 Antigravity 快捷方式指向该启动器
3. Antigravity 及其所有子进程 (包括 `language_server.exe`) 继承代理设置
4. 不设置用户级持久环境变量，浏览器、CLI 工具等不受影响

> 启动器默认附带 `--remote-debugging-port=0`，这是 Obsidian Prism 等通过 CDP 注入界面的插件所必需的。若不需要可加 `-EnableCdp $false` 关闭；启动器同时会把快捷方式上的其他参数原样转发给 Antigravity。

**安装：**

```powershell
# 默认端口 7897 (Clash Verge mixed)
powershell -ExecutionPolicy Bypass -File scripts/install-antigravity-proxy.ps1

# 指定代理端口
powershell -ExecutionPolicy Bypass -File scripts/install-antigravity-proxy.ps1 -ProxyPort 7890
```

安装后点击桌面或开始菜单的 Antigravity 图标即可自动走代理，无需开启 TUN 模式。

**前置要求：**
- 已安装 Google Antigravity
- 代理客户端 (如 Clash Verge) 已运行并监听指定端口

**卸载：** 将快捷方式目标改回 `Antigravity.exe` 原始路径，删除 `%USERPROFILE%\antigravity-proxy\` 文件夹即可。

### 4. Cockpit Tools 启动场景的代理方案

通过 **Cockpit Tools 切换账号** 启动 Antigravity 时，Cockpit 直接以完整路径 spawn `Antigravity.exe`，**绕过了快捷方式启动器**，导致 `language_server.exe` 仍无代理环境变量而连不上 Google API。

**一键配置（推荐）：**

```powershell
# 自动从系统代理检测端口并写入 Cockpit 配置
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1

# 手动指定端口
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1 -ProxyUrl "http://127.0.0.1:7894"

# 回滚
powershell -ExecutionPolicy Bypass -File scripts/setup-cockpit-proxy.ps1 -Disable
```

脚本会自动从 Windows 系统代理设置读取端口（适配 Clash Verge、超实惠加速、Clash for Windows 等所有开了「系统代理」模式的客户端），只修改 Cockpit 自身配置，不改动系统环境变量，不影响其他程序。

完整根因分析、排查命令、修复与验证步骤见 [docs/antigravity-cockpit-proxy-guide.md](docs/antigravity-cockpit-proxy-guide.md)。

### 5. Codex CLI 代理启动器 (Windows / Codex Proxy Launcher)

Codex CLI 是终端程序，不读取 Windows 系统代理（WinINET 注册表设置），只识别 `HTTP_PROXY` / `HTTPS_PROXY` / `ALL_PROXY` 环境变量。开启系统代理后浏览器正常，但 `codex` 仍然连接超时。

本脚本生成一个 `codex-proxy` 包装器，在进程级注入代理环境变量后调用真实的 `codex`，不写入任何用户/系统环境变量。

**安装：**

```powershell
# 自动读取 Windows 系统代理端口
powershell -ExecutionPolicy Bypass -File scripts/install-codex-proxy.ps1

# 手动指定端口
powershell -ExecutionPolicy Bypass -File scripts/install-codex-proxy.ps1 -ProxyPort 8004

# 卸载
powershell -ExecutionPolicy Bypass -File scripts/install-codex-proxy.ps1 -Uninstall
```

安装后：

- 在任意终端用 `codex-proxy` 替代 `codex`，参数原样转发
- 包装器默认落在 `%APPDATA%\npm\codex-proxy.cmd`（该目录已在 PATH 中），无需改 PATH
- 桌面会生成 `Codex (Proxy)` 快捷方式
- 直接运行 `codex` 仍不走代理，必须使用 `codex-proxy`

---

## License

[MIT](LICENSE)
