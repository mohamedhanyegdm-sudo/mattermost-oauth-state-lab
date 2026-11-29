<#
.SYNOPSIS
    Prints the OAuth state values the MS Teams Meetings plugin has stored.

.DESCRIPTION
    Read-only helper. It runs one SELECT against the plugin's key/value table
    (pluginkeyvaluestore) inside the Postgres container, and prints for each
    row: the key, the decoded value, and the expiry.

    Two columns are the point of the exercise:

      value      On v3.0.0 the stored value has the form
                 msteamsmeetinguserstate_<userID>_<channelID>_true: a constant
                 prefix, a Mattermost user id, a channel id and a boolean, with
                 no random part anywhere. With PR #183 applied the value also
                 carries a 64-character hex nonce from crypto/rand.
      expire_at  0 means no expiry at all, which is what KVSet writes. A
                 non-zero value is a Unix timestamp in milliseconds, and this
                 script prints it as a local date.

    Mattermost stores plugin key/value data with the value base64-encoded, so
    the query decodes it rather than leaving it to be decoded by hand.

    Nothing here writes to the database, and nothing sends a request to
    Mattermost. It only reads rows that a connect command already produced.

.PARAMETER Container
    Name of the Postgres container. mm-db in docker-compose.yml.

.PARAMETER DbUser
    Database user. Matches POSTGRES_USER in .env.example.

.PARAMETER Database
    Database name. Matches POSTGRES_DB in .env.example.

.PARAMETER PluginId
    Plugin whose key/value rows to print.

.EXAMPLE
    .\scripts\verify-state.ps1

.EXAMPLE
    .\scripts\verify-state.ps1 -Container mm-db -Database mattermost

.NOTES
    Run this after a /msteams connect, before completing the flow, to see the
    value the plugin is waiting for.
#>
[CmdletBinding()]
param(
    [string]$Container = 'mm-db',
    [string]$DbUser = 'mmuser',
    [string]$Database = 'mattermost',
    [string]$PluginId = 'com.mattermost.msteamsmeetings'
)

$ErrorActionPreference = 'Stop'

# --- Make sure the container is there before asking psql anything --------
$running = docker ps --filter "name=^/$Container$" --format '{{.Names}}'
if (-not $running) {
    Write-Host "Container '$Container' is not running." -ForegroundColor Red
    Write-Host 'Start the stack with: docker compose up -d'
    exit 1
}

$sql = "SELECT ""Key"" AS key, convert_from(decode(""Value"", 'base64'), 'UTF8') AS value, ""ExpireAt"" AS expire_at " +
       "FROM pluginkeyvaluestore WHERE ""PluginId"" = '$PluginId' ORDER BY ""Key"";"

Write-Host "Reading stored state for $PluginId from $Container ($Database)" -ForegroundColor Cyan
Write-Host ''

# -A and -t give plain rows with no header and no padding, so the output can be
# split on the field separator instead of parsed out of an aligned table.
$rows = docker exec $Container psql -U $DbUser -d $Database -A -t -F '|' -c $sql

if (-not $rows) {
    Write-Host 'No rows for this plugin.' -ForegroundColor Yellow
    Write-Host 'Run /msteams connect in Mattermost first: the plugin writes the row'
    Write-Host 'when it starts the flow, and a completed callback deletes it again.'
    exit 0
}

foreach ($row in $rows) {
    if ([string]::IsNullOrWhiteSpace($row)) { continue }

    # key | value | expire_at  (the value itself never contains a pipe)
    $parts = $row -split '\|'
    if ($parts.Count -lt 3) { continue }

    $key      = $parts[0]
    $expireAt = $parts[$parts.Count - 1]
    $value    = ($parts[1..($parts.Count - 2)] -join '|')

    if ($expireAt -eq '0') {
        $expiryText = 'never expires (ExpireAt = 0)'
    }
    else {
        try {
            $when = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$expireAt).LocalDateTime
            $expiryText = "expires $($when.ToString('yyyy-MM-dd HH:mm:ss')) local"
        }
        catch {
            $expiryText = "expires at raw value $expireAt"
        }
    }

    Write-Host ("Key    : {0}" -f $key) -ForegroundColor Green
    Write-Host ("Value  : {0}" -f $value)
    Write-Host ("Expiry : {0}" -f $expiryText)

    if ($value -like 'msteamsmeetinguserstate_*') {
        $segments = $value -split '_'
        if ($segments.Count -eq 4) {
            Write-Host ("         prefix={0}  userID={1}  channelID={2}  flag={3}" -f $segments[0], $segments[1], $segments[2], $segments[3]) -ForegroundColor DarkGray
            Write-Host '         No nonce: this value is reconstructible from the user id and the channel id.' -ForegroundColor DarkGray
        }
    }
    elseif ($value -match '^msteamsmeetinguserstate_[0-9a-fA-F]{64}_') {
        Write-Host '         Carries a 64-character hex nonce: this is the PR #183 form.' -ForegroundColor DarkGray
    }

    Write-Host ''
}
