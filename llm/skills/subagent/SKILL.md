---
name: subagent
description: Delegate tasks to and send follow-up messages to claude, codex, or agy as headless subagents via the `subagent` CLI. Use whenever delegating work across providers, asking another provider for a second opinion or implementation, or continuing an already-spawned cross-provider subagent session.
---

Use the `subagent` command (on `PATH` from `~/.dotfiles/bin/subagent`) to spawn and message persistent `claude`, `codex`, or `agy` subagents. Do not invoke `claude`, `codex`, or `agy` directly via shell with raw permission flags—the wrapper runs a lightweight background worker per active session over ACP (`claude-agent-acp`, `codex-acp`, `agy acp`), uses the active Codex sandbox mode and requests auto mode for Claude and agy, passes permission requests the provider cannot settle itself up to you, strips nested-agent environment variables, and automatically revives stopped sessions on follow-up.

## Core lifecycle model

- `spawn`, `send`, `allow`, and `deny` are **async by default**: they dispatch the turn (or decision) and immediately return the session handle (`status=running`) so `show`, `events`, `steer`, `cancel`, and `wait` are always available.
- Pass `-w` / `--wait` to block until the turn finishes or pauses on a permission request (shorthand for dispatching and immediately running `wait`).
- `--timeout <seconds>` only bounds how long waiting blocks (on `wait`, `events --follow`, or `spawn`/`send`/`allow`/`deny` with `-w`/`--wait`). Expiry exits with code `124` and **never kills the worker**—interrupting or stopping a worker is always explicit via `cancel` or `stop`. The exception is `cancel --timeout`: it bounds how long the cancellation may take, and expiry exits with code `1` because the cancel failed.
- All duration flags take a positive, finite number of seconds.

## Discover providers, models, and capabilities

```bash
subagent providers            # List providers, default models, modes, steering, MCP servers, and macOS TCC grants
subagent providers --refresh  # Re-probe providers instead of reading the cached catalog
subagent providers --json     # Structured catalog including per-provider capabilities and live host_tcc
```

`spawn` accepts either a provider name (`claude`, `codex`, `agy`) or a model alias resolved from the provider catalog (for example `neon` -> `agy` / `gemini-4-neon`, `sol` -> `codex` / `gpt-6.2-sol`, `astra` -> `codex` / `gpt-6.3-astra`, `opus` -> `claude` / `opus`).

Both `providers --json` and `show --json` include a ground-truth `capabilities` object (effective mode, steering support, ACP `agent_info` / `prompt_capabilities` / `mcp_capabilities`, `configured_mcp_servers`, and on macOS live non-prompting `host_tcc` checks for `accessibility` and `screen_recording` evaluated inside the worker).

## Spawn a subagent

```bash
subagent spawn <provider|model> --effort <level> "Your task prompt"              # Async (default): returns handle immediately
subagent spawn -w <provider|model> --effort <level> "Your task prompt"           # Block until turn completes or pauses
subagent spawn -w --timeout 180 <provider|model> --effort <level> "Your prompt"  # Block up to 180s; exits 124 without killing worker
```

Every `spawn` prints a header line on `stdout` containing the session handle and active model (plus the response when `-w`/`--wait` finishes):

```text
[subagent id=codex-a3f9c2 provider=codex model=gpt-6.3-astra status=running turn=1]
```

Useful options on `spawn`:

- `--name <alias>`: Attach a unique human-readable alias (for example `--name reviewer`) so follow-ups can address it by name or ID.
- `--cwd <dir>`: Run in a specific directory instead of the current working directory.
- `--model <model>` / `--effort <level>`: Set the model or reasoning effort; without it, the provider's default applies (short names like `--model neon` resolve against the provider's ACP model list).
- `-w, --wait`: Wait for the turn to finish or pause on a permission request.
- `--timeout <seconds>`: Valid only with `--wait`; returns exit code `124` without stopping the worker if the turn is still running.
- `-f, --prompt-file <path>`: Read a long or multiline prompt from a file (or pass `-f -` / omit the positional prompt to read from stdin). Prefer `--prompt-file` over shell redirections or `$(...)` substitutions so command-prefix permission rules stay matched.
- `--json`: Return structured JSON (`id`, `provider`, `model`, `model_name`, `effort`, `mode`, `session_id`, `cwd`, `turn`, `ok`, `status`, `stop_reason`, `response`, `error`, `notices`, `duration_seconds`, plus telemetry `tool_calls`, `files_touched`, and provider-reported `usage`, `cost`, `context`).

