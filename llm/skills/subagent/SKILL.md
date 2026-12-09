---
name: subagent
description: Delegate tasks to and send follow-up messages to claude, codex, or agy as headless subagents via the `subagent` CLI. Use whenever delegating work across providers, asking another provider for a second opinion or implementation, or continuing an already-spawned cross-provider subagent session.
---

Use the `subagent` command (on `PATH` from `~/.dotfiles/bin/subagent`) to spawn and message persistent `claude`, `codex`, or `agy` subagents. Do not invoke `claude`, `codex`, or `agy` directly via shell with raw permission flags—the wrapper runs a lightweight background worker per active session over ACP (`claude-agent-acp`, `codex-acp`, `agy acp`), uses the active Codex sandbox mode and requests auto mode for Claude and agy, passes permission requests the provider cannot settle itself up to you, strips nested-agent environment variables, and automatically revives stopped sessions on follow-up.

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
- `--cwd <dir>`: Run in a specific directory instead of the current working directory.
- `--model <model>` / `--effort <level>`: Override the provider's default model or reasoning effort (passed straight through to the provider CLI).
- `-f, --prompt-file <path>`: Read a long or multiline prompt from a file instead of passing it inline. Prefer `--prompt-file` over shell redirections or `$(...)` substitutions so command-prefix permission rules stay matched.
- `--timeout <seconds>`: Bound how long to wait for a turn before terminating the worker (if a native session ID was already created, the session is saved so you can still resume or attach).
- `--json`: Return structured JSON (`id`, `provider`, `session_id`, `cwd`, `turn`, `ok`, `response`, `error`, `notices`, `duration_seconds`).

If the provider reaches its output token limit, the command prints the partial response and exits with code 1. JSON reports `status: "incomplete"` and `stop_reason: "max_tokens"`. Use the returned session ID to continue with `send`.

## Send follow-up messages

Pass the exact `id` (or `--name` alias) returned by `spawn` to continue the exact same session with full prior context in its original working directory:

```bash
subagent send codex-a3f9c2 "Now add a unit test for the edge case you found."
```

Follow-ups talk directly to the warm background worker over a local Unix socket (skipping CLI and MCP startup), and concurrent sends to the same session serialize automatically. `send --timeout` uses one time budget for the queue, worker startup and the reply. If it expires in the queue, the active turn continues and the queued prompt is discarded. If it expires after dispatch, the worker is terminated. If the worker has already stopped or idled out (default 30 minutes), `send` transparently starts a fresh worker and resumes the provider's native session from disk. `send` accepts `--prompt-file`, `--model`, `--effort`, `--timeout`, and `--json`.

## Answer permission requests

Each provider settles most tool calls itself (`claude` auto mode and its sandbox, `codex` sandbox and its configured approvals reviewer, `agy` auto mode). When one would normally ask the user, the turn pauses and `spawn`, `send`, `allow` or `deny` exits with code 3 and prints the request:

- Judge the request as you would judge the same tool call of your own. If you would ask the user before doing it yourself, ask them now.
- Run the printed `subagent allow <session> <request-id> '<operation JSON>'` command on its own. The JSON contains the provider, session working directory and full ACP permission request. The worker checks both the request ID and the exact operation. `subagent show <session>` prints the command again.
- Long edits use the same approval flow. If the reviewing interface clips the operation, inspect the complete command before approving. If the shell cannot accept a command that large, deny the request and have the agent submit smaller edits that can each be reviewed.
- `deny` is always safe.
- Both wait for the rest of the turn and print its result, or the next request. While a request is pending, `send` is refused; `list` and `show` show `needs-permission`. A request nobody answers is denied after `--permission-timeout` seconds (on `spawn`/`send`; default `$SUBAGENT_PERMISSION_TIMEOUT` or 1800), and any further request in that turn is denied at once, since nobody is waiting for its result.

## Inspect, stop, attach, and clean up sessions

```bash
subagent list             # Sessions for the current working directory (shows warm/busy/stopped)
subagent list --all       # Sessions across all directories
subagent show <id>        # Print saved metadata, worker status, and native session_id
subagent stop <id>...     # Stop workers (and the sessions they spawned), keeping history resumable
subagent stop --all       # Stop all running background workers
subagent attach <id>      # Take over a session interactively in its native CLI
subagent rm <id>...       # Stop workers and forget the sessions (and the sessions they spawned)
subagent update           # Install or refresh managed ACP adapters (claude-agent-acp, codex-acp)
```

## Sandbox and invocation hygiene

- `subagent` launches another provider CLI that needs outbound API access, its own credential/session files, and its own sandbox. Run `subagent ...` as its own standalone command (do not chain unrelated shell commands with `&&`, `;`, or `$(...)`) so allowlist prefix rules match cleanly.
- If your shell tool runs inside a sandbox with no network access, invoke `subagent` with sandbox bypass/escalation enabled (`BypassSandbox: true` in `agy`, escalated command execution in `codex`; `claude` excludes `subagent` from its sandbox when configured).
- Each provider enforces its own policy under your settings (`claude` uses `claude-agent-acp` in `auto` mode with your `~/.claude/settings.json` sandbox; `codex` preserves the active mode reported by `codex-acp`, including read-only, workspace-write and agent auto-review; `agy` uses `agy acp --sandbox` in `auto` mode), never unrestricted host bypass. If Codex reports full access or a mode whose sandbox cannot be verified, the worker stops before sending the prompt. The current adapter reports custom profiles by name only. Managed npm adapters live in `~/.local/share/subagent/acp/`, install lazily on first use, and refresh in the background when stale or after the underlying CLI updates.
- Sessions spawned from inside a subagent record it as their parent; stopping or removing the parent (or its worker idling out) stops them too.
- Avoid spawning your own provider unless specifically requested; prefer native subagents for same-provider delegation and `subagent` for cross-provider delegation.
