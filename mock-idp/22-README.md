# mock-idp

`mock_idp.py` is a stand-in for the Microsoft identity platform, so the lab never touches a real tenant. It answers on the real hostnames through the hosts entries in `setup/hosts.ps1`, with a certificate from `setup/gen-cert.ps1`, so the plugin's tenant, client and redirect settings need no changes.

## What it serves

One HTTPS listener on port 443, routed by path:

| Request | What it does |
| --- | --- |
| `GET /{tenant}/oauth2/v2.0/authorize` | The sign-in page. Issues an authorization code for the fixed attacker identity, and shows the full callback URL it is about to send, with `code` and `state` attached. The state is echoed back byte for byte. |
| `POST /{tenant}/oauth2/v2.0/token` | Returns a fixed access token and refresh token. |
| `GET /beta/me`, `GET /v1.0/me` | The attacker's profile. |
| `POST /beta/users/{id}/onlineMeetings` | Creates a fake meeting and returns a join URL. |

Every request is logged to stdout with a timestamp. That log is how you see whether a callback reached the token endpoint, which is the check described in the README's "What to look for".

## Requirements

- **A certificate.** `mock_idp.py` loads `/certs/server.crt` and `/certs/server.key` from absolute paths, so whatever runs it has to see the `certs` folder at `/certs`. `setup/gen-cert.ps1` writes those two files, and it prints the docker command that mounts them.
- **Port 443 free**, and the hosts entries from `setup/hosts.ps1` in place, so `login.microsoftonline.com` resolves to this machine.
- **The CA trusted** by `setup/trust-ca.ps1`, otherwise the browser rejects the certificate.

## Running it

From the repository root, after `setup/gen-cert.ps1`:

```powershell
docker run --rm -d --name lab-idp -p 443:443 -v "${PWD}\certs:/certs" -v "${PWD}\mock-idp:/app" python:3.12-slim python /app/mock_idp.py
docker logs -f lab-idp
```

The two mounts are the whole trick: `certs` becomes `/certs`, which is where the script looks, and `mock-idp` becomes `/app`, so the script itself is readable inside the container.

Running it outside a container needs the same layout: on Windows that means WSL or another environment where `/certs` exists at the root. The container is simpler.

## What to change, and what not to

The identity it issues is the `ATTACKER` dictionary at the top of the file: id, display name, mail and user principal name. The tokens are the two constants below it. Both are fixed on purpose, so the flow completes the same way every run and the interesting part stays the state value.

The page carries a red lab note saying the code could be replayed with a different state. That note records the hypothesis the lab started from. It is left in because it is part of the record, and the report explains why the source does not support it.

## Notes

- Nothing here is Microsoft code, and no Microsoft service is contacted.
- The certificate and key are not in this folder and never should be. `certs/` and `*.key` are git-ignored, and `setup/gen-cert.ps1` recreates them on any machine in seconds.
- The code, the tokens and the meeting are all fake. Nothing this provider returns is valid anywhere.
