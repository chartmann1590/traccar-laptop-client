<#
.SYNOPSIS
  One-step installer for the Windows Traccar Client GUI app.

.DESCRIPTION
  Run from an elevated PowerShell prompt in the folder containing
  traccar-gui.ps1:

      powershell -ExecutionPolicy Bypass -File .\install.ps1 `
          -ServerUrl 'https://traccar.example.com' -DeviceId 'your-device-id'

  It writes traccar-client.conf next to the GUI script, removes any
  legacy reporter tasks ("Traccar Reporter", "Traccar Tray Client") so
  there is exactly ONE reporter path, registers the "Traccar Client"
  Scheduled Task at logon (launches the GUI minimized to the tray,
  tracking ON, running as the current interactive user so Windows
  Location consent applies), creates a Desktop shortcut
  "Traccar Client", and starts the app now.

  Location prerequisite (one-time, in the Windows UI):
  Settings > Privacy & security > Location -- "Location services" ON and
  "Allow desktop apps to access your location" ON.
#>
param(
    [Parameter(Mandatory = $true)][string]$ServerUrl,
    [Parameter(Mandatory = $true)][string]$DeviceId,
    [string]$TaskName = 'Traccar Client',
    [int]$IntervalSeconds = 300
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$gui = Join-Path $here 'traccar-gui.ps1'
if (-not (Test-Path -LiteralPath $gui)) { throw "traccar-gui.ps1 not found in $here" }

@"
TRACCAR_URL=$($ServerUrl.TrimEnd('/'))
TRACCAR_DEVICE_ID=$DeviceId
TRACCAR_INTERVAL_SECONDS=$IntervalSeconds
TRACCAR_START_MINIMIZED=1
"@ | Set-Content -LiteralPath (Join-Path $here 'traccar-client.conf') -Encoding ASCII
Write-Host 'Wrote traccar-client.conf'

# Exactly one reporter path: drop every legacy reporter task.
foreach ($old in @('Traccar Reporter', 'Traccar Tray Client')) {
    Unregister-ScheduledTask -TaskName $old -Confirm:$false -ErrorAction SilentlyContinue
}

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$gui`" -Minimized"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Settings $settings -Principal $principal -Force | Out-Null
Write-Host "Registered Scheduled Task '$TaskName' (at logon, GUI minimized to tray)"

# Desktop shortcut (the launchable app entry).
$desktop = [Environment]::GetFolderPath('Desktop')
$lnkPath = Join-Path $desktop 'Traccar Client.lnk'
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath = 'powershell.exe'
$lnk.Arguments = "-STA -NoProfile -ExecutionPolicy Bypass -File `"$gui`" -Show"
$lnk.WorkingDirectory = $here
$lnk.Description = 'Traccar Client'
$lnk.Save()
Write-Host "Created shortcut '$lnkPath'"

Start-ScheduledTask -TaskName $TaskName
Write-Host 'Started the Traccar Client GUI (minimized to tray, tracking ON). Open it from the tray icon to check status.'
