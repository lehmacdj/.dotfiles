---
name: subagent
description: Delegate tasks to and send follow-up messages to claude, codex, or agy as headless subagents via the `subagent` CLI. Use whenever delegating work across providers, asking another provider for a second opinion or implementation, or continuing an already-spawned cross-provider subagent session.
---

Use the `subagent` command (on `PATH` from `~/.dotfiles/bin/subagent`) to spawn and message persistent `claude`, `codex`, or `agy` subagents. Do not invoke `claude`, `codex`, or `agy` directly via shell with raw permission flags—the wrapper runs a lightweight background worker per active session over each provider's native persistent protocol (`claude` stream-json, `codex app-server`, `agy acp`), applies consistent `auto` permissions across all three providers, strips nested-agent environment variables, and automatically revives stopped sessions on follow-up.

## Spawn a subagent

```bash
subagent spawn <claude|codex|agy> "Your task prompt"
```

Every `spawn` prints a header line on `stdout` containing the session handle, followed by the subagent's response:

```text
[subagent id=codex-a3f9c2 provider=codex turn=1]
...response...
```

Useful options on `spawn`:

- `--name <alias>`: Attach a unique human-readable alias (for example `--name reviewer`) so follow-ups can address it by name or ID.
- `--cwd <dir>`: Run in a specific directory instead of the current working directory. Use this only when targeting another repo or a worktree the user asked for; do not create worktrees unless asked.
- `--model <model>` / `--effort <level>`: Override the provider's default model or reasoning effort (passed straight through to the provider CLI).
- `-f, --prompt-file <path>`: Read a long or multiline prompt from a file instead of passing it inline. Prefer `--prompt-file` over shell redirections or `$(...)` substitutions so command-prefix permission rules stay matched.
- `--timeout <seconds>`: Bound how long to wait for a turn before terminating the worker (if a native session ID was already created, the session is saved so you can still resume or attach).
- `--json`: Return structured JSON (`id`, `provider`, `session_id`, `cwd`, `turn`, `ok`, `response`, `error`, `notices`, `duration_seconds`).

## Send follow-up messages

Pass the `id` (or unique `--name` alias) returned by `spawn` to continue the exact same session with full prior context in its original working directory:

```bash
subagent send codex-a3f9c2 "Now add a unit test for the edge case you found."
```

Follow-ups talk directly to the warm background worker over a local Unix socket (skipping CLI and MCP startup), and concurrent sends to the same session serialize automatically. If the worker has already stopped or idled out (default 30 minutes), `send` transparently starts a fresh worker and resumes the provider's native session from disk. `send` accepts `--prompt-file`, `--model`, `--effort`, `--timeout`, and `--json`.

## Inspect, stop, attach, and clean up sessions

```bash
subagent list             # Sessions for the current working directory (shows warm/busy/stopped)
subagent list --all       # Sessions across all directories
subagent show <id>        # Print saved metadata, worker status, and native session_id
subagent stop <id>        # Stop a warm or busy worker while keeping session history resumable
subagent stop --all       # Stop all running background workers
subagent attach <id>      # Take over a session interactively in its native CLI
subagent rm <id>          # Stop the worker and forget the session record
```

## Sandbox and invocation hygiene

- `subagent` launches another provider CLI that needs outbound API access, its own credential/session files, and its own sandbox. Run `subagent ...` as its own standalone command (do not chain unrelated shell commands with `&&`, `;`, or `$(...)`) so allowlist prefix rules match cleanly.
- If your shell tool runs inside a sandbox with no network access, invoke `subagent` with sandbox bypass/escalation enabled (`BypassSandbox: true` in `agy`, escalated command execution in `codex`; `claude` excludes `subagent` from its sandbox when configured).
- Each provider enforces its own auto-mode policy (`claude` uses `--permission-mode auto` with your user settings/sandbox; `codex` uses `workspace-write` + `auto_review`; `agy` uses `agy acp --sandbox` in `auto` mode), never unrestricted host bypass.
- Avoid spawning your own provider unless specifically requested; prefer native subagents for same-provider delegation and `subagent` for cross-provider delegation.
