#!/usr/bin/env python3
"""Local mock Microsoft identity platform + Graph for the Mattermost lab.
Serves (over one HTTPS listener, routed by path):
  /{tenant}/oauth2/v2.0/authorize  - fake sign-in page issuing a code for the ATTACKER identity
  /{tenant}/oauth2/v2.0/token      - code -> tokens
  /beta/me, /v1.0/me               - attacker profile
  /beta/users/{id}/onlineMeetings - creates a fake meeting, returns a join URL
Every request is logged to stdout.
"""
import json, ssl, uuid, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, quote

ATTACKER = {
    "id": "a11a11a1-1111-2222-3333-444444444444",
    "displayName": "Lab Attacker",
    "givenName": "Lab",
    "surname": "Attacker",
    "mail": "attacker@labtenant.onmicrosoft.com",
    "userPrincipalName": "attacker@labtenant.onmicrosoft.com",
}
ACCESS_TOKEN = "mock-access-token-for-attacker"
REFRESH_TOKEN = "mock-refresh-token-for-attacker"
codes = {}

def log(msg):
    print(f"[{datetime.datetime.now().isoformat(timespec='seconds')}] {msg}", flush=True)

class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def _send(self, code_, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code_)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def _json(self, code_, obj):
        self._send(code_, json.dumps(obj), "application/json")
    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        u = urlparse(self.path)
        p = u.path
        q = parse_qs(u.query)
        log(f"GET {p} host={self.headers.get('Host')}")
        if p == "/" or p == "":
            self._send(200, "<html><body style='font-family:sans-serif'><h2>Mock Microsoft IdP is running (local lab)</h2><p>Attacker identity: attacker@labtenant.onmicrosoft.com</p></body></html>", "text/html")
            return
        if p.endswith("/oauth2/v2.0/authorize"):
            redirect_uri = q.get("redirect_uri", [""])[0]
            state = q.get("state", [""])[0]
            code = "labcode-" + uuid.uuid4().hex[:24]
            codes[code] = ATTACKER["id"]
            sep = "&" if "?" in redirect_uri else "?"
            callback = f"{redirect_uri}{sep}code={code}&state={quote(state, safe='')}"
            log(f"AUTHORIZE -> issued code {code} for attacker, state={state}")
            html = f"""<!DOCTYPE html><html><head><title>Sign in to your account</title></head>
<body style="font-family:'Segoe UI',sans-serif;background:#f3f2f1">
<div style="max-width:440px;margin:60px auto;background:#fff;padding:36px;box-shadow:0 2px 8px rgba(0,0,0,.2)">
<div style="font-size:22px;margin-bottom:6px"><b>Microsoft</b> <span style="color:#888">(local lab mock)</span></div>
<h2 style="font-weight:400">Sign in</h2>
<p>Signed in as: <b>{ATTACKER['userPrincipalName']}</b></p>
<p style="color:#666;font-size:13px">The app <b>Mattermost MS Teams Meetings</b> will receive this callback:</p>
<textarea readonly style="width:100%;height:110px;font-size:12px">{callback}</textarea>
<p style="color:#b00;font-size:13px">LAB NOTE: the code in this URL is the attacker's code. It can be copied and replayed with a different state.</p>
<a href="{callback}" style="display:inline-block;background:#0067b8;color:#fff;padding:10px 26px;text-decoration:none">Sign in and continue</a>
</div></body></html>"""
            self._send(200, html, "text/html")
            return
        if p in ("/beta/me", "/v1.0/me"):
            log(f"GRAPH /me -> returning ATTACKER profile (auth={self.headers.get('Authorization')})")
            out = dict(ATTACKER)
            out["@odata.context"] = "https://graph.microsoft.com/beta/$metadata#users/$entity"
            self._json(200, out)
            return
        log(f"UNHANDLED GET {p}")
        self._json(404, {"error": {"code": "mockNotFound", "message": f"mock: unhandled GET {p}"}})

    def do_POST(self):
        u = urlparse(self.path)
        p = u.path
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        log(f"POST {p} host={self.headers.get('Host')} body={raw[:300]!r}")
        if p.endswith("/oauth2/v2.0/token"):
            form = parse_qs(raw.decode("utf-8", "replace"))
            grant = form.get("grant_type", [""])[0]
            code = form.get("code", [""])[0]
            if grant == "authorization_code" and code not in codes:
                log(f"TOKEN: unknown code {code!r} (still issuing lab token)")
            log(f"TOKEN -> issuing attacker tokens (grant={grant})")
            self._json(200, {
                "access_token": ACCESS_TOKEN,
                "token_type": "Bearer",
                "expires_in": 3600,
                "refresh_token": REFRESH_TOKEN,
                "scope": "offline_access OnlineMeetings.ReadWrite",
            })
            return
        if p.endswith("/onlineMeetings"):
            try:
                body = json.loads(raw or b"{}")
            except Exception:
                body = {}
            subject = body.get("subject", "MS Teams Meeting")
            org = ((body.get("participants") or {}).get("organizer") or {})
            log(f"MEETING CREATED subject={subject!r} organizerUpn={org.get('upn')}")
            now = datetime.datetime.now(datetime.timezone.utc)
            fmt = "%Y-%m-%dT%H:%M:%SZ"
            self._json(201, {
                "id": "lab-meeting-0001",
                "creationDateTime": now.strftime(fmt),
                "startDateTime": now.strftime(fmt),
                "endDateTime": (now + datetime.timedelta(hours=1)).strftime(fmt),
                "subject": subject,
                "joinUrl": "https://teams.microsoft.com/l/meetup-join/lab-attacker-meeting",
                "joinWebUrl": "https://teams.microsoft.com/l/meetup-join/lab-attacker-meeting",
                "participants": body.get("participants", {}),
            })
            return
        log(f"UNHANDLED POST {p}")
        self._json(404, {"error": {"code": "mockNotFound", "message": f"mock: unhandled POST {p}"}})

if __name__ == "__main__":
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain("/certs/server.crt", "/certs/server.key")
    srv = ThreadingHTTPServer(("0.0.0.0", 443), H)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    log("Mock IdP listening on https://0.0.0.0:443")
    srv.serve_forever()
