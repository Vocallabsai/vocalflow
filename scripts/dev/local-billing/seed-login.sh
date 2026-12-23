#!/bin/bash
# A local superduperfast (ENV_VARIABLE=local) checks a login token by asking Hasura who it belongs
# to, and only Subspace's Hasura knows Subspace tokens; ours here is a throwaway. So ask Subspace's
# Hasura once, with the Mac app's own token (the same read-only "{ auth { id } }" the server sends),
# and put the answer in local Redis under the server's cache key, as the server itself would.
# Run again after signing in anew. The token is never printed.
set -euo pipefail
token=$(defaults read com.vocalflow.app subspace_session | python3 -c 'import json,sys; print(json.load(sys.stdin)["authToken"])')
id=$(curl -4 -sS https://db.subspace.money/v1/graphql -H "Authorization: Bearer $token" \
       -H 'Content-Type: application/json' --data '{"query":"{ auth(limit: 2) { id } }"}' \
     | python3 -c 'import json,sys; rows=(json.load(sys.stdin).get("data") or {}).get("auth") or []; print(rows[0]["id"] if len(rows)==1 else "")')
if [ -z "$id" ]; then echo "Subspace didn't recognise the app's login. Sign in to the app again, then rerun."; exit 1; fi
key="auth:introspect:$(printf '%s' "$token" | shasum -a 256 | cut -d' ' -f1)"
redis-cli SET "$key" "$id|user|" EX 604800 >/dev/null
echo "Login ready for the local server (7 days)."
