#!/usr/bin/env bash
# lib.sh — shared functions for orb and heartbeat.sh

ORB_ROOT="${ORB_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
CONFIG="$ORB_ROOT/config.json"

now_iso() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# macOS date can't parse ISO Z suffixes; python3 is correct
iso_epoch() {
  python3 -c "from datetime import datetime; print(int(datetime.fromisoformat('$1'.replace('Z','+00:00')).timestamp()))" 2>/dev/null || echo 0
}

epoch_iso() {
  python3 - "$1" <<'PY' 2>/dev/null || true
from datetime import datetime, timezone
import sys
print(datetime.fromtimestamp(int(sys.argv[1]), timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
PY
}

pid_alive() { [[ -n "${1:-}" && "${1:-}" != "null" ]] && kill -0 "$1" 2>/dev/null; }

log() { echo "[$(now_iso)] $*"; }

# ---------- orb UI: blue spinning orbs (interactive TTY only) ----------
# Escapes are resolved ONCE, against the script's real stdout. A `[[ -t 1 ]]`
# inside $(...) sees the capture pipe, not the terminal, so it must never be
# used in the color helpers. When stdout is a pipe/file or NO_COLOR is set, every
# ORB_* string is empty and orb_say/orb_alive fall back to plain text — logs, the
# dashboard, and anything parsing orb's output stay byte-for-byte unchanged.
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  ORB_BLUE=$'\033[38;5;39m';  ORB_GREEN=$'\033[38;5;46m'
  ORB_RED=$'\033[38;5;196m';  ORB_YEL=$'\033[38;5;220m'
  ORB_DIM=$'\033[2m';         ORB_OFF=$'\033[0m';  ORB_TTY=1
else
  ORB_BLUE=; ORB_GREEN=; ORB_RED=; ORB_YEL=; ORB_DIM=; ORB_OFF=; ORB_TTY=
fi
ORB_FRAMES=(◐ ◓ ◑ ◒)   # whole-glyph array — bash 3.2 slices strings by byte

orb_say() {  # blue orb headline on a TTY; plain text when piped
  if [[ -n "$ORB_TTY" ]]; then printf '%s◉%s %s\n' "$ORB_BLUE" "$ORB_OFF" "$*"
  else printf '%s\n' "$*"; fi
}

orb_alive() {  # green "alive" / red "dead" for a pid
  if pid_alive "$1"; then printf '%salive%s' "$ORB_GREEN" "$ORB_OFF"
  else printf '%sdead%s' "$ORB_RED" "$ORB_OFF"; fi
}

orb_spin() {  # orb_spin <label> <cmd...> : spin a blue orb until cmd exits
  local label="$1"; shift
  [[ -n "$ORB_TTY" ]] || { "$@"; return; }
  "$@" & local pid=$! i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf '\r%s%s%s %s' "$ORB_BLUE" "${ORB_FRAMES[i%4]}" "$ORB_OFF" "$label"
    i=$((i+1)); sleep 0.12
  done
  wait "$pid"; local rc=$?
  local col="$ORB_GREEN"; [[ $rc -eq 0 ]] || col="$ORB_RED"
  printf '\r%s◉%s %s\033[K\n' "$col" "$ORB_OFF" "$label"
  return $rc
}

orb_boot() {  # orb_boot <label> [frames] : short decorative spin-up, TTY only
  local label="$1" n="${2:-8}" i=0
  [[ -n "$ORB_TTY" ]] || return 0
  while [[ $i -lt $n ]]; do
    printf '\r%s%s%s %s' "$ORB_BLUE" "${ORB_FRAMES[i%4]}" "$ORB_OFF" "$label"
    i=$((i+1)); sleep 0.08
  done
  printf '\r\033[K'
}

# resolve_model <requested-model>
# Emits: <provider><TAB><provider-native-model>. Configured aliases win;
# official OpenAI model prefixes route to Codex; everything else retains the
# historical Claude pass-through behavior.
resolve_model() {
  python3 - "$CONFIG" "$1" <<'PY'
import json, re, sys

config_path, requested = sys.argv[1:3]
try:
    aliases = json.load(open(config_path)).get("model_aliases") or {}
except (OSError, json.JSONDecodeError, TypeError):
    aliases = {}

entry = aliases.get(requested)
if isinstance(entry, dict) and entry.get("provider") and entry.get("model"):
    print(f"{entry['provider']}\t{entry['model']}")
elif re.match(r"^(?:gpt-|o[0-9]|codex-)", requested, re.IGNORECASE):
    print(f"codex\t{requested}")
else:
    print(f"claude\t{requested}")
PY
}

# detect_terminal_rate_limit <session.log>
# Emits: <rateLimitType><TAB><resetsAt> only when the newest Claude process
# segment ended in a structured rate-limit 429. Non-blocking overage telemetry
# and stale events from earlier resume segments are ignored.
detect_terminal_rate_limit() {
  python3 - "$1" <<'PY'
import json, sys

candidate = None
terminal_429 = False
try:
    lines = open(sys.argv[1])
except OSError:
    raise SystemExit(0)

for line in lines:
    try:
        event = json.loads(line)
    except (json.JSONDecodeError, TypeError):
        continue
    if event.get("type") == "system" and event.get("subtype") == "init":
        candidate = None
        terminal_429 = False
    elif event.get("type") == "rate_limit_event":
        info = event.get("rate_limit_info") or {}
        overage_allowed = (
            info.get("overageStatus") == "allowed"
            and (info.get("isUsingOverage") or info.get("overageInUse"))
        )
        if info.get("status") == "rejected" and not overage_allowed:
            candidate = info
    elif event.get("type") == "result":
        terminal_429 = bool(
            event.get("is_error")
            and event.get("api_error_status") == 429
            and event.get("terminal_reason") == "api_error"
        )

if terminal_429 and candidate:
    kind = candidate.get("rateLimitType") or "unknown"
    reset = candidate.get("resetsAt")
    print(f"{kind}\t{'' if reset is None else reset}")
PY
}

# Claude's stream-json rate-limit schema must never classify another provider's
# failures, even if a future provider emits superficially similar event names.
detect_run_terminal_rate_limit() {
  local run_dir="$1"
  [[ "$(run_provider "$run_dir")" == "claude" ]] || return 0
  detect_terminal_rate_limit "$run_dir/session.log"
}

# record_rate_limit_pause <run_dir> <type> <resets_at_epoch> [now_epoch]
# Freezes the run budget and records either one scheduled five-hour recovery
# or a manual-resume requirement. A reset window that already used its one
# automatic attempt is never scheduled again.
record_rate_limit_pause() {
  local run_dir="$1" kind="$2" reset="${3:-}" now="${4:-$(date +%s)}"
  local run_json="$run_dir/run.json"
  local previous_reset previous_attempted auto_at=null attempted=false manual=true
  previous_reset=$(jget "$run_json" rate_limit_resets_at)
  previous_attempted=$(jget "$run_json" rate_limit_auto_resume_attempted false)

  if [[ "$kind" == "five_hour" && "$reset" =~ ^[0-9]+$ ]]; then
    if [[ "$previous_reset" == "$reset" && "$previous_attempted" =~ ^(True|true)$ ]]; then
      attempted=true
    else
      auto_at=$(( reset + 60 ))
      (( auto_at < now + 60 )) && auto_at=$(( now + 60 ))
      manual=false
    fi
  fi

  freeze_remaining "$run_dir"
  atomic_write "$run_dir/control" "pause"
  jset "$run_json" rate_limit_type "$kind"
  if [[ "$reset" =~ ^[0-9]+$ ]]; then
    jset "$run_json" rate_limit_resets_at "$reset" json
  else
    jset "$run_json" rate_limit_resets_at null json
  fi
  jset "$run_json" rate_limit_auto_resume_at "$auto_at" json
  jset "$run_json" rate_limit_auto_resume_attempted "$attempted" json
  jset "$run_json" rate_limit_manual_resume_required "$manual" json
  jset "$run_json" status paused
}

# restore_remaining_deadline <run_dir> [now_epoch]
restore_remaining_deadline() {
  local run_dir="$1" now="${2:-$(date +%s)}" remaining deadline
  remaining=$(jget "$run_dir/run.json" hours_remaining)
  [[ -n "$remaining" && "$remaining" != "None" && "$remaining" != "null" ]] || return 1
  deadline=$(python3 - "$remaining" "$now" <<'PY'
from datetime import datetime, timezone, timedelta
import sys
remaining, now = float(sys.argv[1]), int(sys.argv[2])
deadline = datetime.fromtimestamp(now, timezone.utc) + timedelta(hours=remaining)
print(deadline.strftime('%Y-%m-%dT%H:%M:%SZ'))
PY
) || return 1
  jset "$run_dir/run.json" deadline "$deadline"
}

# prepare_rate_limit_auto_resume <run_dir> [now_epoch]
# Consumes a due five-hour recovery attempt before Claude is launched, so a
# rapid second rejection cannot schedule the same reset window again.
prepare_rate_limit_auto_resume() {
  local run_dir="$1" now="${2:-$(date +%s)}"
  local run_json="$run_dir/run.json"
  local status kind due attempted manual
  status=$(jget "$run_json" status)
  kind=$(jget "$run_json" rate_limit_type)
  due=$(jget "$run_json" rate_limit_auto_resume_at)
  attempted=$(jget "$run_json" rate_limit_auto_resume_attempted false)
  manual=$(jget "$run_json" rate_limit_manual_resume_required false)
  [[ "$status" == "paused" && "$kind" == "five_hour" ]] || return 1
  [[ "$due" =~ ^[0-9]+$ && "$attempted" =~ ^(False|false)$ ]] || return 1
  [[ "$manual" =~ ^(False|false)$ && "$now" -ge "$due" ]] || return 1

  restore_remaining_deadline "$run_dir" "$now" || return 1
  jset "$run_json" rate_limit_auto_resume_attempted true json
  jset "$run_json" rate_limit_auto_resume_at null json
  jset "$run_json" pause_requested_at null json
  atomic_write "$run_dir/control" "run"
  rm -f "$run_dir/exit"
  jset "$run_json" status running
}

# jget <file> <dot.path> [default]
jget() {
  python3 - "$1" "$2" "${3:-}" <<'PY'
import json, sys
f, path, default = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    v = json.load(open(f))
    for k in path.split('.'):
        v = v[k]
    print(default if v is None else v)
except Exception:
    print(default)
PY
}

# jset <file> <key> <value> [str|json] — atomic read-modify-write
jset() {
  python3 - "$1" "$2" "$3" "${4:-str}" <<'PY'
import json, sys, os
f, key, val, typ = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
try:
    d = json.load(open(f))
except Exception:
    d = {}
d[key] = json.loads(val) if typ == 'json' else val
from datetime import datetime, timezone
d['updated_at'] = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
tmp = f + '.tmp'
with open(tmp, 'w') as fh:
    json.dump(d, fh, indent=2)
    fh.write('\n')
os.replace(tmp, f)
PY
}

# Provider-neutral accessors keep pre-provider run files resumable.
run_provider() {
  jget "$1/run.json" provider claude
}

run_pid() {
  local pid
  pid=$(jget "$1/run.json" agent_pid)
  [[ -n "$pid" ]] || pid=$(jget "$1/run.json" claude_pid)
  printf '%s\n' "$pid"
}

set_run_pid() {
  local run_dir="$1" pid="$2"
  jset "$run_dir/run.json" agent_pid "$pid" json
  # Preserve the historical field for Claude runs and external readers during
  # the schema transition. Codex runs never masquerade as Claude runs.
  if [[ "$(run_provider "$run_dir")" == "claude" ]]; then
    jset "$run_dir/run.json" claude_pid "$pid" json
  fi
}

# session_tokens_out <run_dir>
# Claude reports exact segment totals in result events; incomplete segments keep
# the established estimate. Codex reports exact totals per completed turn.
session_tokens_out() {
  python3 - "$1" "$(run_provider "$1")" <<'PY'
import json, os, sys

run_dir, provider = sys.argv[1:3]
path = os.path.join(run_dir, "session.log")
total = seg_chars = seg_think = 0
try:
    lines = open(path)
except OSError:
    print(0)
    raise SystemExit

for line in lines:
    try:
        event = json.loads(line)
    except Exception:
        continue
    kind = event.get("type")
    if provider == "codex":
        if kind == "turn.completed":
            total += (event.get("usage") or {}).get("output_tokens") or 0
        continue
    if kind == "assistant":
        for block in (event.get("message") or {}).get("content") or []:
            block_type = block.get("type")
            if block_type == "text":
                seg_chars += len(block.get("text", ""))
            elif block_type == "tool_use":
                seg_chars += len(json.dumps(block.get("input", {})))
    elif kind == "system":
        subtype = event.get("subtype")
        if subtype == "thinking_tokens":
            seg_think += event.get("estimated_tokens_delta") or 0
        elif subtype == "init":
            total += seg_chars // 4 + seg_think
            seg_chars = seg_think = 0
    elif kind == "result":
        total += (event.get("usage") or {}).get("output_tokens") or 0
        seg_chars = seg_think = 0

print(total if provider == "codex" else total + seg_chars // 4 + seg_think)
PY
}

# atomic_write <file> <content>
atomic_write() {
  printf '%s\n' "$2" > "$1.tmp" && mv "$1.tmp" "$1"
}

load_env() {
  # LINEAR_API_KEY and dashboard settings come from .env ONLY — no machine-
  # specific fallbacks. `orb init` writes the file.
  if [[ -f "$ORB_ROOT/.env" ]]; then
    set -a; source "$ORB_ROOT/.env"; set +a
  fi
}

dashboard_url() {
  # ORB_DASHBOARD_URL overrides config (useful for pointing at a test server).
  # NOTE: configure the FINAL url — some hosts strip Authorization headers on
  # naked-domain → www redirects, so use the www form if your host does that.
  echo "${ORB_DASHBOARD_URL:-$(jget "$CONFIG" dashboard_url)}"
}

# push_dashboard <run_dir> <active|idle>
push_dashboard() {
  local run_dir="$1" sysstate="$2"
  local url; url="$(dashboard_url)"
  [[ -z "$url" || -z "${ORB_DASHBOARD_API_KEY:-}" ]] && return 0
  local src started commits=0
  src=$(jget "$run_dir/run.json" source_path)
  started=$(jget "$run_dir/run.json" started_at)
  if [[ -n "$src" && -d "$src" ]]; then
    commits=$(git -C "$src" rev-list --count --all --since="$started" 2>/dev/null || echo 0)
  fi
  local payload tokens
  tokens=$(session_tokens_out "$run_dir")
  payload=$(python3 - "$run_dir" "$sysstate" "$commits" "$tokens" <<'PY'
import json, sys, os
run_dir, sysstate = sys.argv[1], sys.argv[2]
commits, tokens = int(sys.argv[3] or 0), int(sys.argv[4] or 0)
def load(p):
    try: return json.load(open(p))
    except Exception: return {}

run = load(os.path.join(run_dir, 'run.json'))
state = load(os.path.join(run_dir, 'state.json'))
tasks = []
if sysstate == 'active' and state.get('current_ticket_id'):
    tasks = [{"id": str(state['current_ticket_id']),
              "title": state.get('current_ticket_title', ''),
              "status": "in_progress"}]
text = run.get('directive', '') or ''
extra = run.get('directive_extra', '')
if extra:
    text = f"{text} — {extra}" if text else extra
try: tickets_done = int(state.get('tickets_done') or 0)
except (TypeError, ValueError): tickets_done = 0
print(json.dumps({
    "status": {"system": {"state": sysstate},
               "current_cycle": {"cycle_id": run.get('run_id', ''),
                                 "current_tasks": tasks},
               "run_stats": {"run_id": run.get('run_id', ''),
                             "tokens_out": tokens,
                             "tickets_done": tickets_done,
                             "commits": commits}},
    "directives": {"text": text}}))
PY
)
  curl -s -X POST "$url/api/sync" \
    -H "Authorization: Bearer $ORB_DASHBOARD_API_KEY" \
    -H "Content-Type: application/json" \
    -d "$payload" --max-time 10 >/dev/null 2>&1 || true
}

# build_claude_flags <run_dir> — populates global CLAUDE_FLAGS array from run.json
build_claude_flags() {
  local run_dir="$1"
  local model perm
  model=$(jget "$run_dir/run.json" model opus)
  perm=$(jget "$run_dir/run.json" permission_mode auto)
  # No MCP servers: tickets go through the backend scripts (headless MCP is
  # OAuth-broken), and a slim tool surface keeps the session lean.
  atomic_write "$run_dir/mcp.json" '{"mcpServers":{}}'
  CLAUDE_FLAGS=(--model "$model" --add-dir "$ORB_ROOT"
                --output-format stream-json --verbose
                --mcp-config "$run_dir/mcp.json" --strict-mcp-config)
  case "$perm" in
    yolo) CLAUDE_FLAGS+=(--dangerously-skip-permissions) ;;
    auto) CLAUDE_FLAGS+=(--permission-mode acceptEdits --allowedTools "Bash,Agent,WebFetch,WebSearch") ;;
    safe) CLAUDE_FLAGS+=(--permission-mode acceptEdits --allowedTools "$(jget "$CONFIG" safe_allowed_tools)") ;;
  esac
}

