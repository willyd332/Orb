#!/usr/bin/env bash
# heartbeat.sh <run_dir> — sidecar for one run.
# Liveness + escalation every 30s; dashboard push + remote-command poll every heartbeat_seconds.
set -uo pipefail

ORB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$ORB_ROOT/lib.sh"

RUN_DIR="${1:?usage: heartbeat.sh <run_dir>}"
RUN_JSON="$RUN_DIR/run.json"
load_env

TICK=30
PUSH_SECONDS=$(jget "$CONFIG" heartbeat_seconds 300)
PUSH_TICKS=$(( PUSH_SECONDS / TICK )); (( PUSH_TICKS < 1 )) && PUSH_TICKS=1
MAX_RESUMES=$(jget "$CONFIG" max_auto_resumes 3)

finalize() { # finalize <status> <active|idle> ; exits unless status=paused
  jset "$RUN_JSON" status "$1"
  push_dashboard "$RUN_DIR" "$2"
}

poll_commands() {
  local url; url="$(dashboard_url)"
  [[ -z "$url" || -z "${ORB_DASHBOARD_API_KEY:-}" ]] && return 0
  local resp
  resp=$(curl -s -f "$url/api/commands/pending" \
    -H "Authorization: Bearer $ORB_DASHBOARD_API_KEY" --max-time 10 2>/dev/null) || return 0
  [[ -z "$resp" || "$resp" == "[]" || "$resp" == "null" ]] && return 0
  # emit one line per command: id<TAB>type<TAB>payload_text
  local line cid ctype cpayload
  while IFS=$'\t' read -r cid ctype cpayload; do
    [[ -z "$cid" ]] && continue
    log "remote command: $ctype ($cid)"
    local st; st=$(jget "$RUN_JSON" status)
    case "$ctype" in
      pause)
        if [[ "$st" == "running" ]]; then
          atomic_write "$RUN_DIR/control" "pause"
          jset "$RUN_JSON" status pausing
          jset "$RUN_JSON" pause_requested_at "$(now_iso)"
        fi ;;
      resume|trigger)
        if [[ "$st" =~ ^(paused|waiting)$ ]]; then
          local remaining; remaining=$(jget "$RUN_JSON" hours_remaining)
          if [[ -n "$remaining" && "$remaining" != "None" && "$remaining" != "null" ]]; then
            local new_dl
            new_dl=$(python3 -c "
from datetime import datetime, timezone, timedelta
print((datetime.now(timezone.utc) + timedelta(hours=float('$remaining'))).strftime('%Y-%m-%dT%H:%M:%SZ'))")
            jset "$RUN_JSON" deadline "$new_dl"
          fi
          atomic_write "$RUN_DIR/control" "run"
          rm -f "$RUN_DIR/exit"
          jset "$RUN_JSON" status running
          jset "$RUN_JSON" resume_count 0 json   # owner intervention grants a fresh auto-resume budget
          jset "$RUN_JSON" rate_limit_auto_resume_at null json
          jset "$RUN_JSON" rate_limit_manual_resume_required false json
          jset "$RUN_JSON" pause_requested_at null json
          resume_agent "$RUN_DIR" "$(resume_prompt "$RUN_DIR" "remote resume from dashboard" "")" \
            && log "remote resume: relaunched session" \
            || log "remote resume FAILED"
        fi ;;
      set_directive)
        printf '\n## %s (dashboard directive)\n%s\n' "$(now_iso)" "$cpayload" >> "$RUN_DIR/directives.md"
        jset "$RUN_JSON" directive_extra "$cpayload" ;;
    esac
    curl -s -X DELETE "$url/api/commands/$cid" \
      -H "Authorization: Bearer $ORB_DASHBOARD_API_KEY" --max-time 10 >/dev/null 2>&1 || true
  done < <(ORB_CMDS="$resp" python3 - <<'PY'
import json, os
try:
    cmds = json.loads(os.environ.get('ORB_CMDS', '[]'))
    for c in cmds or []:
        payload = c.get('payload') or {}
        text = payload.get('text', '') if isinstance(payload, dict) else str(payload)
        line = f"{c.get('id','')}\t{c.get('type','')}\t{text}"
        print(line.replace('\n', ' '))
except Exception:
    pass
PY
)
}

log "sidecar starting for $RUN_DIR (push every ${PUSH_SECONDS}s)"
jset "$RUN_JSON" sidecar_pid "$$" json

