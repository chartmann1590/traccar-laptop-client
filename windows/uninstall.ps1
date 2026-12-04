<# Removes the Traccar Client autostart task (and any legacy reporter tasks), the Desktop shortcut, and stops the GUI/tray processes. Config/log files are left in place. #>
param([string]$TaskName = 'Traccar Client')
foreach ($t in @($TaskName, 'Traccar Tray Client', 'Traccar Reporter')) {
    Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue
}
$lnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Traccar Client.lnk'
Remove-Item $lnk -Force -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'traccar-(gui|tray)\.ps1' -and $_.ProcessId -ne $PID } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Write-Host "Removed Traccar tasks and shortcut (if present) and stopped the client processes."
