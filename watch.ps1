# Cloud (GitHub Actions) version of the Eldorado order/notification watcher.
# Credentials come from environment variables (GitHub Actions Secrets), never a local file -
# the workflow passes ELDORADO_CLIENT_ID / ELDORADO_CLIENT_SECRET / NTFY_TOPIC as env vars.
#
# State persists by committing state/eldorado-watch-state.json back to the repo each run
# (the workflow's own "Commit updated state" step does that after this script runs). The
# state always includes a lastChecked timestamp that changes every run, so there is always
# something to commit - this keeps the repo "active", which matters because GitHub auto-
# disables a scheduled workflow after 60 days with no commits at all.
#
# First run ever (no state file yet): just records the current baseline and does not notify -
# otherwise it would "discover" every pre-existing order/notification and spam one alert each.
#
# This repo is public, so its Actions run logs are public too - the Notify function only
# ever logs the notification TITLE, never the body (buyer username / order amount / category),
# since that only needs to reach the phone via ntfy, not sit in a public log.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$stateDir  = Join-Path $PSScriptRoot 'state'
New-Item -ItemType Directory -Force $stateDir | Out-Null
$stateFile = Join-Path $stateDir 'eldorado-watch-state.json'
$ntfyTopic = "https://ntfy.sh/$env:NTFY_TOPIC"

function Notify([string]$title, [string]$body) {
    try {
        Invoke-WebRequest -Uri $ntfyTopic -Method Post -Body $body -Headers @{ Title = $title } -UseBasicParsing | Out-Null
        Write-Host "NOTIFIED: $title"
    } catch { Write-Host "ntfy push FAILED: $($_.Exception.Message)" }
}

try {
    $tokenResp = Invoke-WebRequest -Uri 'https://www.eldorado.gg/api/authentication/seller/token' -Method Post -ContentType 'application/json' -Body (@{ clientId = $env:ELDORADO_CLIENT_ID; clientSecret = $env:ELDORADO_CLIENT_SECRET } | ConvertTo-Json) -UseBasicParsing
    $token = ($tokenResp.Content | ConvertFrom-Json).accessToken
} catch {
    Write-Host "token fetch FAILED: $($_.Exception.Message)"
    exit 1
}
$headers = @{ Authorization = "Bearer $token" }

$top = $null
try {
    $orders = (Invoke-WebRequest -Uri 'https://www.eldorado.gg/api/v1/orders/me/seller/orders' -Headers $headers -UseBasicParsing).Content | ConvertFrom-Json
    $top = $orders.results | Select-Object -First 1
} catch { Write-Host "orders fetch FAILED: $($_.Exception.Message)" }

$unread = $null
try {
    $unread = ((Invoke-WebRequest -Uri 'https://www.eldorado.gg/api/notifications/me/unread-count' -Headers $headers -UseBasicParsing).Content | ConvertFrom-Json).unread
} catch { Write-Host "unread-count fetch FAILED: $($_.Exception.Message)" }

$state = $null
if (Test-Path $stateFile) { $state = Get-Content $stateFile -Raw | ConvertFrom-Json }

if (-not $state) {
    [pscustomobject]@{
        lastOrderId = $(if ($top) { $top.id } else { $null })
        lastUnread  = $unread
        lastChecked = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    } | ConvertTo-Json | Set-Content $stateFile -Encoding UTF8
    Write-Host "baseline set - first run, no notification sent"
    exit 0
}

if ($top -and $top.id -ne $state.lastOrderId) {
    $amount = "{0} {1}" -f $top.totalPrice.amount, $top.totalPrice.currency
    $cat = $top.orderOfferDetails.gameCategoryTitle
    Notify "Eldorado: New Order" "$($top.buyerUsername) - $amount - $cat"
}
if ($null -ne $unread -and $unread -gt $state.lastUnread) {
    Notify "Eldorado: New activity" "$unread unread notifications (was $($state.lastUnread))"
}

[pscustomobject]@{
    lastOrderId = $(if ($top) { $top.id } else { $state.lastOrderId })
    lastUnread  = $(if ($null -ne $unread) { $unread } else { $state.lastUnread })
    lastChecked = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
} | ConvertTo-Json | Set-Content $stateFile -Encoding UTF8
