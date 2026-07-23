#!/usr/bin/env bash
# backends/linear.sh — Linear ticket backend. Plain curl + GraphQL, no node.
#
#   linear.sh list-workable <project>            # unassigned Todo/Backlog issues → one JSON object per line
#   linear.sh create <project> <title> <body> [priority 0-4]   # → prints new issue identifier
#   linear.sh claim <id>                         # ABC-123 → In Progress
#   linear.sh complete <id>                      # ABC-123 → Done
#   linear.sh comment <id> <body>
#   linear.sh query '<graphql>'                  # raw escape hatch → data JSON
#
# Auth: LINEAR_API_KEY from the environment, else from <repo>/.env.
# User text is passed via GraphQL variables — never interpolated into queries.
set -uo pipefail

ORB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
API="https://api.linear.app/graphql"

die() { echo "ERROR: $*" >&2; exit 1; }

if [[ -z "${LINEAR_API_KEY:-}" && -f "$ORB_ROOT/.env" ]]; then
  set -a; source "$ORB_ROOT/.env"; set +a
fi
[[ -n "${LINEAR_API_KEY:-}" ]] || die "LINEAR_API_KEY not set — run: orb init"

# gql <query> [variables-json] → prints the data object; nonzero exit + stderr message on any failure
gql() {
  local body resp
  body=$(GQL_Q="$1" GQL_V="${2:-}" python3 -c '
import json, os
body = {"query": os.environ["GQL_Q"]}
v = os.environ.get("GQL_V", "")
if v:
    body["variables"] = json.loads(v)
print(json.dumps(body))') || return 1
  resp=$(curl -sS --max-time 30 "$API" \
    -H "Authorization: $LINEAR_API_KEY" \
    -H "Content-Type: application/json" \
    -d "$body") || { echo "ERROR: Linear API unreachable" >&2; return 1; }
  RESP="$resp" python3 -c '
import json, os, sys
raw = os.environ["RESP"]
try:
    resp = json.loads(raw)
except ValueError:
    sys.stderr.write("ERROR: Linear returned non-JSON (HTTP error?): " + raw[:300] + "\n")
    sys.exit(1)
if resp.get("errors"):
    sys.stderr.write("ERROR: Linear API: " + "; ".join(e.get("message", "?") for e in resp["errors"]) + "\n")
    sys.exit(1)
print(json.dumps(resp.get("data") or {}))'
}

jvar() { # jvar <key> <value> [more pairs...] → variables JSON with string values
  python3 - "$@" <<'PY'
import json, sys
args = sys.argv[1:]
print(json.dumps(dict(zip(args[::2], args[1::2]))))
PY
}

team_key() {
  CFG="$ORB_ROOT/config.json" python3 -c 'import json, os; print(json.load(open(os.environ["CFG"])).get("linear_team_key") or "")'
}

# resolve_state <issue-id> <state-type> <preferred-name> → "<issue-uuid>\t<state-uuid>"
resolve_state() {
  local data
  data=$(gql 'query($id: String!) { issue(id: $id) { id team { states { nodes { id name type } } } } }' \
    "$(jvar id "$1")") || return 1
  DATA="$data" WANT_TYPE="$2" WANT_NAME="$3" python3 -c '
import json, os, sys
d = json.loads(os.environ["DATA"])
issue = d.get("issue")
if not issue:
    sys.stderr.write("ERROR: issue not found\n"); sys.exit(1)
states = issue["team"]["states"]["nodes"]
want_type, want_name = os.environ["WANT_TYPE"], os.environ["WANT_NAME"]
match = [s for s in states if s["type"] == want_type]
if not match:
    sys.stderr.write("ERROR: team has no state of type " + want_type + "\n"); sys.exit(1)
preferred = [s for s in match if s["name"] == want_name]
print(issue["id"] + "\t" + (preferred or match)[0]["id"])'
}

set_state() { # set_state <id> <state-type> <preferred-name> <label>
  local pair; pair=$(resolve_state "$1" "$2" "$3") || exit 1
  local issue_uuid state_uuid
  IFS=$'\t' read -r issue_uuid state_uuid <<< "$pair"
  gql 'mutation($id: String!, $state: String!) { issueUpdate(id: $id, input: { stateId: $state }) { success } }' \
    "$(jvar id "$issue_uuid" state "$state_uuid")" > /dev/null || exit 1
  echo "$1 → $4"
}

op="${1:-}"; shift || true
case "$op" in

  list-workable)
    project="${1:?usage: linear.sh list-workable <project>}"
    data=$(gql 'query($project: String!) { issues(filter: { project: { name: { eq: $project } }, state: { type: { in: ["unstarted","backlog"] } }, assignee: { null: true } }, first: 50) { nodes { identifier title priority description } } }' \
      "$(jvar project "$project")") || exit 1
    DATA="$data" python3 -c '
