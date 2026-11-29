# Mattermost OAuth State Lab

A two-account local lab for the OAuth account-linking flow of the Mattermost MS Teams Meetings plugin.
It runs the flow end to end and shows what the plugin's `state` handling actually does.

## What this shows

The lab did not reproduce a code-replay defect: a callback carrying one account's authorization code, offered in another account's session, is rejected before the code is exchanged. Reading the plugin source is what settled that, after the browser on its own had suggested otherwise. The callback does compare the state, and it does check the user id inside the state against the authenticated session. What the source review did show is a narrower weakness: the state value is predictable, it never expires, and it is not bound to the browser session that started the flow.

## Status

Lab observation only. This is not a vulnerability report, no third-party system or tenant was involved, and every request stayed on one machine against a mock identity provider. The behaviour described here is already tracked upstream as MM-68682, with a fix open in pull request #183.

## Architecture

Everything ran on one host. The plugin was not modified, and no traffic left the machine: the mock provider answers on the real Microsoft hostnames through local hosts entries and a locally trusted CA, so the plugin's tenant, client and redirect settings needed no changes for the lab.

| Component | Detail |
| --- | --- |
| Mattermost | Team Edition in Docker, `http://localhost:8065`, site URL `http://localhost:8065` |
| Plugin | `com.mattermost.msteamsmeetings` v3.0.0, enabled, tenant and client IDs pointing at the mock provider |
| Mock identity provider | `mock-idp/mock_idp.py` in this repository, standing in for `login.microsoftonline.com` under tenant `labtenant.onmicrosoft.com`, issuing a fixed identity and showing the callback URL it is about to send |
| Accounts | `@attacker` (attacker@labtenant.onmicrosoft.com at the provider) and `@victim` in Mattermost, both in one team |
| Channel | `town-square`, whose channel id appears inside the state value |

The flow has three steps, and they are the same three steps any OAuth client has:

1. **Connect.** A signed-in user runs `/msteams connect`. The plugin builds a state value, stores it in its key/value store, and redirects the browser to the provider with that state attached.
2. **Authorize.** The provider authenticates whoever is signed in there and redirects back to `/plugins/com.mattermost.msteamsmeetings/oauth2/complete` with a code and the state it was given.
3. **Complete.** The plugin checks the returned state against the stored one, checks the user, exchanges the code for a token, and records the link.

## Quick start (Windows)

The commands assume PowerShell at the repository root, and Docker Desktop running.

**1. Create the environment file.** Copy the example and set a local password. Nothing here leaves the machine.

```powershell
Copy-Item .env.example .env
notepad .env
```

**2. Start the stack.** Postgres first, then Mattermost once the database is healthy.

```powershell
docker compose up -d
docker compose ps
```

Open `http://localhost:8065` and create the first account in the browser. The screenshots use `@labadmin` as that account.

**3. Point the Microsoft hostnames at this machine.** Run this in an elevated PowerShell (Run as Administrator). The script is idempotent and flushes the DNS cache.

```powershell
.\setup\hosts.ps1
```