If the provider reaches its output token limit, waiting prints the partial response and exits with code 1. JSON reports `status: "incomplete"` and `stop_reason: "max_tokens"`. Use the returned session ID to continue with `send`. A failed turn also prints whatever response it produced before the error.

## Async orchestration, event streams, and mid-turn control

Kick off multiple subagents in parallel, inspect structured JSONL events or live activity while they run, steer or cancel them mid-turn, and wait for results:

```bash
subagent spawn neon --effort <level> --name design "Review the API design"
subagent spawn sol --effort <level> --name tests "Find missing edge-case tests"
subagent events design                       # Print saved structured JSONL events for the session
subagent events design --follow              # Stream live JSONL events until turn finishes or pauses
subagent events design --since 12            # Incremental cursor polling for events with seq > 12
subagent show design --activity              # Human-readable recent timeline, telemetry, and partial output
subagent steer tests "Focus on auth.py"      # Inject mid-turn guidance into a running turn
subagent cancel design                       # Cleanly interrupt the in-flight turn (keeps worker warm)
subagent wait --any design tests             # Return as soon as any one finishes or needs permission
subagent wait design tests --timeout 60      # Bounded wait; exits 124 on timeout without stopping workers
```

- `subagent events <id>` emits machine-readable NDJSON/JSONL (`seq`, `ts`, `session`, `turn`, `turn_id`, `type`, plus full structured fields for `turn_start`, `status`, `tool_call`, `tool_call_update`, `plan`, `thought`, `message_delta`, `permission_request`, `permission_decision`, `steer`, `cancel`, `usage`, `turn_end`). Filter with `--turn N`, `--since SEQ`, or `--tail N`; pass `-f`/`--follow` (optionally with `--timeout S`) to stream live until the current turn settles.
- `subagent show <id>` reports live `turn_status`, `turn_elapsed_seconds`, `last_activity`, `capabilities`, `tool_calls`, `files_touched`, and provider-reported `usage`/`cost`/`context`. Add `--activity` (and optional `--tail N`) for the recent timeline and partial response.
- `subagent wait <id>...` returns immediately if a session already finished (reading its saved turn output) or paused on a permission request (exit code 3). With `--any`, it returns immediately if any given session has already settled, otherwise waits until the first running session finishes or pauses. `wait --timeout` exits with code `124` and leaves running workers untouched while printing each still-running session's `last_activity`. Without `--timeout` it waits as long as the turn runs, but fails with exit code 1 if a running worker accepts no connections for 15 seconds.
- `subagent cancel <id>` sends ACP `session/cancel` to stop only the current turn while preserving session context and keeping the worker warm. Use `subagent stop --force <id>` to kill the worker process in the middle of a turn.
- `subagent steer <id> "message"` (also accepts `-f <path>` / `-f -`) injects a steering message into an active turn (`claude` and `codex` via ACP `_session/steering`, `agy` via mid-turn `session/prompt` handoff; check `steering=yes/no` in `subagent providers`).

## Send follow-up messages

Pass the exact `id` (or `--name` alias) returned by `spawn` to continue the exact same session with full prior context in its original working directory:

```bash
subagent send codex-a3f9c2 "Now add a unit test for the edge case you found."
subagent send -w codex-a3f9c2 "Now add a unit test for the edge case you found."
```

Follow-ups talk directly to the warm background worker over a local Unix socket (skipping CLI and MCP startup). Without `--wait`, `send` fails fast if a turn is already active. With `-w`/`--wait`, `send` serializes behind an in-flight turn (and if `--timeout` expires before dispatch or completion, it exits `124` without killing the active turn). If the worker has already stopped or idled out (default 30 minutes), `send` transparently starts a fresh worker and resumes the provider's native session from disk. A session keeps the model it was spawned with; to use another one, spawn a new session. `send` accepts `--prompt-file`, `--effort`, `-w`/`--wait`, `--timeout`, and `--json`.

## Answer permission requests

Each provider settles most tool calls itself (`claude` auto mode and its sandbox, `codex` sandbox and its configured approvals reviewer, `agy` auto mode). When one would normally ask the user, the turn pauses and `wait` (or `spawn`/`send`/`allow`/`deny` with `-w`) exits with code 3 and prints the request:

