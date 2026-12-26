---
name: project-collab
description: >-
  Interconnect conversations within the same project so they share persistent
  memory, coordinate tasks, avoid file conflicts, exchange messages, and
  optionally list or spawn sibling conversations. Use when the user asks to
  share memory across project conversations, sync with another chat window,
  collaborate or divide work between conversations, hand off context to a new
  conversation, or enable multi-conversation collaboration for a project.
---

# Project Collab

`Project Collab` lets multiple Antigravity conversations in the same project
share memory, avoid conflicting edits, pass messages, and work together as a
coordinated team.

Every project stores its own isolated collaboration hub at
`<workspaceRoot>/.agents/collab/`:

- `MEMORY.md` — Shared long-term project facts, architecture, conventions, user preferences
- `DECISIONS.md` — Shared decision log (what was decided and why)
- `tasks.json` — Shared task board (`T-1`, `T-2`, ...)
- `locks.json` — Soft file/module claims to prevent concurrent overwrites
- `messages.jsonl` — Inter-conversation message bus (`@all`, `@<convId>`, or `@<role>`)
- `sessions/<convId>.json` — Per-conversation presence, role, and status

When a project workspace is opened, bundled lifecycle hooks (`SessionStart` and
`PreInvocation` at `invocationNum == 0`) automatically initialize
`.agents/collab/` for that project (with `.agents/collab/.gitignore` so parent
Git repos stay clean, unless `.agents/collab/.disabled` exists) and inject
shared memory, open tasks, locks, and unread messages from sibling conversations.

## Tools & CLI Helper

When the bundled `project_collab` MCP server is available, prefer its structured
MCP tools (`collab_status`, `collab_register`, `collab_remember`,
`collab_decide`, `collab_task`, `collab_lock`, `collab_message`,
`collab_maintain`) for clean, quoting-safe operations.

For shell invocation (and `peers` / `spawn`), all hub operations run through:

```powershell
$collab = "$env:USERPROFILE\.gemini\config\plugins\project-collab\scripts\collab.ps1"
```

All commands below (except `peers` and `spawn`) operate purely on workspace
files and run inside the standard sandbox with no approval prompts.

## Core Workflows

### 1. Enable Collaboration in a Project (First Time)

If `.agents/collab/config.json` does not exist yet in the current workspace:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\project-collab\scripts\collab.ps1" init -Role "coordinator" -Summary "初始化项目协作中心"
```

After `init`, summarize the project's current structure/goals into `MEMORY.md`
(via `remember` or direct edit) so future or parallel conversations start with
accurate context.

### 2. Join & Check Context in a Conversation

Register this conversation's role and inspect the shared board:

```powershell
$c = "$env:USERPROFILE\.gemini\config\plugins\project-collab\scripts\collab.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $c register -Role "frontend" -Summary "负责前端页面与交互"
powershell -NoProfile -ExecutionPolicy Bypass -File $c status
powershell -NoProfile -ExecutionPolicy Bypass -File $c inbox -MarkRead
```

### 3. Share Memory & Decisions

Whenever you discover an important fact, user preference, or make an
architectural decision that other conversations should know:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File $c remember -Section "Architecture & Conventions" -Text "演讲稿统一放在逐页演讲稿-*.md，与PPT页码严格一一对应"
powershell -NoProfile -ExecutionPolicy Bypass -File $c decide -Decision "采用模块化卡片布局重构第3-5页" -Rationale "减少单页文字密度，方便提词卡同步"
```

### 4. Coordinate Tasks & File Locks (Prevent Conflicts)

Before editing shared files while other conversations may be active:

1. Create or claim a task:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File $c task-add -Title "重构第3-5页PPT结构" -Assign "slides" -Files "3D.pptx"
   powershell -NoProfile -ExecutionPolicy Bypass -File $c task-update -Id "T-1" -Status "in_progress"
   ```
2. Acquire a soft lock on files you are about to modify:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File $c claim -Paths "src/app.ts,src/api.ts" -Reason "重构认证接口"
   ```
   - If `claim` exits with code `2`, another active conversation currently holds
     that file within the TTL window (default `120` minutes). **Do not
     overwrite their work.** Send them a message (`send`) or ask the user how to
     coordinate. Locks held by `done` or stale sessions (> TTL) are reclaimed
     automatically. Only pass `-Force` if the user confirms an active lock is
     stale.
3. When finished editing, release locks and mark the task done:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File $c release -All
   powershell -NoProfile -ExecutionPolicy Bypass -File $c task-update -Id "T-1" -Status "done" -Notes "已完成接口更新"
   ```
4. Housekeeping for long-running projects:
   - Run `compact-memory -KeepPerSection 15` to archive older bullets from `MEMORY.md` into `archive/`.
   - Run `prune` to clear stale locks and sessions idle > 7 days.

### 5. Send Messages & Hand Off Work

Notify sibling conversations (or leave a handoff note for the next conversation):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File $c send -To "all" -Type "handoff" -Body "第3-5页PPT已改为三栏对比结构，提词卡对话可按新版大纲同步。" -Artifacts "3D.pptx"
```

- `-To` accepts `"all"`, a target conversation's ID (or 8-char short ID), or a
  target role name (e.g. `"backend"`).
- `-Type` accepts `info`, `handoff`, `question`, `reply`, or `alert`.
- On the target conversation's next user turn, the `PreInvocation` hook will
  automatically deliver unread messages addressed to it or `@all`.

### 6. List or Spawn Same-Project Conversations (Optional, Live API)

To inspect all Antigravity conversations belonging to the current project
(`ANTIGRAVITY_PROJECT_ID`), or spawn a new teammate conversation directly:

> [!NOTE]
> `peers` and `spawn` call the local `ConversationService` HTTP API. Run these
> commands with `BypassSandbox: true` (and confirm with the user if prompted).

```powershell
# List all conversations in the same project
powershell -NoProfile -ExecutionPolicy Bypass -File $c peers

# Spawn a new teammate conversation in the same project with an initial task
powershell -NoProfile -ExecutionPolicy Bypass -File $c spawn -Title "提词卡同步" -Role "script-sync" -TaskId "T-2" -Model "flash" -Prompt "请根据最新版PPT大纲更新逐页提词卡HTML，完成后通过 send 通知主对话。"
```

## Guidelines

- Keep `MEMORY.md` concise and high-signal; record durable facts and decisions,
  not verbose step-by-step logs.
- Always release claimed locks (`release -All`) and mark your session
  `register -Status done` when wrapping up a conversation's work.
- Remember that each project's `.agents/collab/` is completely isolated per
  project root; to opt a specific directory out of automatic interconnection,
  create `.agents/collab/.disabled`.
