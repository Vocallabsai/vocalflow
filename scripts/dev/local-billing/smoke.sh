#!/bin/bash
# Tries the local billing and workspace routes with the Mac app's login token (read from the app's
# settings, sent only to the local server, never printed): plan and prices, workspaces, a full
# checkout against the fake Veyro, the payment list and the invoice PDF. The account ends up on
# Business in the local database (to start again from Basic: `docker compose down -v`, `./setup.sh`).
set -euo pipefail
api=http://127.0.0.1:3000
token=$(defaults read com.vocalflow.app subspace_session | python3 -c 'import json,sys; print(json.load(sys.stdin)["authToken"])')
call() { curl -sS -X "$1" "$api$2" -H "Authorization: Bearer $token" -H 'Content-Type: application/json' ${3:+--data "$3"}; }
show() { python3 -c 'import json,sys; d=json.load(sys.stdin); keys=sys.argv[1].split(","); print("  ", {k: d.get(k) for k in keys})' "$1"; }

echo "1. Plan and prices";   call GET /panda/billing | show plan,can_buy,limits
call GET /panda/billing | python3 -c 'import json,sys; d=json.load(sys.stdin); p=d["price"]; print("   business", p["charge_paise"]/100, "INR at", p["fx_rate"], "| rates for", len(d.get("usd_rates") or {}), "currencies")'
echo "2. Workspaces";        call GET "/panda/workspaces?name=Local%20test" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("  ", [(w["name"], w["kind"], w["role"]) for w in d["workspaces"]], "| invitations", len(d["invitations"]))'
echo "3. Checkout (fake Veyro)"
start=$(call POST /panda/billing/checkout '{"email":"local-test@example.com","name":"Local test","state":"KA"}')
pid=$(printf '%s' "$start" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("payment_id") or ""); ' )
[ -n "$pid" ] || { echo "   checkout failed: $start"; exit 1; }
printf '%s' "$start" | show charge_paise,checkout_url
echo "4. No invoice before paying"
call GET "/panda/billing/payments/$pid/invoice" | show error_code
curl -sS -o /dev/null -X POST "http://127.0.0.1:4010/pay/$pid/complete"   # press Pay on the fake checkout
echo "5. Paid";              call GET "/panda/billing/payments/$pid" | show state,plan,paid_until,invoice_number
echo "6. Payments";          call GET /panda/billing/payments | python3 -c 'import json,sys; d=json.load(sys.stdin)["payments"]; print("  ", len(d), "paid; newest:", d[0]["charge_paise"]/100, "INR,", d[0]["invoice_number"])'
echo "7. Invoice PDF"
out=$(mktemp -t agentpanda-invoice)
code=$(curl -sS -o "$out" -w "%{http_code} %{content_type}" "$api/panda/billing/payments/$pid/invoice" -H "Authorization: Bearer $token")
echo "   HTTP $code, $(wc -c < "$out" | tr -d ' ') bytes, starts with $(head -c 5 "$out")"
rm -f "$out"
