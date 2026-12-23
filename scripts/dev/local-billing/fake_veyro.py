#!/usr/bin/env python3
"""A pretend Veyro (VocalLabs' payments service) for trying AgentPanda checkout on this Mac.

It speaks the parts of Veyro's API that superduperfast uses (POST /v1/payments, GET
/v1/payments/<id>, POST /v1/payments/<id>/credited, GET /v1/payments/<id>/invoice), checks every
request's signature the way Veyro does (hex HMAC-SHA256 of "timestamp.body" with the secret), and
serves a checkout page with Pay and Cancel buttons instead of PhonePe. The invoice is a one-page
PDF marked as a local test. No money moves. Standard library only.

    python3 fake_veyro.py                          # listens on 127.0.0.1:4010, secret "local"
    FAKE_VEYRO_LATE_INVOICE=1 python3 fake_veyro.py   # the invoice comes a minute after the
                                                      # credit, on a later status check (as when
                                                      # Zoho is slow, the guide's section 11)
"""

import hashlib
import hmac
import html
import json
import os
import sys
import uuid
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlencode

PORT = int(os.environ.get("FAKE_VEYRO_PORT", "4010"))
SECRET = os.environ.get("FAKE_VEYRO_SECRET", "local").encode()
LATE_INVOICE = os.environ.get("FAKE_VEYRO_LATE_INVOICE") == "1"
BASE = f"http://127.0.0.1:{PORT}"

payments = {}  # payment_id -> dict
by_key = {}    # idempotency_key -> payment_id
invoice_counter = [0]


def now():
    return datetime.now(timezone.utc).replace(microsecond=0)


def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ") if dt else None


def raise_invoice(p):
    invoice_counter[0] += 1
    p["invoice_number"] = f"LOCAL-{invoice_counter[0]:04d}"


def invoice_pdf(p):
    """A one-page PDF standing in for Zoho's GST invoice, clearly marked as a local test."""
    lines = [
        "LOCAL TEST INVOICE - not a tax invoice",
        f"Invoice {p['invoice_number']}",
        p["line"],
        f"Paid: Rs {p['charge_minor'] / 100:,.2f}, GST included",
        f"Billed to: {p.get('email') or ''}",
        f"Payment {p['id']}",
    ]

    def esc(s):
        return s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")

    text = "BT /F1 13 Tf 72 740 Td 22 TL " + " ".join(f"({esc(l)}) Tj T*" for l in lines) + " ET"
    stream = text.encode("latin-1", "replace")
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % number + body + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objects) + 1)
    for offset in offsets:
        out += b"%010d 00000 n \n" % offset
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objects) + 1, xref)
    return bytes(out)