# build_codex_flags <run_dir> — populates global CODEX_FLAGS.
# Orb's contract needs commits, ticket-backend network access, and writes to the
# run directory outside the source repo, so Codex auto and yolo both require the
# documented unsandboxed automation mode. There is no equivalent to Claude's
# command-level safe allowlist; fail closed instead of weakening that promise.
build_codex_flags() {
  local run_dir="$1" model perm
  model=$(jget "$run_dir/run.json" model)
  perm=$(jget "$run_dir/run.json" permission_mode auto)
  case "$perm" in
    auto|yolo)
      CODEX_FLAGS=(--json --model "$model" --dangerously-bypass-approvals-and-sandbox)
      ;;
    safe)
      printf '%s\n' "ERROR: Codex does not support Orb's command-level --safe allowlist; use Claude or choose --auto/--yolo" >&2
      return 2
      ;;
    *)
      printf '%s\n' "ERROR: unknown permission mode '$perm'" >&2
      return 2
      ;;
  esac
}

# _spawn_claude <run_dir> <src> <args...> — nohup claude in src dir, record PID
_spawn_claude() {
  local run_dir="$1" src="$2"; shift 2
  (
    cd "$src" || exit 1
    env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 nohup claude "$@" \
      >> "$run_dir/session.log" 2>&1 &
    echo $! > "$run_dir/.claude_pid"
  )
  local pid; pid=$(cat "$run_dir/.claude_pid" 2>/dev/null); rm -f "$run_dir/.claude_pid"
  [[ -z "$pid" ]] && { log "ERROR: failed to launch claude"; return 1; }
  set_run_pid "$run_dir" "$pid"
}

