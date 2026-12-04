<# Removes the "Traccar Reporter" Scheduled Task. Config/log files are left in place. #>
param([string]$TaskName = 'Traccar Reporter')
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
Write-Host "Removed Scheduled Task '$TaskName' (if present)."
