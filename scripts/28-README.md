# scripts

## verify-state.ps1

Prints the OAuth state values the MS Teams Meetings plugin has stored, so you
can see the value the plugin is waiting for and whether it has an expiry.

```powershell
.\scripts\verify-state.ps1
```

It reads the plugin's key/value table (`pluginkeyvaluestore`) through
`docker exec` and `psql`, which is the same route the screenshots use:

```sql
SELECT "Key", convert_from(decode("Value", 'base64'), 'UTF8'), "ExpireAt"
FROM pluginkeyvaluestore
WHERE "PluginId" = 'com.mattermost.msteamsmeetings';
```

Mattermost stores plugin key/value data base64-encoded, so the value is decoded
inside the query and printed as text.

For each row it prints:

- **Key**: the per-user key the plugin derived from the user id.
- **Value**: the state itself. On v3.0.0 it is `msteamsmeetinguserstate_<userID>_<channelID>_true`, and the script also splits it into its four segments so the user id and channel id are visible. With PR #183 applied the value carries a 64-character hex nonce instead, and the script says so.
- **Expiry**: `ExpireAt = 0` means no expiry, which is what `KVSet` writes and what v3.0.0 uses. A non-zero value is a Unix timestamp in milliseconds and is printed as a local date; PR #183 writes one, ten minutes out.

### When to run it

Run it after `/msteams connect` and **before** you complete the flow at the mock
provider. The plugin writes the row when the flow starts and the callback
deletes it again, so after a successful link the table is empty for that user.

### What it does not do

It is read-only: one `SELECT`, no writes, no requests to Mattermost, and it does
not construct or send any callback. It is a viewer for state that a normal
connect command already produced.

### Options

| Option | Default | Meaning |
| --- | --- | --- |
| `-Container` | `mm-db` | Postgres container name from `docker-compose.yml` |
| `-DbUser` | `mmuser` | Database user, matching `POSTGRES_USER` |
| `-Database` | `mattermost` | Database name, matching `POSTGRES_DB` |
| `-PluginId` | `com.mattermost.msteamsmeetings` | Plugin whose rows to print |
