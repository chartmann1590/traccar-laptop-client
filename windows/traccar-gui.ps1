<#
.SYNOPSIS
  Traccar Client for Windows -- a real GUI application (no official
  desktop client exists).

.DESCRIPTION
  A Windows Forms application that IS the reporter: it runs the
  Geolocation -> OsmAnd POST loop itself on a timer, and shows a window
  with the server URL, device ID and reporting interval (all editable
  and saved to traccar-client.conf), a Start/Pause tracking toggle, and
  live status: running state, last successful post time, last
  coordinates/accuracy and last error.

  A notification-area icon reflects the running status; double-clicking
  it (or Open in its menu) shows the window, and its menu offers
  Open / Pause / Quit. Closing the window minimizes to the tray --
  Quit from the tray menu is the real exit.

  Auto-start: install.ps1 registers a logon Scheduled Task that launches
  this app with -Minimized (straight to the tray, tracking ON).

  Settings live in traccar-client.conf next to this script, the same
  KEY=VALUE file the one-shot reporter uses:
      TRACCAR_URL, TRACCAR_DEVICE_ID, TRACCAR_INTERVAL_SECONDS

  Start it:
      powershell -STA -NoProfile -ExecutionPolicy Bypass -File traccar-gui.ps1 [-Minimized]

.NOTES
  Requires: Windows 10/11, PowerShell 5.1+, Location services ON and
  "Allow desktop apps to access your location" ON.
  No [CmdletBinding()] on purpose: on PowerShell 5.1 an advanced
  script's param defaults cannot use $PSScriptRoot when run via -File
  from Task Scheduler (verified live: exit code 1 before any code runs).
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'traccar-client.conf'),
    [string]$LogPath    = (Join-Path $PSScriptRoot 'traccar-client.log'),
    [switch]$Minimized,
    [switch]$Show
)
$ErrorActionPreference = 'Stop'
try { Add-Content -LiteralPath $LogPath -Value ('{0} [INFO] GUI process starting (pid {1}, session {2}, minimized={3})' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $PID, [System.Diagnostics.Process]::GetCurrentProcess().SessionId, [bool]$Minimized) -Encoding UTF8 } catch { }

# Single instance: exactly one reporter on the machine.
$script:Mutex = New-Object System.Threading.Mutex($false, 'TraccarGuiClient-SingleInstance')
if (-not $script:Mutex.WaitOne(0, $false)) { exit 0 }

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch { }
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + [Environment]::NewLine)
        if ($script:LogBox.Lines.Count -gt 200) {
            $keep = $script:LogBox.Lines | Select-Object -Last 100
            $script:LogBox.Lines = $keep
        }
    }
}

function Read-Config {
    $cfg = @{ TRACCAR_URL = 'https://traccar.example.com'; TRACCAR_DEVICE_ID = 'your-device-id'; TRACCAR_INTERVAL_SECONDS = '300'; TRACCAR_START_MINIMIZED = '1' }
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
    foreach ($key in @('TRACCAR_URL', 'TRACCAR_DEVICE_ID', 'TRACCAR_INTERVAL_SECONDS', 'TRACCAR_START_MINIMIZED')) {
        $envVal = [Environment]::GetEnvironmentVariable($key)
        if (-not [string]::IsNullOrWhiteSpace($envVal)) { $cfg[$key] = $envVal.Trim() }
    }
    return $cfg
}