i=0
while true; do
  status=$(jget "$RUN_JSON" status)
  provider=$(run_provider "$RUN_DIR")
  agent_pid=$(run_pid "$RUN_DIR")
  registered=$(jget "$RUN_JSON" sidecar_pid)
  deadline=$(jget "$RUN_JSON" deadline)
  now=$(date +%s)
  dl=$(iso_epoch "$deadline")

  # 0. usurped by a newer sidecar
  if [[ "$registered" != "$$" ]]; then
    log "usurped by sidecar $registered — exiting"
    exit 0
  fi

  # 0a. one scheduled recovery after a five-hour usage window resets
  if prepare_rate_limit_auto_resume "$RUN_DIR" "$now"; then
    log "five-hour limit reset reached — consuming the scheduled auto-resume"
    if resume_agent "$RUN_DIR" "$(resume_prompt "$RUN_DIR" "five-hour usage limit reset" "")"; then
      log "rate-limit auto-resume launched"
      push_dashboard "$RUN_DIR" active
    else
      log "rate-limit auto-resume launch FAILED — manual orb resume required"
      freeze_remaining "$RUN_DIR"
      atomic_write "$RUN_DIR/control" "pause"
      jset "$RUN_JSON" rate_limit_manual_resume_required true json
      jset "$RUN_JSON" status paused
      push_dashboard "$RUN_DIR" idle
    fi
    sleep "$TICK"; continue
  fi

  # 1. graceful-exit marker from the agent
  if [[ -f "$RUN_DIR/exit" ]]; then
    reason=$(tr -d '[:space:]' < "$RUN_DIR/exit")
    log "exit marker: $reason"
    # let the session finish winding down so a prompt resume can't double-attach it
    for _ in $(seq 1 15); do pid_alive "$agent_pid" || break; sleep 1; done
    case "$reason" in
      paused|waiting)
        freeze_remaining "$RUN_DIR"
        rm -f "$RUN_DIR/exit"
        finalize "$reason" idle   # stay alive: remote resume needs a live process
        sleep "$TICK"; continue ;;   # stale $status must not reach the liveness branch
      stopped)   finalize stopped idle;   exit 0 ;;
      completed)
        # if the owner asked for a pause, a 'completed' marker must not make the run
        # terminal — wrongly-terminal loses the run, wrongly-paused costs one cheap resume
        if [[ "$(tr -d '[:space:]' < "$RUN_DIR/control" 2>/dev/null)" == "pause" ]]; then
          log "marker 'completed' while control=pause — reconciling to paused"
          freeze_remaining "$RUN_DIR"
          rm -f "$RUN_DIR/exit"
          finalize paused idle
          sleep "$TICK"; continue
        else
          finalize completed idle; exit 0
        fi ;;
      blocked)
        jset "$RUN_JSON" blocked true json
        finalize crashed idle; exit 0 ;;   # never auto-resume a blocked run
      *) log "unknown exit reason '$reason' — treating as stopped"; finalize stopped idle; exit 0 ;;
    esac
  fi

  # 2. liveness: agent died without a marker (crash or premature wrap-up)
  if [[ "$status" =~ ^(running|pausing|stopping)$ ]] && ! pid_alive "$agent_pid"; then
    # if the owner already asked for pause/stop, a dead pid means the agent is
    # gone — finalize accordingly; never auto-resume against an owner command
    ctl=$(tr -d '[:space:]' < "$RUN_DIR/control" 2>/dev/null || echo run)
    if [[ "$ctl" == "pause" ]]; then
      log "$provider agent dead with control=pause — finalizing paused (no auto-resume)"
      freeze_remaining "$RUN_DIR"; rm -f "$RUN_DIR/exit"
      finalize paused idle
      sleep "$TICK"; continue
    elif [[ "$ctl" == "stop" ]]; then
      log "$provider agent dead with control=stop — finalizing stopped"
      finalize stopped idle; exit 0
    fi
    rate_limit=$(detect_run_terminal_rate_limit "$RUN_DIR")
    if [[ -n "$rate_limit" ]]; then
      rate_limit_type=""; rate_limit_reset=""
      IFS=$'\t' read -r rate_limit_type rate_limit_reset <<< "$rate_limit"
      record_rate_limit_pause "$RUN_DIR" "$rate_limit_type" "$rate_limit_reset" "$now"
      auto_at=$(jget "$RUN_JSON" rate_limit_auto_resume_at)
      if [[ -n "$auto_at" ]]; then
        log "Claude $rate_limit_type limit — paused; one auto-resume scheduled for epoch $auto_at"
      else
        log "Claude $rate_limit_type limit — paused; manual orb resume required"
      fi
      push_dashboard "$RUN_DIR" idle
      sleep "$TICK"; continue
    fi
    resume_count=$(jget "$RUN_JSON" resume_count 0)
    if (( now < dl )) && (( resume_count < MAX_RESUMES )); then
      log "$provider agent ($agent_pid) died without exit marker — auto-resume in 300s (attempt $((resume_count+1))/$MAX_RESUMES)"
      sleep 300
      # world may have changed during backoff — re-check everything, including
      # status and control (an owner force-pause/stop must never be auto-resumed)
      [[ -f "$RUN_DIR/exit" ]] && continue
      [[ "$(jget "$RUN_JSON" sidecar_pid)" != "$$" ]] && exit 0
      pid_alive "$(run_pid "$RUN_DIR")" && continue
      st2=$(jget "$RUN_JSON" status)
      if [[ "$st2" != "running" ]]; then log "skip auto-resume: status became '$st2' during backoff"; continue; fi
      ctl2=$(tr -d '[:space:]' < "$RUN_DIR/control" 2>/dev/null || echo run)
      if [[ "$ctl2" != "run" ]]; then log "skip auto-resume: control became '$ctl2' during backoff"; continue; fi
      resume_agent "$RUN_DIR" "$(resume_prompt "$RUN_DIR" "crash recovery — you crashed or stopped prematurely; the run is NOT over" "")" \
        && { jset "$RUN_JSON" resume_count $((resume_count+1)) json; jset "$RUN_JSON" status running; log "auto-resumed"; } \
        || { log "auto-resume FAILED"; finalize crashed idle; exit 1; }
    else
      if (( now >= dl )); then
        log "$provider agent exited past deadline without marker — treating as completed"
        finalize completed idle
      else
        log "resume budget exhausted — marking crashed"
        finalize crashed idle
      fi
      exit 0
    fi
  fi

  # 3. pause/stop escalation: agent didn't reach a boundary in 15 min
  if [[ "$status" =~ ^(pausing|stopping)$ ]] && pid_alive "$agent_pid"; then
    preq=$(jget "$RUN_JSON" pause_requested_at)
    if [[ -n "$preq" && "$preq" != "None" && "$preq" != "null" ]] && (( now - $(iso_epoch "$preq") > 900 )); then
      log "escalation: SIGTERM $provider agent ($agent_pid) — no boundary reached in 15 min"
      kill "$agent_pid" 2>/dev/null; sleep 5
      rm -f "$RUN_DIR/exit"
      if [[ "$status" == "pausing" ]]; then
        freeze_remaining "$RUN_DIR"
        finalize paused idle
      else
        finalize stopped idle; exit 0
      fi
    fi
  fi

  # 4. deadline overrun guard
  if [[ "$status" == "running" ]] && (( now > dl + 1800 )) && pid_alive "$agent_pid"; then
    log "overrun guard: 30 min past deadline — SIGTERM $provider agent ($agent_pid)"
    kill "$agent_pid" 2>/dev/null; sleep 5
    finalize completed idle; exit 0
  fi

  # 5. stall advisory
  if [[ "$status" == "running" ]] && pid_alive "$agent_pid" && [[ -f "$RUN_DIR/session.log" ]]; then
    # BSD stat first (macOS), GNU stat fallback (Linux)
    mt=$(stat -f %m "$RUN_DIR/session.log" 2>/dev/null || stat -c %Y "$RUN_DIR/session.log" 2>/dev/null || echo "$now")
    (( now - mt > 1800 )) && log "WARN: no session output for $(( (now - mt) / 60 )) min"
  fi

  # 6. dashboard push + remote commands
  if (( i % PUSH_TICKS == 0 )); then
    poll_commands
    status=$(jget "$RUN_JSON" status)   # may have changed above
    if [[ "$status" =~ ^(running|pausing|stopping)$ ]]; then
      push_dashboard "$RUN_DIR" active
    else
      push_dashboard "$RUN_DIR" idle
    fi
  fi

  i=$((i+1))
  sleep "$TICK"
done
