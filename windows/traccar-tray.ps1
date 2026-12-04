<#
.SYNOPSIS
  Traccar tray client for Windows (no official desktop client exists).

.DESCRIPTION
  A notification-area (tray) host that is the SINGLE reporter path on the
  machine: it runs the reporter loop every ~5 minutes using Windows
  Geolocation (Windows.Devices.Geolocation), POSTs the fix to the Traccar
  server in OsmAnd format, and shows a tray icon whose tooltip and menu
  show the last successful post time, with Pause / Report now / Exit.

  Configuration (first match wins per setting):
    1. Environment variables: TRACCAR_URL, TRACCAR_DEVICE_ID
    2. traccar-client.conf next to this script (KEY=VALUE lines)
    3. Built-in placeholder defaults (must be changed before real use)

  Start it (install.ps1 registers a logon Scheduled Task that does this):
      powershell -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File traccar-tray.ps1

.NOTES
  Requires: Windows 10/11, PowerShell 5.1+, Location services ON and
  "Allow desktop apps to access your location" ON.
#>
# NOTE: no [CmdletBinding()] here -- on Windows PowerShell 5.1 an advanced
# script's param defaults cannot use $PSScriptRoot when run via -File from
# Task Scheduler (the process exits with code 1 before any code runs).
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'traccar-client.conf'),
    [string]$LogPath    = (Join-Path $PSScriptRoot 'traccar-tray.log'),
    [int]$IntervalSeconds = 300
)
$ErrorActionPreference = 'Stop'
try { Add-Content -LiteralPath $LogPath -Value ('{0} [INFO] Tray process starting (pid {1}, session {2})' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $PID, [System.Diagnostics.Process]::GetCurrentProcess().SessionId) -Encoding UTF8 } catch { }

# Single instance: exactly one tray/reporter process per user.
$script:Mutex = New-Object System.Threading.Mutex($false, 'TraccarTrayClient-SingleInstance')
if (-not $script:Mutex.WaitOne(0, $false)) { exit 0 }

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch { }
}

function Get-Config {
    $cfg = @{ TRACCAR_URL = 'https://traccar.example.com'; TRACCAR_DEVICE_ID = 'your-device-id' }
    if (Test-Path -LiteralPath $ConfigPath) {
        foreach ($raw in Get-Content -LiteralPath $ConfigPath) {
            $line = $raw.Trim()
            if ($line -eq '' -or $line.StartsWith('#') -or $line.StartsWith(';')) { continue }
            $idx = $line.IndexOf('=')
            if ($idx -lt 1) { continue }
            $key = $line.Substring(0, $idx).Trim(); $val = $line.Substring($idx + 1).Trim()
            if ($cfg.ContainsKey($key)) { $cfg[$key] = $val }
        }
    }
    foreach ($key in @('TRACCAR_URL', 'TRACCAR_DEVICE_ID')) {
        $envVal = [Environment]::GetEnvironmentVariable($key)
        if (-not [string]::IsNullOrWhiteSpace($envVal)) { $cfg[$key] = $envVal.Trim() }
    }
    return $cfg
}

function Await-WinRt {
    param($AsyncOperation, [Type]$ResultType)
    $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() |
        Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($AsyncOperation))
    $netTask.Wait(-1) | Out-Null
    return $netTask.Result
}

