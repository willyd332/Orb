# Orb

Orb launches **long-running autonomous Claude Code sessions** that work tickets from your Linear project for N wall-clock hours. One command starts a headless agent that picks up unassigned issues, does the work in your repo, closes them with comments, and repeats until its deadline — while a lightweight sidecar keeps it alive, lets you pause/resume/steer mid-run, and survives crashes and reboots without losing context.

```
orb start myproject --hours 4 --directive "Build the CSV export feature"
```

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/willyd332/Orb/main/install.sh | bash
orb init
```

Or manually: `git clone https://github.com/willyd332/Orb.git && cd Orb && ./orb init`

Requirements: macOS or Linux, [Claude Code](https://claude.com/claude-code) (`claude` CLI), `python3`, `curl`, `git`, `uuidgen`. A [Linear](https://linear.app) account with a personal API key. Optional: `jq` (pretty `orb watch`), OpenAI's `codex` CLI (GPT models).

> **Name collision:** OrbStack also installs an `orb` command. If you use OrbStack, alias this tool instead: `alias orb-run='~/.orb/orb'`.

## 60-second quickstart

```bash
orb init                  # deps check, Linear API key, pick your team
orb new myproject         # source repo path + Linear project name
orb start myproject --hours 2 --directive "Fix the flaky auth tests"
orb watch myproject       # live output (Ctrl-C detaches; run continues)
orb status                # health, current ticket, time left
```

The agent claims the highest-priority **unassigned** Todo/Backlog issue in your Linear project, works it in your repo, completes it with a comment, and loops. No open issues? It decomposes your directive into issues first.

## The `--hours` dial

The budget is a wall-clock deadline AND a depth calibration:

| Hours | Behavior |
|---|---|
| < 2 | minimal viable, happy path, no test suite |
| 2–8 | working code + basic tests + one review pass |
| 8–20 | full tests, review, iterate on findings |
| 20+ | adversarial review, edge cases, docs, polish until deadline |

## Steering a live run

```bash
orb pause myproject               # graceful checkpoint at next boundary (≤20 min)
orb pause myproject --force       # now
orb resume myproject --note "Focus on the API tickets first"
orb resume myproject --hours 3    # grant a new budget
orb stop myproject                # graceful finish
orb kill myproject                # immediate
```

Pause/resume reattach the **same Claude session** — context survives interruptions, crashes, and reboots. You can also append instructions to `runs/<project>/<run-id>/directives.md` while it runs; the agent reads them at every ticket boundary.

## Run states & recovery

`running → pausing → paused/waiting → running …` then `stopped | completed | crashed`

| State | Meaning | Fix |
|---|---|---|
| paused | session closed, hours frozen, sidecar alive | `orb resume` |
| waiting | only owner-reserved/external work remains (each blocker has a comment) | unblock, then `orb resume` |
| crashed | auto-resume budget (3) exhausted, or ticket backend unreachable | `orb resume` grants a fresh budget |
| ⚠ stale | processes dead (reboot) | `orb resume` recovers everything |

Crashes auto-resume up to 3 times with the same session. Claude five-hour rate limits auto-resume once when the window resets; other limits ask for a manual `orb resume`.

## Reserving issues for yourself

Assign yourself to any Linear issue and agents will never touch it — agent-workable means **unassigned** + Todo/Backlog. When only your reserved work remains, the run exits `waiting` instead of inventing filler.

## Permission modes

- `--auto` (default): accepts edits, enables Bash/web tools
- `--safe`: command allowlist from `config.json`
- `--yolo`: skips ALL permission checks — **only for repos and machines you can afford to lose**

Note on trust: the run agent inherits your `LINEAR_API_KEY` (it needs it to work tickets). Treat any run — especially `--yolo` — as having full access to that key and to the source repo.

## Dashboard (optional)

Orb can push run status to a web endpoint every 5 minutes and poll it for remote pause/resume/directive commands — any ~50-line server satisfies the contract. See [docs/dashboard-contract.md](docs/dashboard-contract.md). Leave it unconfigured and orb works fully standalone.

## More

- [CHEATSHEET.md](CHEATSHEET.md) — full command reference and troubleshooting
- [docs/backends.md](docs/backends.md) — the ticket-backend interface (Linear today; GitHub Issues planned)
- `orb help <command>` — detailed per-command help
- `orb doctor` — diagnose your setup

## License

MIT
