# Dashboard contract

The dashboard is **fully optional and failure-silent**: with no `ORB_DASHBOARD_API_KEY` (or an empty `dashboard_url`), every push and poll is a no-op and orb works fully standalone. Any ~50-line HTTP server satisfies this contract.

Configure: set `dashboard_url` in `config.json` (or the `ORB_DASHBOARD_URL` env override) and `ORB_DASHBOARD_API_KEY` in `.env`. Use the **final** URL — some hosts strip `Authorization` headers on naked-domain → www redirects.

Auth on every request: `Authorization: Bearer <ORB_DASHBOARD_API_KEY>`.

## 1. Status push — `POST /api/sync`

Sent by the sidecar every `heartbeat_seconds` (default 300) and at lifecycle events (start, pause, resume, stop). Body:

```json
{
  "status": {
    "system": { "state": "active" },
    "current_cycle": {
      "cycle_id": "myproject-20260101-120000",
      "current_tasks": [
        { "id": "ABC-123", "title": "Fix the auth tests", "status": "in_progress" }
      ]
    },
    "run_stats": {
      "run_id": "myproject-20260101-120000",
      "tokens_out": 48231,
      "tickets_done": 4,
      "commits": 9
    }
  },
  "directives": { "text": "current directive — plus any dashboard-issued extra" }
}
```

`system.state` is `"active"` (agent running) or `"idle"` (paused/waiting/finished). `current_tasks` is empty when idle. Timeouts are 10s; failures are swallowed.

## 2. Remote commands — `GET /api/commands/pending`

Polled by the sidecar on the same cadence. Respond with a JSON array (empty array = nothing to do):

```json
[
  { "id": "cmd-1", "type": "pause",         "payload": {} },
  { "id": "cmd-2", "type": "resume",        "payload": {} },
  { "id": "cmd-3", "type": "set_directive", "payload": { "text": "Prioritize the API tickets" } }
]
```

Supported `type` values: `pause`, `resume` (alias: `trigger`), `set_directive`. Commands only apply in sensible states (pause needs `running`; resume needs `paused`/`waiting`).

## 3. Acknowledgement — `DELETE /api/commands/<id>`

Sent after a command is processed. Remove the command from the queue; otherwise it is re-processed on the next poll.

## Reference implementation

A sufficient test server, roughly:

```python
# python3 server.py — minimal orb dashboard (test/reference)
import json, http.server

COMMANDS = []  # append {"id": ..., "type": ..., "payload": {...}} by hand or via another route

class H(http.server.BaseHTTPRequestHandler):
    def _send(self, code, body=b""):
        self.send_response(code); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        open("sync.log", "ab").write(body + b"\n")
        self._send(200)
    def do_GET(self):
        self._send(200, json.dumps(COMMANDS).encode())
    def do_DELETE(self):
        cid = self.path.rsplit("/", 1)[-1]
        COMMANDS[:] = [c for c in COMMANDS if c["id"] != cid]
        self._send(200)

http.server.HTTPServer(("", 8787), H).serve_forever()
```

Point orb at it with `ORB_DASHBOARD_URL=http://localhost:8787` and any non-empty `ORB_DASHBOARD_API_KEY`.
