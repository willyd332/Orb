# orb — quick reference

Works from any directory. Runs live in this repo; work happens in each project's source repo.

## Commands

```
orb init                       # first-time setup (deps, Linear key, team)
orb start <project> --hours N [--directive "..."] [--model opus|sonnet|haiku|gptsol|gpt-*] [--yolo|--auto|--safe]
orb status [project]           # health, current ticket, time left, warnings
orb watch <project>            # live session output (Ctrl-C to detach; run continues)
orb pause <project> [--force]  # graceful checkpoint at next boundary (--force = now)
orb resume <project> [--note "new instructions"] [--hours N]
orb stop <project>             # graceful finish: checkpoint, comment, exit
orb kill <project>             # immediate; may leave a ticket In Progress
orb new <name>                 # register a project (source path + Linear project)
orb doctor                     # check dependencies and credentials
orb clean                      # purge finished run dirs >14 days old
orb help [command]             # detailed help
```

## The N-hours dial

Wall-clock deadline AND depth calibration:

| Hours | Behavior |
|---|---|
| < 2 | minimal viable, happy path, no test suite |
| 2–8 | working code + basic tests + one review pass |
| 8–20 | full tests, review, iterate on findings |
| 20+ | adversarial review, edge cases, docs, polish until deadline |

Early exit only if the queue is empty and the directive is genuinely done.

## Steering a live run

- `orb resume --note "..."` (while paused) or edit `runs/<project>/<run-id>/directives.md` directly (while running) — the agent reads it at every ticket boundary (≤20 min). Later entries override earlier ones.
- If a dashboard is configured: pause / resume / set-directive commands are picked up within ~5 min (see docs/dashboard-contract.md).
- Change the deadline: `orb resume --hours N` from paused.

## States (orb status shows these)

`running → pausing → paused/waiting → running …` then `stopped | completed | crashed`.
- **paused** — session closed, hours frozen, sidecar alive; `orb resume` continues the same session. Five-hour Claude limits auto-resume once at reset +60s; weekly/unknown limits and a rejected automatic attempt require manual resume. `orb stop` cancels a pending automatic recovery.
- **waiting** — only owner-reserved or externally-blocked work remains; hours frozen, sidecar alive. Each blocking issue has a comment naming the dependency. `orb resume` after unblocking.
- **crashed** — auto-resume budget (3) exhausted or agent reported `blocked` (= ticket backend unreachable); `orb resume` gives a fresh budget.
- **⚠ stale** — processes dead (reboot/crash); `orb resume` recovers everything.

## Reserving issues for yourself

Assign yourself to any issue → agents never touch it (agent-workable = **unassigned** + Todo/Backlog). When only your reserved work remains, the run exits `waiting` instead of inventing filler.

## Async external jobs (batch APIs, CI, long builds)

Agents don't poll-block: the job handle goes in an issue comment, the issue stays In Progress, and other tickets get worked in the meantime. Pending jobs are checked at every ticket boundary; if everything is waiting, the agent checks every ~10 min. If the deadline lands mid-wait, every pending job id is recorded in issue comments for the next run.

## Permission modes

- Claude: `--yolo` skips checks; `--auto` accepts edits and enables Bash/web tools; `--safe` uses the command allowlist in `config.json`.
- Codex: `--auto` and `--yolo` both use full autonomous access; `--safe` fails closed as unsupported.

## Model routing

- No `--model` → Claude `opus`.
- Claude aliases and other non-OpenAI names → Claude unchanged.
- Configured aliases in `config.json` (`gptsol`, `gpt5.5`, ...) → the mapped Codex models.
- Raw `gpt-*`, `o<number>*`, and `codex-*` names → Codex unchanged.
- Codex requires a saved `codex login` session.

## Where things are

- `projects/<name>.json` — source_path, Linear project name, notes (build/test commands, push policy)
- `runs/<project>/<run-id>/` — `session.log` (full transcript), `state.json` (current ticket), `run.json` (lifecycle), `prompt.md` (the contract)
- `KNOWLEDGE.md` in each source repo — accumulated decisions and gotchas
- Ticket history — your Linear project (every ticket gets a completion or checkpoint comment)

## If something looks wrong

1. `orb status` — it names the problem and the fix.
2. `orb doctor` — checks binaries and credentials.
3. Sidecar dead but session alive → `orb resume` repairs it.
4. Run finished but shouldn't have → `orb status` shows `completed`; start a new run — the ticket backend + KNOWLEDGE.md carry all state, nothing is lost between runs.
5. Full transcript: `runs/<project>/<run-id>/session.log`; sidecar events: `heartbeat.log`.