# start_claude <run_dir> — fresh session from prompt.md
start_claude() {
  local run_dir="$1"
  local src sid
  src=$(jget "$run_dir/run.json" source_path)
  sid=$(jget "$run_dir/run.json" session_id)
  build_claude_flags "$run_dir"
  _spawn_claude "$run_dir" "$src" -p "$(cat "$run_dir/prompt.md")" --session-id "$sid" "${CLAUDE_FLAGS[@]}"
}

# resume_claude <run_dir> <resume_prompt> — continue the recorded session
resume_claude() {
  local run_dir="$1" prompt="$2"
  local src sid
  # never attach a second process to a session that is still winding down
  local old_pid; old_pid=$(jget "$run_dir/run.json" claude_pid)
  if pid_alive "$old_pid"; then
    local w
    for w in $(seq 1 20); do pid_alive "$old_pid" || break; sleep 1; done
    pid_alive "$old_pid" && { kill "$old_pid" 2>/dev/null; sleep 2; }
  fi
  src=$(jget "$run_dir/run.json" source_path)
  sid=$(jget "$run_dir/run.json" session_id)
  build_claude_flags "$run_dir"
  _spawn_claude "$run_dir" "$src" -p --resume "$sid" "$prompt" "${CLAUDE_FLAGS[@]}"
}