# Returns hashtable: Ok(bool), Message, Lat, Lon, Accuracy, Time
function Invoke-ReportOnce {
    $cfg = Get-Config
    $serverUrl = $cfg['TRACCAR_URL'].TrimEnd('/'); $deviceId = $cfg['TRACCAR_DEVICE_ID']
    if ($serverUrl -match 'example\.com' -or $deviceId -eq 'your-device-id' -or
        [string]::IsNullOrWhiteSpace($serverUrl) -or [string]::IsNullOrWhiteSpace($deviceId)) {
        Write-Log 'Not configured: set TRACCAR_URL and TRACCAR_DEVICE_ID.' 'ERROR'
        return @{ Ok=$false; Message='Not configured' }
    }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime -ErrorAction SilentlyContinue
        $null = [Windows.Devices.Geolocation.Geolocator, Windows.Devices, ContentType = WindowsRuntime]
        $null = [Windows.Devices.Geolocation.GeolocationAccessStatus, Windows.Devices, ContentType = WindowsRuntime]
        $null = [Windows.Devices.Geolocation.Geoposition, Windows.Devices, ContentType = WindowsRuntime]
        $access = Await-WinRt ([Windows.Devices.Geolocation.Geolocator]::RequestAccessAsync()) ([Windows.Devices.Geolocation.GeolocationAccessStatus])
        if ($access -ne [Windows.Devices.Geolocation.GeolocationAccessStatus]::Allowed) {
            Write-Log "LOCATION_ACCESS_DENIED status=$access" 'ERROR'
            return @{ Ok=$false; Message="Location access denied ($access)" }
        }
        $geolocator = New-Object Windows.Devices.Geolocation.Geolocator
        $geolocator.DesiredAccuracyInMeters = 100
        $position = Await-WinRt ($geolocator.GetGeopositionAsync()) ([Windows.Devices.Geolocation.Geoposition])
        if ($null -eq $position -or $null -eq $position.Coordinate) {
            Write-Log 'No position available.' 'ERROR'; return @{ Ok=$false; Message='No position available' }
        }
        $point = $position.Coordinate.Point.Position
        $lat = $point.Latitude; $lon = $point.Longitude; $accuracy = $position.Coordinate.Accuracy
        # Coordinate.Timestamp is a DateTimeOffset; use its own Unix conversion.
        # (Feeding .DateTime wall time to Get-Date -UFormat %s shifts the fix
        # by the local UTC offset -- verified live: deviceTime was 5h behind.)
        $epoch = $position.Coordinate.Timestamp.ToUnixTimeSeconds()
        $query = 'id={0}&lat={1}&lon={2}&timestamp={3}' -f [Uri]::EscapeDataString($deviceId),
            $lat.ToString([Globalization.CultureInfo]::InvariantCulture),
            $lon.ToString([Globalization.CultureInfo]::InvariantCulture), $epoch
        if ($null -ne $accuracy) { $query += '&accuracy=' + $accuracy.ToString([Globalization.CultureInfo]::InvariantCulture) }
        $response = Invoke-WebRequest -Uri "$serverUrl/?$query" -Method Post -UseBasicParsing -TimeoutSec 30
        if ([int]$response.StatusCode -eq 200) {
            $now = Get-Date
            Write-Log ("Reported lat={0} lon={1} accuracy={2}m timestamp={3} -> HTTP 200" -f $lat,$lon,$accuracy,$epoch)
            return @{ Ok=$true; Message='OK'; Lat=$lat; Lon=$lon; Accuracy=$accuracy; Time=$now }
        }
        Write-Log "POST returned HTTP $($response.StatusCode)" 'ERROR'
        return @{ Ok=$false; Message="HTTP $($response.StatusCode)" }
    } catch {
        Write-Log "Report failed: $($_.Exception.Message)" 'ERROR'
        return @{ Ok=$false; Message=$_.Exception.Message }
    }
}

# --- Tray host -----------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:Paused = $false
$script:LastSuccess = $null
$script:LastStatus = 'Starting'

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Information
$notify.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$itemStatus = New-Object System.Windows.Forms.ToolStripMenuItem
$itemStatus.Text = 'Traccar: starting'; $itemStatus.Enabled = $false
$itemNow = New-Object System.Windows.Forms.ToolStripMenuItem
$itemNow.Text = 'Report now'
$itemPause = New-Object System.Windows.Forms.ToolStripMenuItem
$itemPause.Text = 'Pause'
$itemExit = New-Object System.Windows.Forms.ToolStripMenuItem
$itemExit.Text = 'Exit'
[void]$menu.Items.Add($itemStatus)
[void]$menu.Items.Add($itemNow)
[void]$menu.Items.Add($itemPause)
[void]$menu.Items.Add('-')
[void]$menu.Items.Add($itemExit)
$notify.ContextMenuStrip = $menu

function Update-Tray {
    $last = if ($script:LastSuccess) { $script:LastSuccess.ToString('yyyy-MM-dd HH:mm:ss') } else { 'never' }
    $state = if ($script:Paused) { 'Paused' } else { 'Running' }
    $notify.Text = "Traccar Tray - $state - last post: $last"
    if ($notify.Text.Length -gt 63) { $notify.Text = $notify.Text.Substring(0,63) }
    $itemStatus.Text = "Last successful post: $last ($script:LastStatus)"
    $itemPause.Text = if ($script:Paused) { 'Resume' } else { 'Pause' }
}
function Do-Report {
    if ($script:Paused) { return }
    $r = Invoke-ReportOnce
    if ($r.Ok) { $script:LastSuccess = $r.Time; $script:LastStatus = "OK acc=$($r.Accuracy)m" } else { $script:LastStatus = $r.Message }
    Update-Tray
}
$itemNow.Add_Click({ Do-Report })
$itemPause.Add_Click({ $script:Paused = -not $script:Paused; Update-Tray })
$itemExit.Add_Click({ $notify.Visible = $false; [System.Windows.Forms.Application]::Exit() })
$notify.Add_DoubleClick({ Do-Report })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = [Math]::Max(30, $IntervalSeconds) * 1000
$timer.Add_Tick({ Do-Report })
Update-Tray
Write-Log "Tray started interval=${IntervalSeconds}s"
Do-Report
$timer.Start()
[System.Windows.Forms.Application]::Run()
$timer.Stop(); $notify.Dispose()
Write-Log 'Tray exited'