function Save-Config {
    param([string]$Url, [string]$DeviceId, [int]$IntervalSeconds)
    @(
        "TRACCAR_URL=$($Url.TrimEnd('/'))"
        "TRACCAR_DEVICE_ID=$DeviceId"
        "TRACCAR_INTERVAL_SECONDS=$IntervalSeconds"
        "TRACCAR_START_MINIMIZED=1"
    ) | Set-Content -LiteralPath $ConfigPath -Encoding ASCII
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

$script:Cfg = Read-Config
$script:Tracking = $true
$script:Busy = $false
$script:ReallyExit = $false
$script:LastSuccess = $null

function Invoke-ReportOnce {
    $serverUrl = $script:Cfg['TRACCAR_URL'].TrimEnd('/'); $deviceId = $script:Cfg['TRACCAR_DEVICE_ID']
    if ($serverUrl -match 'example\.com' -or $deviceId -eq 'your-device-id' -or
        [string]::IsNullOrWhiteSpace($serverUrl) -or [string]::IsNullOrWhiteSpace($deviceId)) {
        return @{ Ok=$false; Message='Not configured: set the server URL and device ID, then Save.' }
    }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime -ErrorAction SilentlyContinue
        $null = [Windows.Devices.Geolocation.Geolocator, Windows.Devices, ContentType = WindowsRuntime]
        $null = [Windows.Devices.Geolocation.GeolocationAccessStatus, Windows.Devices, ContentType = WindowsRuntime]
        $null = [Windows.Devices.Geolocation.Geoposition, Windows.Devices, ContentType = WindowsRuntime]
        $access = Await-WinRt ([Windows.Devices.Geolocation.Geolocator]::RequestAccessAsync()) ([Windows.Devices.Geolocation.GeolocationAccessStatus])
        if ($access -ne [Windows.Devices.Geolocation.GeolocationAccessStatus]::Allowed) {
            return @{ Ok=$false; Message="Location access denied ($access) -- enable Settings > Privacy > Location for desktop apps" }
        }
        $geolocator = New-Object Windows.Devices.Geolocation.Geolocator
        $geolocator.DesiredAccuracyInMeters = 100
        $position = Await-WinRt ($geolocator.GetGeopositionAsync()) ([Windows.Devices.Geolocation.Geoposition])
        if ($null -eq $position -or $null -eq $position.Coordinate) {
            return @{ Ok=$false; Message='No position available from Windows Location Services' }
        }
        $point = $position.Coordinate.Point.Position
        $lat = $point.Latitude; $lon = $point.Longitude; $accuracy = $position.Coordinate.Accuracy
        # Coordinate.Timestamp is a DateTimeOffset; use its own Unix conversion
        # (feeding .DateTime wall time to Get-Date -UFormat %s shifts the fix
        # by the local UTC offset -- verified live).
        $epoch = $position.Coordinate.Timestamp.ToUnixTimeSeconds()
        $query = 'id={0}&lat={1}&lon={2}&timestamp={3}' -f [Uri]::EscapeDataString($deviceId),
            $lat.ToString([Globalization.CultureInfo]::InvariantCulture),
            $lon.ToString([Globalization.CultureInfo]::InvariantCulture), $epoch
        if ($null -ne $accuracy) { $query += '&accuracy=' + $accuracy.ToString([Globalization.CultureInfo]::InvariantCulture) }
        $response = Invoke-WebRequest -Uri "$serverUrl/?$query" -Method Post -UseBasicParsing -TimeoutSec 30
        if ([int]$response.StatusCode -eq 200) {
            return @{ Ok=$true; Message='OK'; Lat=$lat; Lon=$lon; Accuracy=$accuracy; Time=(Get-Date) }
        }
        return @{ Ok=$false; Message="Server returned HTTP $($response.StatusCode)" }
    } catch {
        return @{ Ok=$false; Message=$_.Exception.Message }
    }
}

# --- GUI -----------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Traccar Client'
$form.Size = New-Object System.Drawing.Size(560, 520)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

function New-Label([string]$Text, [int]$X, [int]$Y, [int]$W = 130) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text; $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, 22); $l.TextAlign = 'MiddleLeft'
    $form.Controls.Add($l); return $l
}
function New-TextBox([string]$Value, [int]$X, [int]$Y, [int]$W = 380) {
    $t = New-Object System.Windows.Forms.TextBox
    $t.Text = $Value; $t.Location = New-Object System.Drawing.Point($X, $Y)
    $t.Size = New-Object System.Drawing.Size($W, 22)
    $form.Controls.Add($t); return $t
}

[void](New-Label 'Server URL:' 16 16)
$txtUrl = New-TextBox $script:Cfg['TRACCAR_URL'] 150 16
[void](New-Label 'Device ID:' 16 48)
$txtId = New-TextBox $script:Cfg['TRACCAR_DEVICE_ID'] 150 48
[void](New-Label 'Interval (seconds):' 16 80)
$numInterval = New-Object System.Windows.Forms.NumericUpDown
$numInterval.Minimum = 30; $numInterval.Maximum = 3600; $numInterval.Increment = 30
$iv = 300; [void][int]::TryParse($script:Cfg['TRACCAR_INTERVAL_SECONDS'], [ref]$iv)
if ($iv -lt 30) { $iv = 30 }; if ($iv -gt 3600) { $iv = 3600 }
$numInterval.Value = $iv
$numInterval.Location = New-Object System.Drawing.Point(150, 80)
$numInterval.Size = New-Object System.Drawing.Size(120, 22)
$form.Controls.Add($numInterval)

$btnSave = New-Object System.Windows.Forms.Button
$btnSave.Text = 'Save'; $btnSave.Location = New-Object System.Drawing.Point(290, 78)
$btnSave.Size = New-Object System.Drawing.Size(110, 26); $form.Controls.Add($btnSave)
$btnToggle = New-Object System.Windows.Forms.Button
$btnToggle.Text = 'Pause tracking'; $btnToggle.Location = New-Object System.Drawing.Point(416, 78)
$btnToggle.Size = New-Object System.Drawing.Size(110, 26); $form.Controls.Add($btnToggle)
$btnNow = New-Object System.Windows.Forms.Button
$btnNow.Text = 'Report now'; $btnNow.Location = New-Object System.Drawing.Point(416, 110)
$btnNow.Size = New-Object System.Drawing.Size(110, 26); $form.Controls.Add($btnNow)

[void](New-Label 'Status:' 16 116 60)
$lblState = New-Label '' 80 116 330
$lblState.Font = New-Object System.Drawing.Font($lblState.Font, [System.Drawing.FontStyle]::Bold)
[void](New-Label 'Last post:' 16 144)
$lblLastPost = New-Label 'never' 150 144 380
[void](New-Label 'Last fix:' 16 172)
$lblLastFix = New-Label '-' 150 172 380
[void](New-Label 'Last error:' 16 200)
$lblLastError = New-Label '-' 150 200 380

