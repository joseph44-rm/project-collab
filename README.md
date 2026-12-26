# Project Collab · 同项目多对话共享记忆与协同插件

一套 **100% 遵循 Antigravity 官方扩展规范** 的轻量级多对话协作插件：让**同一个项目下的多个对话**共享长期记忆、实时互通消息、认领分工任务、避免并发改文件冲突，并支持主动查看或拉起同项目队友对话。

---

## 核心亮点

### 1. 开箱即用：新项目自动接入、自动画像、同项目自动共享记忆
只要打开任意项目工作区，**无需手动执行初始化**——首次开启对话时插件会自动在该项目根目录创建独立隔离的 `.agents/collab/`（不同项目完全隔离，互不串库），并内置 `.agents/collab/.gitignore`（默认 `*`）保证不污染原项目的 `git status`：
- **新项目自动画像**：首次 `init` 自动扫描 Git 分支、顶层目录结构及 `README.md` / `package.json` / `pyproject.toml` / `Cargo.toml` / `go.mod` / `plugin.json` 写入 `Project Overview`；
- **`MEMORY.md` & `DECISIONS.md`**：共享项目记忆与跨对话关键决策记录；
- **智能注入 (`SessionStart` Hook)**：新开对话自动带入项目概览、各分区**最新记忆条目**（尾部优先保留，防止新记忆被截断）、最近 3 条决策、活跃对话（自动折叠 >24h 历史会话）、进行中任务、文件锁与近期消息；
- 如需对某个特定文件夹关闭自动互联，放置空文件 `.agents/collab/.disabled` 即可跳过。

### 2. 跨对话「实时消息总线 & 防冲突文件锁」
多个对话窗口同时并行工作时：
- **字节偏移增量同步 (`PreInvocation` Hook)**：仅在每轮用户发言开始（`invocationNum == 0`）按游标 `lastMsgOffset` 增量读取 `messages.jsonl`（无新增字节时直接跳过），收到 `handoff` / `question` / `alert` 时自动注入当前对话；
- **文件软锁与超时接管 (`claim` / `release`)**：修改共享文件前先申请软锁；若另一个活跃对话仍在 TTL（默认 `120` 分钟，可通过 `config.json` 的 `lockTtlMinutes` 配置）内占用同一文件，返回退出码 `2` 拦截提示协调；若持有会话已 `done` 或超时失联，则自动接管；
- **共享任务看板 (`tasks.json`)**：支持 `task-add` / `task-update` / `task-list`，明确负责人、依赖关系与关联文件。

### 3. 并发安全与零依赖（Windows PowerShell 5.1 原生支持）
- **MCP 工具直连 (`mcp_config.json`)**：提供 `collab_status`、`collab_register`、`collab_remember`、`collab_decide`、`collab_task`、`collab_lock`、`collab_message`、`collab_maintain` 等结构化 MCP 工具，无需拼长命令行即可可靠协同；
- 纯 PowerShell 5.1 脚本实现，无需 Python 或 Node.js；
- 所有共享状态读写均使用 **命名 Mutex + 原子临时文件替换 + UTF-8 无 BOM 编码**，多窗口同时写入也不会损坏 JSON 或出现中文乱码；
- **按对话独立分片**：在线状态（`sessions/<convId>.json`）和已读游标（`cursors/<convId>.json`）均按对话 ID 隔离存储。

### 4. 可选：查看 / 拉起同项目队友对话（`ConversationService`）
除纯文件协作外（沙箱内直接秒跑、零确认弹窗），还内置对官方 `ConversationService` 的封装（执行时需沙箱外运行）：
- `peers`：按当前 `ANTIGRAVITY_PROJECT_ID` 列出同项目所有 Antigravity 对话及其实时运行状态；
- `spawn`：直接在当前项目中创建并启动一个新队友对话，自动附上项目协作约定与指派任务。

---

## 工作原理

```text
对话 A (如：架构/主控)                    项目共享中心 (.agents/collab/)                    对话 B (如：前端/文档)
────────────────────                    ─────────────────────────────                    ────────────────────
1. init / remember / decide    ───▶     MEMORY.md & DECISIONS.md      ───(SessionStart)──▶  新对话自动继承记忆
2. claim 锁定文件 + 改代码      ───▶     locks.json (并发防覆盖拦截)    ◀──(claim 检测冲突)─  修改前检查占用
3. send 发送交接/提问消息       ───▶     messages.jsonl & state.json   ─(PreInvocation=0)─▶  下轮自动收到未读消息
4. task-update 更新看板状态    ───▶     tasks.json & sessions/*.json  ◀──(status/inbox)───  认领并接力完成任务
```

---

## 安装与开启

### 方式一：Git 克隆安装（推荐）

```powershell
git clone https://github.com/joseph44-rm/project-collab.git "$env:USERPROFILE\.gemini\config\plugins\project-collab"
```

安装后在 Antigravity 中（必要时刷新或重启界面）：
1. 插件默认启用，可在 **Plugins → Project Collab** 查看或开关；
2. 之后只要打开**任意项目**（包括以后新建的项目），该项目的第一个对话会自动初始化 `.agents/collab/`，同项目内的所有新对话都会**自动共享该项目的记忆与协作状态**（项目间完全隔离）。

> **Git 洁净保证**：插件会自动写入 `.agents/collab/.gitignore`（默认忽略整个目录），不会影响目标业务仓库的 `git status`；如果团队希望把 `MEMORY.md` / `DECISIONS.md` 提交进版本库，删改 `.agents/collab/.gitignore` 即可。
> **按项目停用**：如果某个目录不需要自动协作，在该目录下创建 `.agents/collab/.disabled` 空文件即可。

---

## 原生 MCP 工具一览

