# Ticket backends

The run contract touches tickets through exactly **five operations** plus a raw escape hatch. A backend is one script exposing them, plus one prompt snippet telling the agent how to call them.

## The interface

```
backends/<name>.sh <op> [args...]

list-workable <project>                 # open, todo-like, UNASSIGNED issues → one JSON object per line:
                                        #   {"id": ..., "title": ..., "priority": ..., "description": ...}
create <project> <title> <body> [prio]  # → prints new issue id
claim <id>                              # → In Progress
complete <id>                           # → Done / closed
comment <id> <body>
```

Plus an escape hatch for anything beyond the five ops (e.g. listing owner-reserved issues before a `waiting` exit). Conventions every backend must honor:

- **Owner-reserved = assigned.** `list-workable` returns only unassigned issues; an issue with any assignee belongs to the owner and is never touched by agents.
- Errors go to stderr with a nonzero exit; stdout is data only.
- User text is never string-interpolated into queries — pass it via variables/args.

## Linear (`backends/linear.sh`)

Implemented with plain `curl` against `https://api.linear.app/graphql` — no node, no SDK. Auth is `LINEAR_API_KEY` from the environment or `.env`. All user text travels through GraphQL variables. Escape hatch: `linear.sh query '<graphql>'`.

- workable queue: unassigned issues in `unstarted`/`backlog` states, filtered by project name
- `claim`/`complete` resolve the team's workflow states by type (`started`/`completed`), preferring the names "In Progress"/"Done"
- `create` resolves the team (from `config.json` `linear_team_key`) and project by name

## GitHub Issues (planned)

Not yet shipped. The shape it will take: wrap the `gh` CLI (`gh issue list --search "no:assignee"`, `gh issue create/close/comment`, an `in-progress` label for claim), with `"backend": "github"` and a `github_repo` field in the project file. The interface above already accommodates it.

## Adding a backend

1. `backends/<name>.sh` implementing the five ops + escape hatch.
2. `backends/<name>.prompt.md` — the snippet rendered into the run contract's `{{BACKEND_INSTRUCTIONS}}` placeholder. It must include: the ready-made commands, the owner-reserved rule, and the access-verification step ("verify access FIRST with a cheap call; unreachable after 3 attempts over 5 min → exit `blocked`").
3. A credential check in `orb doctor`.
4. Set `"backend": "<name>"` in a project file (or `default_backend` in `config.json`).