# codex_start_state <session.log>
# Emits waiting|failed, or ready<TAB><thread-id>, for the latest Codex thread.
codex_start_state() {
  python3 - "$1" <<'PY'
import json, sys

thread_id = None
state = "waiting"
try:
    lines = open(sys.argv[1])
except OSError:
    print(state)
    raise SystemExit

for line in lines:
    try:
        event = json.loads(line)
    except (json.JSONDecodeError, TypeError):
        continue
    kind = event.get("type")
    if kind == "thread.started":
        thread_id = event.get("thread_id")
        state = "waiting"
    elif kind == "turn.started" and thread_id:
        state = "ready"
    elif kind in {"turn.failed", "error"} and thread_id:
        state = "failed"

if state == "ready" and thread_id:
    print(f"ready\t{thread_id}")
else:
    print(state)
PY
}

await_codex_start() {
  local run_dir="$1" pid="$2" observation state sid
  for _ in $(seq 1 100); do
    observation=$(codex_start_state "$run_dir/session.log")
    IFS=$'\t' read -r state sid <<< "$observation"
    case "$state" in
      ready)
        # Give an immediately rejected model/auth turn a brief chance to emit
        # its terminal event before declaring startup healthy.
        sleep 0.2
        observation=$(codex_start_state "$run_dir/session.log")
        IFS=$'\t' read -r state sid <<< "$observation"
        [[ "$state" == "ready" ]] || {
          log "ERROR: Codex initial turn failed"
          return 1
        }
        jset "$run_dir/run.json" session_id "$sid"
        return 0
        ;;
      failed)
        log "ERROR: Codex initial turn failed"
        return 1
        ;;
    esac
    pid_alive "$pid" || { log "ERROR: Codex exited before starting a turn"; return 1; }
    sleep 0.1
  done
  log "ERROR: timed out waiting for Codex thread startup"
  return 1
}

