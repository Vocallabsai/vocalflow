#!/bin/bash
# Runs superduperfast (the branch checked out there) against the local Hasura and, by default, the
# fake Veyro. With REAL_VEYRO=1 it uses the real Veyro instead: VEYRO_KEY, VEYRO_SECRET (and
# VEYRO_URL, if set) come from superduperfast's own .env, and the checkout comes back through the
# prod return page, which hands the browser to the app (agentpanda://). Opening a real checkout
# charges nothing; paying does.
# Usage: [REAL_VEYRO=1] ./run-server.sh [path to superduperfast]
set -euo pipefail
server="${1:-$HOME/Documents/project/vocallabs/superduperfast}"
veyro=(VEYRO_URL=http://127.0.0.1:4010 VEYRO_KEY=local VEYRO_SECRET=local
       PANDA_BILLING_RETURN_URL=http://127.0.0.1:3000/panda/billing/return)
if [ "${REAL_VEYRO:-}" = 1 ]; then
  if ! grep -q '^VEYRO_KEY=.' "$server/.env" 2>/dev/null || ! grep -q '^VEYRO_SECRET=.' "$server/.env" 2>/dev/null; then
    echo "Put VEYRO_KEY and VEYRO_SECRET in $server/.env first."
    exit 1
  fi
  veyro=()
  echo "Real Veyro: opening a checkout charges nothing; paying charges real money."
fi
redis-cli ping >/dev/null 2>&1 || (redis-server --bind 127.0.0.1 --save "" --daemonize yes >/dev/null && sleep 1)
"$(cd "$(dirname "$0")" && pwd)/seed-login.sh" || true
cd "$server"
echo "superduperfast on http://127.0.0.1:3000 (branch $(git branch --show-current))"
exec env \
  HASURA_GRAPHQL_URL=http://127.0.0.1:8080/v1/graphql \
  ADMIN_SUBSPACE_SECRET=localsecret \
  REDIS_URL=redis://127.0.0.1:6379 \
  ${veyro[@]+"${veyro[@]}"} \
  "$HOME/.cargo/bin/cargo" run
