#!/bin/bash
# Runs superduperfast (the branch checked out there) against the local Hasura and the fake Veyro.
# Usage: ./run-server.sh [path to superduperfast]
set -euo pipefail
server="${1:-$HOME/Documents/project/vocallabs/superduperfast}"
redis-cli ping >/dev/null 2>&1 || (redis-server --bind 127.0.0.1 --save "" --daemonize yes >/dev/null && sleep 1)
"$(cd "$(dirname "$0")" && pwd)/seed-login.sh" || true
cd "$server"
echo "superduperfast on http://127.0.0.1:3000 (branch $(git branch --show-current))"
exec env \
  HASURA_GRAPHQL_URL=http://127.0.0.1:8080/v1/graphql \
  ADMIN_SUBSPACE_SECRET=localsecret \
  REDIS_URL=redis://127.0.0.1:6379 \
  VEYRO_URL=http://127.0.0.1:4010 VEYRO_KEY=local VEYRO_SECRET=local \
  ZIBI_BILLING_RETURN_URL=http://127.0.0.1:3000/zibi/billing/return \
  "$HOME/.cargo/bin/cargo" run
