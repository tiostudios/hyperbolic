#!/bin/sh
# Push existing local Hyperbolic/Interval rows to the cloud Worker. Reads the local SQLite read-only.
# Usage: HYPERBOLIC_TOKEN=... scripts/push-local.sh https://hyperbolic.<sub>.workers.dev [--dry-run]
set -eu
URL="${1:?usage: push-local.sh <worker-url> [--dry-run]}"; URL="${URL%/}"
DRY=0; [ "${2:-}" = "--dry-run" ] && DRY=1
DB="${INTERVAL_DB:-$HOME/Library/Containers/tioocoo.intervalwidget/Data/Library/Application Support/IntervalWidget/intervals.sqlite}"
[ -f "$DB" ] || { echo "no database at $DB" >&2; exit 1; }
[ "$DRY" = 1 ] || : "${HYPERBOLIC_TOKEN:?set HYPERBOLIC_TOKEN}"

# Local schema v1 has no updated_at: fall back to the row's latest timestamp. Dates are normalized to .mmmZ.
ROWS=$(sqlite3 -readonly "$DB" -json "
  SELECT id, title, estimated_minutes, COALESCE(actual_seconds,0) AS actual_seconds, status, COALESCE(comments,'') AS comments,
         created_at, started_at, finished_at, deleted_at,
         COALESCE(deleted_at, finished_at, started_at, created_at) AS updated_at
  FROM tasks")
[ -n "$ROWS" ] || ROWS="[]"
# Local timestamps lack milliseconds; the API compares strings, so normalize 2026-01-01T00:00:00Z -> ...00.000Z.
ROWS=$(printf '%s' "$ROWS" | jq -c 'map(with_entries(if (.key|test("_at$")) and (.value|type)=="string" and (.value|test("[0-9]Z$")) and (.value|test("\\.")|not) then .value |= sub("Z$";".000Z") else . end))')
N=$(printf '%s' "$ROWS" | jq length)
echo "$N local rows"
[ "$DRY" = 1 ] && { printf '%s' "$ROWS" | jq -c '.[0:3][]'; echo "dry run: nothing sent"; exit 0; }

# 500 rows per request (server limit). Token goes in a header file, not the process list.
HDR=$(mktemp); trap 'rm -f "$HDR"' EXIT; chmod 600 "$HDR"
printf 'Authorization: Bearer %s\n' "$HYPERBOLIC_TOKEN" > "$HDR"
i=0
while [ "$i" -lt "$N" ]; do
  printf '%s' "$ROWS" | jq -c "{tasks: .[$i:$((i+500))]}" |
    curl -fsS -X PUT "$URL/api/tasks" -H @"$HDR" -H 'Content-Type: application/json' --data-binary @-
  echo
  i=$((i+500))
done
