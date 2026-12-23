#!/bin/bash
# Starts the local Postgres + Hasura (Docker), applies AgentPanda's SQL from scripts/sql, tracks it in
# Hasura, and records the account signed in to the Mac app as a stand-in Subspace user (its id and
# phone only). Safe to run again. Nothing here touches prod.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sql="$here/../../sql"
cd "$here"

docker compose up -d
printf "Waiting for Hasura"
until curl -fs http://127.0.0.1:8080/healthz >/dev/null 2>&1; do printf "."; sleep 1; done
echo

run_sql() { docker compose exec -T postgres psql -U postgres -v ON_ERROR_STOP=1 -q; }
for f in "$here/local_auth.sql" "$sql/karlo_panda_notes.sql" "$sql/karlo_panda_notes_migrate.sql" \
         "$sql/karlo_panda_notes_transcript_json.sql" "$sql/karlo_panda_billing.sql" \
         "$sql/karlo_panda_workspaces.sql"; do
  echo "SQL       $(basename "$f")"
  run_sql < "$f"
done

metadata() {
  local out
  out=$(curl -sS http://127.0.0.1:8080/v1/metadata -H 'x-hasura-admin-secret: localsecret' \
        -H 'Content-Type: application/json' --data-binary "$1")
  case "$out" in
    *already-tracked*|*already-exists*|*"already exists"*) echo "          (already there)" ;;
    *error*) echo "          $out" ;;
  esac
}
echo "Metadata  auth"
metadata '{"type":"pg_track_table","args":{"source":"default","table":{"schema":"public","name":"auth"}}}'
for f in karlo_panda_notes.hasura.json karlo_panda_notes_migrate.hasura.json \
         karlo_panda_billing.hasura.json karlo_panda_workspaces.hasura.json; do
  echo "Metadata  $f"
  metadata "@$sql/$f"
done

# The Mac app's signed-in account, as Subspace's auth table would have it.
session=$(defaults read com.vocalflow.app subspace_session 2>/dev/null || true)
if [ -z "$session" ]; then
  echo "Sign in to the app first, then run this again to add your account."
  exit 0
fi
row=$(printf '%s' "$session" | python3 -c '
import json, sys
s = json.load(sys.stdin)
uid = s["userId"].lower(); phone = s.get("phone") or ""
name = (s.get("name") or "").replace("\x27", "\x27\x27")
print(f"INSERT INTO auth (id, phone, fullname) VALUES (\x27{uid}\x27, \x27{phone}\x27, \x27{name}\x27) "
      f"ON CONFLICT (id) DO UPDATE SET phone = EXCLUDED.phone, fullname = EXCLUDED.fullname;")')
printf '%s\n' "$row" | run_sql
echo "Account   added (the phone you signed in with)"
echo "Done. Hasura console: http://127.0.0.1:8080/console (admin secret: localsecret)"