[void](New-Label 'Log:' 16 230)
$script:LogBox = New-Object System.Windows.Forms.TextBox
$script:LogBox.Multiline = $true; $script:LogBox.ReadOnly = $true
$script:LogBox.ScrollBars = 'Vertical'
$script:LogBox.Location = New-Object System.Drawing.Point(16, 254)
$script:LogBox.Size = New-Object System.Drawing.Size(510, 210)
$form.Controls.Add($script:LogBox)

# --- Tray icon -------------------------------------------------------------
$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Information
$notify.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem; $miOpen.Text = 'Open'
$miPause = New-Object System.Windows.Forms.ToolStripMenuItem; $miPause.Text = 'Pause'
$miQuit = New-Object System.Windows.Forms.ToolStripMenuItem; $miQuit.Text = 'Quit'
[void]$menu.Items.Add($miOpen); [void]$menu.Items.Add($miPause)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miQuit)
$notify.ContextMenuStrip = $menu

function Show-MainWindow {
    $form.Show(); $form.WindowState = 'Normal'; $form.ShowInTaskbar = $true; $form.Activate()
}
function Hide-ToTray {
    $form.Hide(); $form.ShowInTaskbar = $false
}
function Update-Ui {
    $state = if ($script:Tracking) { 'Running (tracking ON)' } else { 'Paused (tracking OFF)' }
    $lblState.Text = $state
    $btnToggle.Text = if ($script:Tracking) { 'Pause tracking' } else { 'Resume tracking' }
    $miPause.Text = if ($script:Tracking) { 'Pause' } else { 'Resume' }
    $last = if ($script:LastSuccess) { $script:LastSuccess.ToString('yyyy-MM-dd HH:mm:ss') } else { 'never' }
    $tip = "Traccar Client - $state - last post: $last"
    if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
    $notify.Text = $tip
}
function Do-Report {
    if (-not $script:Tracking -or $script:Busy) { return }
    $script:Busy = $true
    try {
        $r = Invoke-ReportOnce
        if ($r.Ok) {
            $script:LastSuccess = $r.Time
            $lblLastPost.Text = $r.Time.ToString('yyyy-MM-dd HH:mm:ss')
            $lblLastFix.Text = ('lat {0}, lon {1}, accuracy {2} m' -f $r.Lat, $r.Lon, $r.Accuracy)
            $lblLastError.Text = '-'
            Write-Log ("Reported lat={0} lon={1} accuracy={2}m -> HTTP 200" -f $r.Lat, $r.Lon, $r.Accuracy)
        } else {
            $lblLastError.Text = $r.Message
            Write-Log "Report failed: $($r.Message)" 'ERROR'
        }
    } finally { $script:Busy = $false; Update-Ui }
}
function Set-Tracking([bool]$On) {
    $script:Tracking = $On
    Write-Log ("Tracking " + $(if ($On) { 'resumed' } else { 'paused' }))
    Update-Ui
    if ($On) { Do-Report }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $iv * 1000
$timer.Add_Tick({ Do-Report })

$btnSave.Add_Click({
    $newIv = [int]$numInterval.Value
    Save-Config -Url $txtUrl.Text.Trim() -DeviceId $txtId.Text.Trim() -IntervalSeconds $newIv
    $script:Cfg = Read-Config
    $timer.Interval = $newIv * 1000
    Write-Log "Settings saved (interval ${newIv}s)"
    Update-Ui
})
$btnToggle.Add_Click({ Set-Tracking (-not $script:Tracking) })
$btnNow.Add_Click({ $was = $script:Tracking; $script:Tracking = $true; Do-Report; $script:Tracking = $was; Update-Ui })
$miOpen.Add_Click({ Show-MainWindow })
$notify.Add_DoubleClick({ Show-MainWindow })
$notify.Add_Click({ Show-MainWindow })
$miPause.Add_Click({ Set-Tracking (-not $script:Tracking) })
$miQuit.Add_Click({ $script:ReallyExit = $true; $form.Close() })
$form.Add_FormClosing({
    param($sender, $e)
    if (-not $script:ReallyExit) { $e.Cancel = $true; Hide-ToTray }
})
# Start minimized to the tray by default: the -Minimized launch argument
# (used by the autostart entry) or the persisted TRACCAR_START_MINIMIZED
# setting (default 1). The window appears only when the user opens it
# from the tray icon -- or when launched explicitly with -Show (the
# Desktop shortcut does this).
$script:StartMinimized = (-not $Show) -and ($Minimized -or ($script:Cfg['TRACCAR_START_MINIMIZED'] -ne '0'))
$form.Add_Shown({
    if ($script:StartMinimized) { Hide-ToTray }
})

Write-Log "GUI started (interval ${iv}s, tracking ON, startMinimized=$($script:StartMinimized))"
Update-Ui
$timer.Start()
Do-Report
[System.Windows.Forms.Application]::Run($form)
$timer.Stop(); $notify.Dispose()
Write-Log 'GUI exited'