安装启用插件后（新增/更新 `mcp_config.json` 后在 **Plugins → Project Collab** 关闭再重新开启即可热加载），Agent 可直接调用以下 8 个结构化 MCP 工具：

| 工具名 | 作用 |
| :--- | :--- |
| `collab_status` | 查看当前项目的活跃会话、共享任务、文件软锁、未读数与最近消息 |
| `collab_register` | 注册或更新当前对话的角色、状态（`active`/`idle`/`blocked`/`done`）与摘要 |
| `collab_remember` | 向 `.agents/collab/MEMORY.md` 追加共享事实或约定 |
| `collab_decide` | 向 `.agents/collab/DECISIONS.md` 记录关键决策与理由 |
| `collab_task` | 在共享看板添加、更新或查询任务（`action: add \| update \| list`） |
| `collab_lock` | 申请或释放文件软锁（`action: claim \| release`，冲突时返回结构化错误不崩进程） |
| `collab_message` | 发送跨对话消息或读取收件箱（`action: send \| inbox`） |
| `collab_maintain` | 执行记忆归档压缩（`compact_memory`）或陈旧锁/会话清理（`prune`） |

---

## 常用 CLI 命令速查

脚本路径：`$env:USERPROFILE\.gemini\config\plugins\project-collab\scripts\collab.ps1`

| 命令 | 用途 | 示例 |
| :--- | :--- | :--- |
| `init` | 在当前项目初始化 `.agents/collab/` | `collab.ps1 init -Role "coordinator"` |
| `register` | 注册/更新当前对话角色与状态 | `collab.ps1 register -Role "frontend" -Summary "开发登录页"` |
| `status` | 查看在线对话、任务、文件锁与未读数 | `collab.ps1 status` |
| `remember` | 追加一条项目共享记忆到 `MEMORY.md` | `collab.ps1 remember -Text "接口统一返回 {code,data,msg}"` |
| `compact-memory` | 将较早记忆归档至 `archive/`，保留最新条目 | `collab.ps1 compact-memory -KeepPerSection 15` |
| `decide` | 记录关键决策到 `DECISIONS.md` | `collab.ps1 decide -Decision "采用 JWT" -Rationale "无状态易扩展"` |
| `task-add` | 新增协作任务 (`T-1`, `T-2`...) | `collab.ps1 task-add -Title "联调登录接口" -Assign "frontend"` |
| `task-update` | 更新任务状态/负责人/备注 | `collab.ps1 task-update -Id "T-1" -Status "done"` |
| `claim` | 对即将编辑的文件加软锁（支持超时自动接管） | `collab.ps1 claim -Paths "src/api.ts" -Reason "新增鉴权"` |
| `release` | 释放指定文件或当前对话全部软锁 | `collab.ps1 release -All` |
| `prune` | 清理过期软锁与超过 7 天未活跃的会话文件 | `collab.ps1 prune` |
| `send` | 发送消息给 `@all` / 对话 ID / 角色 | `collab.ps1 send -To "all" -Type "handoff" -Body "接口已就绪"` |
| `inbox` | 拉取未读消息（可选 `-MarkRead`） | `collab.ps1 inbox -MarkRead` |
| `peers` | 列出同项目所有 Antigravity 对话 *(需沙箱外)* | `collab.ps1 peers` |
| `spawn` | 在当前项目新建队友对话并派发任务 *(需沙箱外)* | `collab.ps1 spawn -Title "前端联调" -Role "frontend" -Prompt "..."` |

---

## 目录结构

```text
project-collab/
├── plugin.json                  # 插件清单与推荐提示词
├── mcp_config.json              # 原生 MCP stdio 服务配置
├── hooks.json                   # SessionStart & PreInvocation 生命周期钩子配置
├── README.md                    # 说明文档
├── LICENSE                      # MIT License
├── assets/
│   └── logo.svg                 # 插件矢量图标
├── rules/
│   └── AGENTS.md                # 启用协作项目时的轻量级全局规范
├── skills/
│   └── project-collab/
│       └── SKILL.md             # Skill 主说明与多对话协作工作流
├── scripts/
│   ├── collab.ps1               # 协作中心 CLI（记忆/决策/任务/文件锁/消息/peers/spawn）
│   ├── collab_mcp.ps1           # 原生 MCP stdio 服务（结构化协作工具）
│   └── hook.ps1                 # Hook 处理器（自动上下文注入与增量消息投递）
└── tests/
    └── smoke.ps1                # 端到端自动化冒烟测试
```

---

## 更新日志

- **v1.1.0**：
  - 新增原生 stdio **MCP 工具服务**（`mcp_config.json` + `scripts/collab_mcp.ps1`，暴露 8 个结构化协作工具）；
  - `PreInvocation` 改为基于 `lastMsgOffset` 的**字节偏移增量读取** `messages.jsonl`；
  - 新项目首次初始化自动扫描 Git 分支、顶层结构与清单文件生成 **Project Overview**；
  - `SessionStart` 改为按分区**尾部优先保留**最新记忆并展示最近 3 条决策，同时折叠超 24h 历史会话；
  - `claim` 支持软锁 TTL 超时自动接管，新增 `compact-memory` 记忆归档与 `prune` 清理命令，修复互斥锁脚本块作用域返回值问题；
  - 端到端冒烟测试扩展至 10 项全覆盖。
- **v1.0.0**：
  - 初始发布：单项目 `.agents/collab/` 自动初始化与 `.gitignore` 隔离、`SessionStart`/`PreInvocation` 钩子自动同步、任务看板、文件软锁、消息总线及 `ConversationService` 同项目队友对话拉起。

---

## 运行测试

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\project-collab\tests\smoke.ps1"
```

---

## 协议

[MIT License](./LICENSE)
