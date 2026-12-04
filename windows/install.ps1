<#
.SYNOPSIS
  One-step installer for the Windows Traccar reporter.

.DESCRIPTION
  Run from an elevated PowerShell prompt in the folder containing
  traccar-report.ps1:

      powershell -ExecutionPolicy Bypass -File .\install.ps1 `
          -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'

  It writes traccar-client.conf next to the reporter, registers the
  "Traccar Reporter" Scheduled Task (at logon + every 5 minutes, running as
  the current user so Windows Location consent applies), and runs the
  reporter once immediately so you can confirm it works.

  Location prerequisite (one-time, in the Windows UI):
  Settings > Privacy & security > Location -- "Location services" ON and
  "Allow desktop apps to access your location" ON.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ServerUrl,
    [Parameter(Mandatory = $true)][string]$DeviceId,
    [string]$TaskName = 'Traccar Reporter',
    [int]$IntervalMinutes = 5
)

$ErrorActionPreference = 'Stop'
$here     = $PSScriptRoot
$reporter = Join-Path $here 'traccar-report.ps1'
if (-not (Test-Path -LiteralPath $reporter)) { throw "traccar-report.ps1 not found in $here" }

# 1. Config (real values live only in this local file, never in the package).
@"
TRACCAR_URL=$($ServerUrl.TrimEnd('/'))
TRACCAR_DEVICE_ID=$DeviceId
"@ | Set-Content -LiteralPath (Join-Path $here 'traccar-client.conf') -Encoding ASCII
Write-Host 'Wrote traccar-client.conf'

# 2. Scheduled Task: logon trigger + 5-minute repetition, current user.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$reporter`""
$logonTrigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$repeatTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action `
    -Trigger @($logonTrigger, $repeatTrigger) -Settings $settings `
    -Principal $principal -Force | Out-Null
Write-Host "Registered Scheduled Task '$TaskName' (at logon + every $IntervalMinutes min)"

# 3. Run once now and report the result.
Write-Host 'Running reporter once...'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $reporter
Write-Host "First run exit code: $LASTEXITCODE (0=reported, 2=location permission, see traccar-report.log)"
Write-Host 'Then confirm the device shows a fresh position in the Traccar web UI.'
