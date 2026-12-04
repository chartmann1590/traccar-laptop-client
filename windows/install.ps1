<#
.SYNOPSIS
  One-step installer for the Windows Traccar tray client.

.DESCRIPTION
  Run from an elevated PowerShell prompt in the folder containing
  traccar-tray.ps1:

      powershell -ExecutionPolicy Bypass -File .\install.ps1 `
          -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'

  It writes traccar-client.conf next to the tray script, removes any old
  "Traccar Reporter" scheduled task (so there is exactly ONE reporter
  path), registers the "Traccar Tray Client" Scheduled Task at logon
  (running as the current interactive user so Windows Location consent
  applies), and starts the tray client now. The tray host itself runs
  the reporter loop every 5 minutes.

  Location prerequisite (one-time, in the Windows UI):
  Settings > Privacy & security > Location -- "Location services" ON and
  "Allow desktop apps to access your location" ON.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ServerUrl,
    [Parameter(Mandatory = $true)][string]$DeviceId,
    [string]$TaskName = 'Traccar Tray Client',
    [int]$IntervalSeconds = 300
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$tray = Join-Path $here 'traccar-tray.ps1'
if (-not (Test-Path -LiteralPath $tray)) { throw "traccar-tray.ps1 not found in $here" }

@"
TRACCAR_URL=$($ServerUrl.TrimEnd('/'))
TRACCAR_DEVICE_ID=$DeviceId
"@ | Set-Content -LiteralPath (Join-Path $here 'traccar-client.conf') -Encoding ASCII
Write-Host 'Wrote traccar-client.conf'

# Exactly one reporter path: drop the legacy per-run reporter task.
Unregister-ScheduledTask -TaskName 'Traccar Reporter' -Confirm:$false -ErrorAction SilentlyContinue

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$tray`" -IntervalSeconds $IntervalSeconds"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 0) `
    -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $settings -Principal $principal -Force | Out-Null
Write-Host "Registered Scheduled Task '$TaskName' (at logon, tray loop every $IntervalSeconds s)"

Start-ScheduledTask -TaskName $TaskName
Write-Host 'Started tray client via the task. Confirm the tray icon tooltip shows a last-post time, then check Traccar.'