**4. Generate the lab certificates.** Creates a local CA and a server certificate carrying the three Microsoft hostnames as subject alternative names, in `certs\`. Needs OpenSSL, which comes with Git for Windows; the script looks there if it is not on your PATH.

```powershell
.\setup\gen-cert.ps1
```

**5. Trust the lab CA.** Run this elevated. It is a real trust change on this machine, and setup/README.md says how to undo it.

```powershell
.\setup\trust-ca.ps1 -CertificatePath .\certs\mattermost-lab-ca.crt
```

**6. Install and enable the plugin.** Take the v3.0.0 release tarball from the plugin repository's releases page.

```powershell
docker cp .\com.mattermost.msteamsmeetings-3.0.0.tar.gz mm-server:/tmp/
docker exec mm-server mmctl --local plugin add /tmp/com.mattermost.msteamsmeetings-3.0.0.tar.gz
docker exec mm-server mmctl --local plugin enable com.mattermost.msteamsmeetings
```

**7. Create the two lab accounts.** Replace the passwords; the site's default minimum length is 8 characters.

```powershell
docker exec mm-server mmctl --local user create --email attacker@lab.local --username attacker --password "REPLACE-WITH-A-PASSWORD"
docker exec mm-server mmctl --local user create --email victim@lab.local --username victim --password "REPLACE-WITH-A-PASSWORD"
docker exec mm-server mmctl --local user list
```

Add both accounts to the team, or let them join from the invite link, so that they share `town-square`.

**8. Configure the plugin.** In the System Console, go to **Plugins > MS Teams Meetings** and fill in the four settings on its configuration page:

- **Tenant ID**: `labtenant.onmicrosoft.com`
- **Client ID**: the client id of your mock app registration
- **Client Secret**: any non-empty value the mock provider accepts
- **Encryption Key**: a throwaway value, used for tokens at rest

The redirect URI registered with the mock provider must be exactly:

```
http://localhost:8065/plugins/com.mattermost.msteamsmeetings/oauth2/complete
```

**9. Start the mock identity provider.** It loads `/certs/server.crt` and `/certs/server.key`, so the `certs` folder has to be mounted at `/certs`. It answers on port 443 for `login.microsoftonline.com`, which the hosts entry already points at this machine.

```powershell
docker run --rm -d --name lab-idp -p 443:443 -v "${PWD}\certs:/certs" -v "${PWD}\mock-idp:/app" python:3.12-slim python /app/mock_idp.py
docker logs -f lab-idp
```

The log prints every request, which is how you see whether a callback reached the token endpoint. [mock-idp/README.md](mock-idp/README.md) covers the endpoints and what to change in it.

**10. Run the flow.** Sign in to Mattermost as `@attacker`, open Town Square, and run:

```
/msteams connect
```

Follow the link the bot sends you in its direct message, sign in at the mock provider, and continue. The bot answers with a success message only that account can see. Repeat the whole flow signed in as `@victim` to watch the state value change with the account.

**11. Inspect the stored state.** The read-only helper prints what the plugin stored, and when it expires.

```powershell
.\scripts\verify-state.ps1
```

## What to look for

**Before PR #183** (this is v3.0.0), the state value is assembled in `server/state.go` and has the form:

```
msteamsmeetinguserstate_<userID>_<channelID>_true
```

A constant prefix, the Mattermost user id, the channel id and a boolean, joined with underscores. There is no random component, and it is written with `KVSet`, so it carries no expiry.

**After PR #183**, the value gains a 32-byte nonce from `crypto/rand`, hex encoded, and `ParseState` rejects anything whose nonce is not 64 hex characters. The stored state is written with `KVSetWithExpiry` and a 10-minute TTL, and the comparison becomes constant-time.

**The one decisive check.** Read the stored value with `scripts/verify-state.ps1`, then build the callback URL by hand with that exact state and send it from a session signed in as the account it belongs to. On v3.0.0 the request reaches the token endpoint, because the value is reconstructible rather than secret: knowing the user id and the channel id is enough to produce it. On a build with PR #183 applied the same value fails parsing, returns HTTP 400 with `invalid state`, and no token request is made. Change the user id segment to another account's id and v3.0.0 answers HTTP 401 `Not authorized, incorrect user` instead.

## Findings summary

The callback performs these checks, in this order. The session check at `server/http.go:79` runs before all of them: without an authenticated user the request is refused with 401.

| # | Where | What it does |
| --- | --- | --- |
| 1 | `server/http.go:103` | Calls `ParseState` (`server/state.go:46`). The value is split on underscores and must have exactly four components; anything else is 400 `invalid state`. |
| 2 | `server/http.go:117` | Compares the stored state with the presented state. A mismatch is 400 `invalid state`, and the code is never used. |
| 3 | `server/http.go:123` | Calls `DeleteState` and discards the result (`_ = p.DeleteState(key)`), so a failed delete leaves the state valid after it has been used. |
| 4 | `server/http.go:125` | Compares the user id inside the state with the session's user id. A mismatch is 401 `Not authorized, incorrect user`. This is what stops a state that is valid for one account from being redeemed by another. |
| 5 | `server/http.go:131` | Calls `conf.Exchange(ctx, code)`, the token request. Only reached after checks 1, 2 and 4 have passed. |

**The weakness, in plain terms.** The state is built from two public identifiers and a constant, so it is guessable by anyone who can see a channel URL or an API response. It has no expiry, so a leaked value stays valid until the next connect overwrites it. It says nothing about the browser that started the flow, so it is not the binding RFC 6749 section 10.12 asks for, even though it is compared as if it were. The full value is logged when parsing fails, and the completion route has no rate limit. None of that adds up to an account takeover on its own, because checks 2 and 4 both have to pass, and check 4 requires the callback to arrive in a session already authenticated as the user named in the state. What it does cost is the margin the parameter exists to provide: the comparison can no longer tell a callback the user's browser was sent to from one an attacker constructed.

## Screenshots

All fourteen are here, in the order the work was recorded. Number 14 is the host preparation, which happened before everything else even though it was captured last. Identifiers are readable in them: the 26-character strings are Mattermost user and channel ids, and the `psql` output in number 11 is the reference that maps them to accounts.

![Mock identity provider landing page](docs/screenshots/01-mock-idp-landing.jpg)

**01.** The mock provider's landing page, served on `login.microsoftonline.com`, confirming the stand-in service is up and naming the single identity it issues, attacker@labtenant.onmicrosoft.com.

![Plugin configuration](docs/screenshots/02-plugin-config.jpg)

**02.** The plugin's configuration page in the System Console: `com.mattermost.msteamsmeetings` v3.0.0 enabled, with the tenant ID, client ID, client secret and at-rest encryption key pointing at the mock provider.

![Town Square as labadmin](docs/screenshots/03-town-square-labadmin.jpg)

**03.** Town Square with the session signed in as `@labadmin`, showing the attacker's `/msteams connect` attempts and the bot's private link prompt.

![First provider sign-in](docs/screenshots/04-signin-attacker-callback-1.jpg)

**04.** The mock provider's consent screen, signed in as attacker@labtenant.onmicrosoft.com, showing the full callback URL: a code, and a state of the form `msteamsmeetinguserstate_<userID>_<channelID>_true` with no separator or randomness anywhere in it.

![Bot link and success](docs/screenshots/05-bot-link-and-success.jpg)

**05.** The bot's direct message to the account that completed the flow: the link prompt, then "You have successfully connected to MS Teams Meetings", both marked "Only visible to you".

![Town Square as victim](docs/screenshots/06-town-square-victim.jpg)

**06.** The same channel with the session signed in as `@victim`, the attacker's earlier connect commands still in the history, which is how the two accounts are shown to share one team and one channel.

![Second provider sign-in](docs/screenshots/07-signin-attacker-callback-2.jpg)

**07.** A second run through the provider, again as the attacker, with a new code and a state whose middle segment is now `@victim`'s id. The channel segment and the trailing `true` are unchanged.

![Browser tabs](docs/screenshots/08-browser-tabs-victim.jpg)

**08.** One browser session with several tabs open across the channel, the two provider sign-ins, the Mattermost login and the connect page, which is the arrangement the state parameter is supposed to notice.

![mmctl user help](docs/screenshots/09-mmctl-user-help.jpg)

**09.** The `mmctl user` command help, used as the reference for the correct flag names, and a password reset for the victim account run inside the container.

![mmctl user list](docs/screenshots/10-mmctl-user-list.jpg)

**10.** `mmctl user list` showing the eight accounts in the instance, followed by the channel list, and a password reset that first fails on a `--password` flag this `mmctl` version does not accept.

![mmctl channel command and psql](docs/screenshots/11-mmctl-channel-command.jpg)

**11.** An `mmctl channel add` that printed its help instead of running because the argument order was wrong, then the same shell querying the database directly with `psql` for the user list and the `town-square` channel id. This is the reference table for the whole report.

![Channel view as victim](docs/screenshots/12-channel-view-victim.jpg)

**12.** The channel area on its own, without browser chrome, as `@victim`: the attacker's two connect commands, the victim's own connect command, and the bot's private link prompt.

![Third provider sign-in](docs/screenshots/13-signin-attacker-callback-3.jpg)

**13.** A third sign-in at the mock provider. The channel segment of the state is the id `psql` returned for `town-square`, and the user segment is the attacker's id: three runs, two accounts, one unchanged channel.

![Hosts entries and CA setup](docs/screenshots/14-hosts-and-ca-setup.jpg)

**14.** The host being prepared: two hosts entries pointing `login.microsoftonline.com` and `graph.microsoft.com` at 127.0.0.1, a `Mattermost Lab CA` certificate added to the trusted root store, and the DNS cache flushed. That is the whole interception.

## Full report

The write-up with the complete walkthrough, the source reading and the upstream comparison is in [docs/lab-report.pdf](docs/lab-report.pdf).

## References

- RFC 6749, section 10.12, Cross-Site Request Forgery: <https://www.rfc-editor.org/rfc/rfc6749#section-10.12>
- Plugin repository, `mattermost/mattermost-plugin-msteams-meetings`: <https://github.com/mattermost/mattermost-plugin-msteams-meetings>
- Pull request #183, "MM-68682 Improve OAuth state handling": <https://github.com/mattermost/mattermost-plugin-msteams-meetings/pull/183>
- Mattermost responsible disclosure: <https://mattermost.com/security-vulnerability-report/>

## License

MIT, copyright Mohamed Hany, 2026. See [LICENSE](LICENSE).

Not affiliated with Mattermost. Mattermost is a trademark of Mattermost, Inc. This repository is an independent lab and is not endorsed by or connected to Mattermost or Microsoft.
