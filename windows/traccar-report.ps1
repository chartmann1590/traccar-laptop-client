<#
.SYNOPSIS
  Traccar reporter for Windows laptops/desktops (no official desktop client exists).

.DESCRIPTION
  Reads the current position from Windows Location Services
  (Windows.Devices.Geolocation.Geolocator) and POSTs it to a Traccar server
  in OsmAnd format. Intended to be run by a Scheduled Task every few minutes
  and at logon (see install.ps1).

  Configuration (first match wins per setting):
    1. Environment variables: TRACCAR_URL, TRACCAR_DEVICE_ID
    2. traccar-client.conf next to this script (KEY=VALUE lines)
    3. Built-in placeholder defaults (must be changed before real use)

  Exit codes:
    0 = position reported (HTTP 200)
    2 = Location access denied / unspecified (enable Location for desktop apps)
    3 = No position available
    4 = HTTP/network failure talking to the server
    5 = Not configured (placeholder values still in place)

.NOTES
  Requires: Windows 10/11, PowerShell 5.1+, Location services turned on and
  "Allow desktop apps to access your location" enabled in Settings > Privacy.
  The machine needs a location source (Wi-Fi positioning is typical on
  laptops without GPS); accuracy will reflect whatever Windows reports.
#>
# NOTE: no [CmdletBinding()] here -- on Windows PowerShell 5.1 an advanced
# script's param defaults cannot use $PSScriptRoot when run via -File from
# Task Scheduler (the process exits with code 1 before any code runs).
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'traccar-client.conf'),
    [string]$LogPath    = (Join-Path $PSScriptRoot 'traccar-report.log')
)

$ErrorActionPreference = 'Stop'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch { }
    Write-Host $line
}

function Get-Config {
    $cfg = @{
        TRACCAR_URL       = 'https://traccar.example.com'
        TRACCAR_DEVICE_ID = 'your-device-id'
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        foreach ($raw in Get-Content -LiteralPath $ConfigPath) {
            $line = $raw.Trim()
            if ($line -eq '' -or $line.StartsWith('#') -or $line.StartsWith(';')) { continue }
            $idx = $line.IndexOf('=')
            if ($idx -lt 1) { continue }
            $key = $line.Substring(0, $idx).Trim()
            $val = $line.Substring($idx + 1).Trim()
            if ($cfg.ContainsKey($key)) { $cfg[$key] = $val }
        }
    }
    # Environment variables override the file.
    foreach ($key in @('TRACCAR_URL', 'TRACCAR_DEVICE_ID')) {
        $envVal = [Environment]::GetEnvironmentVariable($key)
        if (-not [string]::IsNullOrWhiteSpace($envVal)) { $cfg[$key] = $envVal.Trim() }
    }
    return $cfg
}

function Await-WinRt {
    param($AsyncOperation, [Type]$ResultType)
    $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() |
        Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]
    $asTask  = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($AsyncOperation))
    $netTask.Wait(-1) | Out-Null
    return $netTask.Result
}

try {
    $cfg = Get-Config
    $serverUrl = $cfg['TRACCAR_URL'].TrimEnd('/')
    $deviceId  = $cfg['TRACCAR_DEVICE_ID']

    if ($serverUrl -match 'example\.com' -or $deviceId -eq 'your-device-id' -or
        [string]::IsNullOrWhiteSpace($serverUrl) -or [string]::IsNullOrWhiteSpace($deviceId)) {
        Write-Log 'Not configured: set TRACCAR_URL and TRACCAR_DEVICE_ID in traccar-client.conf or the environment.' 'ERROR'
        exit 5
    }

    # --- Windows Location -------------------------------------------------
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Devices.Geolocation.Geolocator, Windows.Devices, ContentType = WindowsRuntime]
    $null = [Windows.Devices.Geolocation.GeolocationAccessStatus, Windows.Devices, ContentType = WindowsRuntime]
    $null = [Windows.Devices.Geolocation.Geoposition, Windows.Devices, ContentType = WindowsRuntime]

    $access = Await-WinRt ([Windows.Devices.Geolocation.Geolocator]::RequestAccessAsync()) `
                          ([Windows.Devices.Geolocation.GeolocationAccessStatus])
    if ($access -ne [Windows.Devices.Geolocation.GeolocationAccessStatus]::Allowed) {
        # Distinct, actionable case: Location permission for desktop apps is off.
        Write-Log ("LOCATION_ACCESS_DENIED status=$access - enable Settings > Privacy > Location: " +
                   "'Location services' ON and 'Allow desktop apps to access your location' ON, then re-run.") 'ERROR'
        exit 2
    }

    $geolocator = New-Object Windows.Devices.Geolocation.Geolocator
    $geolocator.DesiredAccuracyInMeters = 100

    $position = Await-WinRt ($geolocator.GetGeopositionAsync()) `
                            ([Windows.Devices.Geolocation.Geoposition])
    if ($null -eq $position -or $null -eq $position.Coordinate) {
        Write-Log 'No position available from Windows Location Services.' 'ERROR'
        exit 3
    }

    $point    = $position.Coordinate.Point.Position
    $lat      = $point.Latitude
    $lon      = $point.Longitude
    $accuracy = $position.Coordinate.Accuracy   # metres, may be $null
    # Coordinate.Timestamp is a DateTimeOffset; use its own Unix conversion.
    # (Feeding .DateTime wall time to Get-Date -UFormat %s shifts the fix
    # by the local UTC offset -- verified live: deviceTime was 5h behind.)
    $epoch    = $position.Coordinate.Timestamp.ToUnixTimeSeconds()

    # --- POST to Traccar (OsmAnd format) ----------------------------------
    $query = 'id={0}&lat={1}&lon={2}&timestamp={3}' -f `
        [Uri]::EscapeDataString($deviceId), `
        $lat.ToString([Globalization.CultureInfo]::InvariantCulture), `
        $lon.ToString([Globalization.CultureInfo]::InvariantCulture), `
        $epoch
    if ($null -ne $accuracy) {
        $query += '&accuracy=' + $accuracy.ToString([Globalization.CultureInfo]::InvariantCulture)
    }
    $uri = "$serverUrl/?$query"

    try {
        $response = Invoke-WebRequest -Uri $uri -Method Post -UseBasicParsing -TimeoutSec 30
    } catch {
        $status = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 'n/a' }
        Write-Log "POST failed (HTTP $status): $($_.Exception.Message)" 'ERROR'
        exit 4
    }

    Write-Log ("Reported lat={0} lon={1} accuracy={2}m timestamp={3} -> HTTP {4}" -f `
        $lat, $lon, $accuracy, $epoch, [int]$response.StatusCode)
    if ([int]$response.StatusCode -eq 200) { exit 0 } else { exit 4 }
}
catch {
    Write-Log "Fatal: $($_.Exception.Message)" 'ERROR'
    exit 4
}