_spawn_codex() {
  local run_dir="$1" src="$2" mode="$3" prompt="${4:-}"
  local sid
  sid=$(jget "$run_dir/run.json" session_id)
  (
    cd "$src" || exit 1
    if [[ "$mode" == "fresh" ]]; then
      nohup codex exec "${CODEX_FLAGS[@]}" - < "$run_dir/prompt.md" \
        >> "$run_dir/session.log" 2>&1 &
    else
      nohup codex exec resume "${CODEX_FLAGS[@]}" "$sid" "$prompt" \
        >> "$run_dir/session.log" 2>&1 &
    fi
    echo $! > "$run_dir/.agent_pid"
  )
  local pid
  pid=$(cat "$run_dir/.agent_pid" 2>/dev/null); rm -f "$run_dir/.agent_pid"
  [[ -n "$pid" ]] || { log "ERROR: failed to launch Codex"; return 1; }
  set_run_pid "$run_dir" "$pid"
  if [[ "$mode" == "fresh" ]] && ! await_codex_start "$run_dir" "$pid"; then
    pid_alive "$pid" && kill "$pid" 2>/dev/null
    return 1
  fi
}

start_codex() {
  local run_dir="$1" src
  src=$(jget "$run_dir/run.json" source_path)
  build_codex_flags "$run_dir" || return
  _spawn_codex "$run_dir" "$src" fresh
}