import json, os
for n in json.loads(os.environ["DATA"])["issues"]["nodes"]:
    print(json.dumps({"id": n["identifier"], "title": n["title"],
                      "priority": n.get("priority"),
                      "description": n.get("description") or ""}))'
    ;;

  create)
    project="${1:?usage: linear.sh create <project> <title> <body> [priority]}"
    title="${2:?title required}"
    body="${3:-}"
    priority="${4:-}"
    team=$(team_key)
    [[ -n "$team" ]] || die "linear_team_key not set in config.json — run: orb init"
    data=$(gql 'query($key: String!) { teams(filter: { key: { eq: $key } }) { nodes { id } } }' \
      "$(jvar key "$team")") || exit 1
    team_id=$(DATA="$data" python3 -c '
import json, os, sys
nodes = json.loads(os.environ["DATA"])["teams"]["nodes"]
sys.exit(1) if not nodes else print(nodes[0]["id"])') || die "team '$team' not found"
    data=$(gql 'query($name: String!) { projects(filter: { name: { eq: $name } }) { nodes { id } } }' \
      "$(jvar name "$project")") || exit 1
    project_id=$(DATA="$data" python3 -c '
import json, os, sys
nodes = json.loads(os.environ["DATA"])["projects"]["nodes"]
sys.exit(1) if not nodes else print(nodes[0]["id"])') || die "Linear project '$project' not found"
    input_json=$(TEAM="$team_id" PROJ="$project_id" TITLE="$title" BODY="$body" PRIO="$priority" python3 -c '
import json, os
inp = {"teamId": os.environ["TEAM"], "projectId": os.environ["PROJ"],
       "title": os.environ["TITLE"], "description": os.environ["BODY"]}
if os.environ["PRIO"]:
    inp["priority"] = int(os.environ["PRIO"])
print(json.dumps({"input": inp}))')
    data=$(gql 'mutation($input: IssueCreateInput!) { issueCreate(input: $input) { success issue { identifier } } }' \
      "$input_json") || exit 1
    DATA="$data" python3 -c '
import json, os, sys
d = json.loads(os.environ["DATA"])["issueCreate"]
sys.exit(1) if not d.get("success") else print(d["issue"]["identifier"])' \
      || die "issue creation failed"
    ;;

  claim)
    set_state "${1:?usage: linear.sh claim <id>}" started "In Progress" "In Progress"
    ;;

  complete)
    set_state "${1:?usage: linear.sh complete <id>}" completed "Done" "Done"
    ;;

  comment)
    id="${1:?usage: linear.sh comment <id> <body>}"
    body="${2:?comment body required}"
    data=$(gql 'query($id: String!) { issue(id: $id) { id } }' "$(jvar id "$id")") || exit 1
    issue_uuid=$(DATA="$data" python3 -c '
import json, os, sys
issue = json.loads(os.environ["DATA"]).get("issue")
sys.exit(1) if not issue else print(issue["id"])') || die "issue '$id' not found"
    gql 'mutation($id: String!, $body: String!) { commentCreate(input: { issueId: $id, body: $body }) { success } }' \
      "$(jvar id "$issue_uuid" body "$body")" > /dev/null || die "comment failed"
    echo "commented on $id"
    ;;

  query)
    gql "${1:?usage: linear.sh query '<graphql>'}"
    ;;

  *)
    sed -n '3,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
