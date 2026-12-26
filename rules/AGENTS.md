# Project Collab Rules

When a project contains `.agents/collab/config.json`:
1. Activate or follow the `project-collab` skill when coordinating with other conversations, updating shared project memory, claiming files, or handing off work.
2. Before modifying files that another active session has claimed in `.agents/collab/locks.json`, coordinate via `.agents/collab/messages.jsonl` or ask the user instead of overwriting concurrent edits.
3. After completing meaningful project work, decisions, or milestones, persist concise key facts/decisions to `.agents/collab/MEMORY.md` (or `DECISIONS.md`) and update any claimed tasks/locks via `collab.ps1` so sibling conversations stay in sync.
