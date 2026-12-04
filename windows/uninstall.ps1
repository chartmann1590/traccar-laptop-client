<# Removes the Traccar tray client task (and any legacy reporter task) and stops the tray process. Config/log files are left in place. #>
param([string]$TaskName = 'Traccar Tray Client')
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName 'Traccar Reporter' -Confirm:$false -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'traccar-tray\.ps1' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Write-Host "Removed Scheduled Task '$TaskName' (if present) and stopped the tray process."
