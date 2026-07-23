Tickets live in **Linear**: project **"{{LINEAR_PROJECT}}"** in team **{{LINEAR_TEAM}}**. `LINEAR_API_KEY` is already exported in your environment. Use the backend script for ALL ticket operations — never improvise another access path:

- Workable queue: `bash "{{ORB_ROOT}}/backends/linear.sh" list-workable "{{LINEAR_PROJECT}}"` — one JSON object per line: `id`, `title`, `priority`, `description`
- Create issue: `bash "{{ORB_ROOT}}/backends/linear.sh" create "{{LINEAR_PROJECT}}" "Title" "Description" [priority 0-4]` — prints the new issue id
- Claim (→ In Progress): `bash "{{ORB_ROOT}}/backends/linear.sh" claim ABC-123`
- Complete (→ Done): `bash "{{ORB_ROOT}}/backends/linear.sh" complete ABC-123`
- Comment: `bash "{{ORB_ROOT}}/backends/linear.sh" comment ABC-123 "text"`
- Raw GraphQL escape hatch (anything beyond the five ops, e.g. listing reserved issues for a `waiting` decision): `bash "{{ORB_ROOT}}/backends/linear.sh" query '{ ... }'`

**Owner-reserved rule:** an issue with ANY assignee is owner-serial — never claim, work, or modify it. Agent-workable = unassigned + Todo/Backlog (exactly what `list-workable` returns). To see reserved issues for wait decisions, use the `query` escape hatch without the assignee filter.

Verify access FIRST with a cheap call: `bash "{{ORB_ROOT}}/backends/linear.sh" query '{ viewer { name } }'`. If Linear is unreachable after 3 attempts over 5 minutes: write `blocked` to `{{RUN_DIR}}/exit`, note why in state.json, and stop. Never improvise a file-based ticket system.