def public(p):
    done = p["state"] == "completed"
    return {
        "payment_id": p["id"],
        "state": p["state"],
        "reference": p.get("reference"),
        "customer_ref": p["customer_ref"],
        "charge_minor": p["charge_minor"],
        "currency": "INR",
        "gateway": "phonepe",
        "checkout_url": f"{BASE}/pay/{p['id']}",
        "captured_minor": p["charge_minor"] if done else None,
        "captured_currency": "INR" if done else None,
        "gateway_order_id": "OMO-LOCAL",
        "gateway_payment_id": "T-LOCAL" if done else None,
        "failure_reason": p.get("failure_reason"),
        "credited": p["credited"],
        "invoice_id": p.get("invoice_number"),
        "invoice_number": p.get("invoice_number"),
        "expires_at": iso(p["expires_at"]),
        "completed_at": iso(p.get("completed_at")),
        "reused": p.get("reused", False),
    }


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("[fake-veyro] " + fmt % args + "\n")

    # --- helpers

    def send_json(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_html(self, status, text):
        body = text.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_pdf(self, data, name):
        self.send_response(200)
        self.send_header("Content-Type", "application/pdf")
        self.send_header("Content-Disposition", f'attachment; filename="{name}"')
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, url):
        self.send_response(303)
        self.send_header("Location", url)
        self.end_headers()

    def error(self, status, code, message):
        self.send_json(status, {"success": False, "error_code": code, "error": message})

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def signed(self, raw):
        """Veyro's check: key present, timestamp within 5 minutes, signature over the exact bytes."""
        ts = self.headers.get("X-Veyro-Timestamp", "")
        sig = self.headers.get("X-Veyro-Signature", "")
        if not self.headers.get("X-Veyro-Key"):
            return False
        try:
            when = datetime.fromisoformat(ts.replace("Z", "+00:00"))
        except ValueError:
            return False
        if abs((now() - when).total_seconds()) > 300:
            return False
        want = hmac.new(SECRET, ts.encode() + b"." + raw, hashlib.sha256).hexdigest()
        return hmac.compare_digest(want, sig)

    # --- API

    def do_POST(self):
        raw = self.body()
        parts = self.path.split("?")[0].strip("/").split("/")

        # The checkout page's buttons (the browser, not superduperfast: no signature).
        if len(parts) == 3 and parts[0] == "pay":
            p = payments.get(parts[1])
            if not p:
                return self.send_html(404, "No such payment")
            if p["state"] == "pending":
                if parts[2] == "complete":
                    p["state"], p["completed_at"] = "completed", now()
                else:
                    p["state"], p["failure_reason"] = "failed", "cancelled on the fake checkout"
            back = p["return_url"]
            sep = "&" if "?" in back else "?"
            return self.redirect(back + sep + urlencode({"order_id": p["id"]}))

        if not self.signed(raw):
            self.log_message("refused a request: bad or missing signature")
            return self.error(401, "unauthorized", "bad signature")

        if parts == ["v1", "payments"]:
            try:
                req = json.loads(raw)
            except ValueError:
                return self.error(400, "bad_request", "body is not JSON")
            for field in ("idempotency_key", "customer_ref", "charge_minor", "currency", "return_url"):
                if field not in req:
                    return self.error(400, "bad_request", f"{field} is required")
            if req["currency"] != "INR":
                return self.error(400, "currency_unsupported", "INR only")
            if not req.get("customer_email") or not req.get("customer_state"):
                return self.error(400, "bad_customer_details", "email and state are required with invoicing")
            key = req["idempotency_key"]
            if key in by_key:
                p = payments[by_key[key]]
                p["reused"] = True
                return self.send_json(200, {"success": True, "payment": public(p)})
            pid = req.get("payment_id") or str(uuid.uuid4())
            p = {
                "id": pid, "state": "pending", "credited": False,
                "charge_minor": int(req["charge_minor"]), "customer_ref": req["customer_ref"],
                "reference": req.get("reference"), "return_url": req["return_url"],
                "email": req.get("customer_email"), "line": req.get("invoice_line") or "AgentPanda",
                "expires_at": now() + timedelta(minutes=15),
            }
            payments[pid], by_key[key] = p, pid
            self.log_message("payment %s for %.2f INR (%s)", pid, p["charge_minor"] / 100, p["email"])
            return self.send_json(201, {"success": True, "payment": public(p)})

        if len(parts) == 4 and parts[:2] == ["v1", "payments"] and parts[3] == "credited":
            p = payments.get(parts[2])
            if not p:
                return self.error(404, "not_found", "no such payment")
            if p["state"] != "completed":
                return self.error(409, "not_completed", "not completed")
            if not p["credited"]:
                p["credited"], p["credited_at"] = True, now()
                if not LATE_INVOICE:
                    raise_invoice(p)
                self.log_message("credited %s, invoice %s", p["id"], p.get("invoice_number") or "later")
            return self.send_json(200, {"success": True, "payment": public(p)})

        return self.error(404, "not_found", "no such route")

    def do_GET(self):
        parts = self.path.split("?")[0].strip("/").split("/")

        if len(parts) == 2 and parts[0] == "pay":
            p = payments.get(parts[1])
            if not p:
                return self.send_html(404, "No such payment")
            amount = f"₹{p['charge_minor'] / 100:,.2f}".replace(".00", "")
            state = html.escape(p["state"])
            return self.send_html(200, f"""<!doctype html><html><head><meta charset="utf-8">
<title>Fake checkout</title><style>
body{{font:16px -apple-system,sans-serif;background:#141412;color:#F3EFE4;display:grid;place-items:center;height:100vh;margin:0}}
.card{{background:#1c1b18;border:1px solid #2f2e2a;border-radius:16px;padding:32px 36px;min-width:320px}}
h1{{font-size:20px;margin:0 0 6px}} p{{color:#B5AF9F;margin:0 0 22px}} .amt{{font-size:34px;font-weight:700;margin:6px 0 24px}}
button{{font:600 15px -apple-system,sans-serif;border-radius:999px;padding:10px 22px;border:1px solid #F3EFE4;cursor:pointer;margin-right:8px}}
.pay{{background:#5DB57C;border-color:#5DB57C;color:#141412}} .cancel{{background:transparent;color:#F3EFE4}}
small{{display:block;margin-top:18px;color:#7d786c}}</style></head><body><div class="card">
<h1>Fake PhonePe checkout</h1><p>{html.escape(p['line'])}</p><div class="amt">{amount}</div>
<form method="post" action="/pay/{p['id']}/complete" style="display:inline"><button class="pay">Pay</button></form>
<form method="post" action="/pay/{p['id']}/cancel" style="display:inline"><button class="cancel">Cancel</button></form>
<small>Local test only. Nothing is charged. State: {state}</small></div></body></html>""")

        if len(parts) == 3 and parts[:2] == ["v1", "payments"]:
            if not self.signed(b""):
                return self.error(401, "unauthorized", "bad signature")
            p = payments.get(parts[2])
            if not p:
                return self.error(404, "not_found", "no such payment")
            if p["state"] == "pending" and now() > p["expires_at"]:
                p["state"] = "expired"
            # A late invoice is raised on a status check, at most once a minute (section 11).
            if p["credited"] and not p.get("invoice_number") and \
                    (now() - p["credited_at"]).total_seconds() >= 60:
                raise_invoice(p)
                self.log_message("invoice %s raised for %s", p["invoice_number"], p["id"])
            p["reused"] = False
            return self.send_json(200, {"success": True, "payment": public(p)})

        if len(parts) == 4 and parts[:2] == ["v1", "payments"] and parts[3] == "invoice":
            if not self.signed(b""):
                return self.error(401, "unauthorized", "bad signature")
            p = payments.get(parts[2])
            if not p:
                return self.error(404, "not_found", "no such payment")
            if not p.get("invoice_number"):
                return self.error(404, "invoice_not_ready", "no invoice yet")
            self.log_message("invoice %s downloaded", p["invoice_number"])
            return self.send_pdf(invoice_pdf(p), f"{p['invoice_number']}.pdf")

        return self.error(404, "not_found", "no such route")


if __name__ == "__main__":
    print(f"fake Veyro on {BASE} (secret {SECRET.decode()!r})", flush=True)
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