- Judge the request as you would judge the same tool call of your own. If you would ask the user before doing it yourself, ask them now.
- Run the printed `subagent allow <session> <request-id> '<operation JSON>'` command on its own (add `-w` if you want it to block until the turn settles again). The JSON contains the provider, session working directory and full ACP permission request. The worker checks both the request ID and the exact operation. `subagent show <session>` prints the command again.
- Long edits use the same approval flow. If the reviewing interface clips the operation, inspect the complete command before approving. If the shell cannot accept a command that large, deny the request and have the agent submit smaller edits that can each be reviewed.
- `deny` is always safe.
- Both `allow` and `deny` return immediately with `status=running` by default (pass `-w`/`--wait`, optionally with `--timeout`, to wait for the rest of the turn). While a request is pending, `send` is refused; `list` and `show` show `needs-permission`. A request nobody answers is denied after `--permission-timeout` seconds (on `spawn`/`send`; default `$SUBAGENT_PERMISSION_TIMEOUT` or 1800), and any further request in that turn is denied at once.

## Inspect, stop, attach, and clean up sessions

```bash
subagent list                # Sessions for the current working directory (shows model, status, live activity)
subagent list --all          # Sessions across all directories
subagent show <id>           # Print saved metadata, capabilities, telemetry, worker status, and live last_activity
subagent show <id> --activity # Also print the recent tool/progress timeline and partial/latest response
subagent events <id>         # Print structured JSONL event stream (add -f/--follow to stream live)
subagent stop <id>...        # Stop workers (and the sessions they spawned), keeping history resumable; refuses if any of them is mid-turn
subagent stop --all          # Stop all running background workers; same condition
subagent stop --force <id>   # Stop even mid-turn; anything waiting for that turn exits with an error
subagent attach <id>         # Take over a session interactively in its native CLI
subagent rm <id>...          # Stop workers and forget the sessions (and the sessions they spawned)
subagent update              # Install the pinned ACP adapter versions (claude-agent-acp, codex-acp); does nothing if they are installed
```

## Sandbox and invocation hygiene

- `subagent` launches another provider CLI that needs outbound API access, its own credential/session files, and its own sandbox. Run `subagent ...` as its own standalone command (do not chain unrelated shell commands with `&&`, `;`, `|`, or `$(...)`) so allowlist and sandbox-exclusion prefix rules match cleanly.
- Host sandbox settings on this machine (auto-allowed subcommands: `spawn`, `send`, `wait`, `events`, `cancel`, `steer`, `providers`, `list`, `show`, `stop`, `rm`, `deny`; `allow` is intentionally excluded so approvals are always reviewed):
  - **Claude Code**: `subagent` and `subagent *` are already in `sandbox.excludedCommands` and the subcommands above are in `permissions.allow`. Run `subagent ...` directly **without** `dangerouslyDisableSandbox`—passing `dangerouslyDisableSandbox` forces an unnecessary permission prompt.
  - **Codex**: Run `subagent` with escalated command execution; `~/.codex/rules/subagent.rules` auto-allows the subcommands above.
  - **Antigravity (`agy`)**: Run `subagent` with `BypassSandbox: true`; `~/.gemini/antigravity-cli/settings.json` auto-allows the subcommands above.
- Each provider enforces its own policy under your settings (`claude` uses `claude-agent-acp` in `auto` mode with your `~/.claude/settings.json` sandbox; `codex` preserves the active mode reported by `codex-acp`, including read-only, workspace-write and agent auto-review; `agy` uses `agy acp --sandbox` in `auto` mode), never unrestricted host bypass. If Codex reports full access or a mode whose sandbox cannot be verified, the worker stops before sending the prompt. The current adapter reports custom profiles by name only. Managed npm adapters live in `~/.local/share/subagent/acp/`, and are pinned to exact versions (`acp_version` in `~/.dotfiles/bin/subagent`). They are installed by `subagent update`, or on the next `spawn`/`send` when missing or not at the pinned version; they never update on their own. To upgrade one, change its pin and run `subagent update`.
- Sessions spawned from inside a subagent record it as their parent; stopping or removing the parent (or its worker idling out) stops them too. A parent does not idle out while a session it spawned is mid-turn.
- Avoid spawning your own provider unless specifically requested; prefer native subagents for same-provider delegation and `subagent` for cross-provider delegation.