resume_codex() {
  local run_dir="$1" prompt="$2" src sid old_pid
  old_pid=$(run_pid "$run_dir")
  if pid_alive "$old_pid"; then
    for _ in $(seq 1 20); do pid_alive "$old_pid" || break; sleep 1; done
    pid_alive "$old_pid" && { kill "$old_pid" 2>/dev/null; sleep 2; }
  fi
  src=$(jget "$run_dir/run.json" source_path)
  sid=$(jget "$run_dir/run.json" session_id)
  [[ -n "$sid" ]] || { log "ERROR: Codex run has no persisted thread ID"; return 1; }
  build_codex_flags "$run_dir" || return
  _spawn_codex "$run_dir" "$src" resume "$prompt"
}

start_agent() {
  case "$(run_provider "$1")" in
    claude) start_claude "$1" ;;
    codex)  start_codex "$1" ;;
    *)      log "ERROR: unknown run provider '$(run_provider "$1")'"; return 1 ;;
  esac
}

resume_agent() {
  case "$(run_provider "$1")" in
    claude) resume_claude "$1" "$2" ;;
    codex)  resume_codex "$1" "$2" ;;
    *)      log "ERROR: unknown run provider '$(run_provider "$1")'"; return 1 ;;
  esac
}

# resume_prompt <run_dir> <reason> <note>
resume_prompt() {
  local run_dir="$1" reason="$2" note="$3"
  local deadline; deadline=$(jget "$run_dir/run.json" deadline)
  cat <<EOF
Resuming your autonomous run ($reason). IMPORTANT: your deadline is now $deadline (UTC) — disregard any earlier deadline.
New instructions (also appended to $run_dir/directives.md): ${note:-none}
All other rules from your original run contract remain in force. Re-read $run_dir/prompt.md NOW, then check $run_dir/control and continue the ticket loop.
EOF
}

# start_sidecar <run_dir> — kill any prior sidecar, launch a fresh one
start_sidecar() {
  local run_dir="$1"
  local old; old=$(jget "$run_dir/run.json" sidecar_pid)
  pid_alive "$old" && kill "$old" 2>/dev/null && sleep 1
  nohup bash "$ORB_ROOT/heartbeat.sh" "$run_dir" >> "$run_dir/heartbeat.log" 2>&1 &
  jset "$run_dir/run.json" sidecar_pid "$!" json
}

# freeze_remaining <run_dir> — store unused hours at pause time
freeze_remaining() {
  local run_dir="$1"
  local deadline; deadline=$(jget "$run_dir/run.json" deadline)
  local remaining
  remaining=$(python3 -c "
from datetime import datetime, timezone
dl = datetime.fromisoformat('$deadline'.replace('Z','+00:00'))
print(round(max(0, (dl - datetime.now(timezone.utc)).total_seconds()) / 3600, 3))")
  jset "$run_dir/run.json" hours_remaining "$remaining" json
}
