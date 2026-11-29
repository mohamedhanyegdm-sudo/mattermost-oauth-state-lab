# setup

Three Windows scripts that prepare this machine for the lab. Each one changes something locally, each is reversible, and none of them is needed outside the lab.

Run them from an **elevated PowerShell window** (right-click PowerShell, choose **Run as Administrator**), from the repository root.

## gen-cert.ps1

Creates the lab certificate authority and the mock provider's server certificate.

```powershell
.\setup\gen-cert.ps1
```

It writes four files into `certs\`:

| File | What it is |
| --- | --- |
| `mattermost-lab-ca.crt` | The CA certificate. This is what `trust-ca.ps1` imports. |
| `mattermost-lab-ca.key` | The CA private key. Used to sign the server certificate, nothing else. |
| `server.crt` | The server certificate, with `login.microsoftonline.com`, `graph.microsoft.com` and `graph.microsoftonline.com` as subject alternative names. |
| `server.key` | The server private key. |

`mock_idp.py` loads `/certs/server.crt` and `/certs/server.key`, so the `certs` folder has to be mounted at `/certs` when the provider runs. The script prints the docker command that does it, and the same command is in the README quick start and in [mock-idp/README.md](../mock-idp/README.md).

It needs OpenSSL. Git for Windows ships a copy, and the script looks there when `openssl` is not on the PATH. If a file already exists it stops and says so; pass `-Force` to overwrite. Overwriting the CA means any machine that already trusts the old one has to import the new one again.

The two `.key` files are secrets for this machine only. They are git-ignored. Do not commit them, paste them into a chat, or copy them anywhere else.

## hosts.ps1

Maps three hostnames to the loopback address, so the plugin's requests to Microsoft land on the mock identity provider instead:

```
login.microsoftonline.com
graph.microsoft.com
graph.microsoftonline.com
```

```powershell
.\setup\hosts.ps1
```

What it does:

- Checks for elevation first and stops with a clear message if the window is not elevated.
- Reads the hosts file and checks whether each hostname is already mapped to the target address. A hostname that is already mapped is left alone, so running it twice is harmless.
- Writes a timestamped backup of the hosts file next to it before the first change.
- Appends the missing entries as one marked block, and nothing else in the file is touched.
- Runs `ipconfig /flushdns`, then reports what each hostname resolves to now.

If you want a different address, pass it with `-Address`.

## trust-ca.ps1

Imports the lab CA certificate into the current user's Trusted Root Certification Authorities store, which is what makes the mock provider's HTTPS certificate acceptable to Windows and the browser.

```powershell
.\setup\trust-ca.ps1 -CertificatePath .\certs\mattermost-lab-ca.crt
```

The certificate has to exist first, so run `gen-cert.ps1` before this. The script prints the subject, issuer, thumbprint and validity dates before it imports anything, so you can see what you are trusting, and it warns if the file is not a CA certificate.

The import goes to `CurrentUser`, not `LocalMachine`: it affects this Windows account only.

**This is a real trust change.** While the lab CA is trusted, this account accepts any certificate signed by it, including one made with a leaked copy of the CA key. Remove it when the lab is finished. Windows may also show a security warning dialog during the import; that dialog is expected.

## Undoing all three

**Remove the CA.** By thumbprint, in a normal PowerShell window:

```powershell
Get-ChildItem Cert:\CurrentUser\Root |
  Where-Object { $_.Subject -like '*Mattermost Lab CA*' } |
  Remove-Item
```

Or open `certmgr.msc`, go to **Trusted Root Certification Authorities > Certificates**, find the lab CA by name, and delete it.

**Remove the hosts entries.** Delete the lines between the two marker comments, which are the only lines the script added:

```
# --- mattermost-oauth-state-lab (managed block, safe to delete) ---
...
# --- end mattermost-oauth-state-lab ---
```

The hosts file is at `C:\Windows\System32\drivers\etc\hosts` and needs an elevated editor. The script's backup file sits next to it as `hosts.lab-backup-<timestamp>` and can be copied back over it instead. Run `ipconfig /flushdns` afterwards.

**Remove the certificates.** Delete the `certs` folder. Nothing outside the lab uses it, and `gen-cert.ps1` recreates it whenever you need it again.

## Notes

- None of the three scripts touches Mattermost, Docker, or the plugin. They only change this machine's name resolution, trust store and a local folder of certificates.
- `hosts.ps1` is safe to run repeatedly, `gen-cert.ps1` refuses to overwrite without `-Force`, and `trust-ca.ps1` notices a certificate that is already imported.
- All three are for a lab on your own machine. Do not run them on a shared or work computer.
