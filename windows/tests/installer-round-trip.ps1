<#
.SYNOPSIS
  Runs the downloadable installer silently with Remote access, checks what it set up, runs it again as an update, then
  uninstalls and checks nothing is left. Changes this PC: run it on the CI runner (elevated) or a test machine.

.PARAMETER Setup
  The Passthrough-<version>-Setup.exe windows/installer/Passthrough.iss made.
#>
param([Parameter(Mandatory)] [string]$Setup)
$ErrorActionPreference = 'Stop'
$failures = [System.Collections.Generic.List[string]]::new()
function Check([bool]$ok, [string]$what) { if ($ok) { Write-Host "ok   $what" } else { Write-Host "FAIL $what"; $failures.Add($what) } }

$appFolder = Join-Path $env:LOCALAPPDATA 'Programs\Passthrough'
$launcher = Join-Path $env:ProgramFiles 'Passthrough\Passthrough.Service.exe'
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{021323D1-3047-4985-B73D-5929D45A693F}_is1'
$userShortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Passthrough.lnk'
$commonShortcut = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'Passthrough.lnk'
$logs = Join-Path $env:RUNNER_TEMP 'installer-logs'
New-Item -ItemType Directory -Force $logs | Out-Null

function Run-Setup([string]$name, [string[]]$extra) {
    $log = Join-Path $logs "$name.log"
    $process = Start-Process -FilePath $Setup -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$log`"") + $extra) -Wait -PassThru
    if ($process.ExitCode -ne 0) { Get-Content $log -ErrorAction SilentlyContinue | Select-Object -Last 40 | ForEach-Object { Write-Host "     $_" } }
    return $process.ExitCode
}

# 1. A first install, with Remote access and Start at login.
Check ((Run-Setup 'install' @('/TASKS="remoteaccess,startatlogin"')) -eq 0) 'install exits 0'
Check (Test-Path (Join-Path $appFolder 'app\Passthrough.exe')) 'the app is in %LOCALAPPDATA%\Programs\Passthrough\app'
Check (Test-Path (Join-Path $appFolder 'app\files.json')) 'with its files.json'
Check ((Get-Service PassthroughService -ErrorAction SilentlyContinue).Status -eq 'Running') 'Remote access: the service runs'
Check ((Get-ItemProperty 'HKLM:\SOFTWARE\Passthrough' -ErrorAction SilentlyContinue).Enabled -eq 1) 'Remote access: Enabled=1'
Check ((Get-ItemProperty $runKey -Name Passthrough -ErrorAction SilentlyContinue).Passthrough -eq "`"$launcher`" --launch") 'Start at login runs the installed copy'
Check (Test-Path $commonShortcut) 'Remote access''s Start menu entry'
Check (-not (Test-Path $userShortcut)) 'no second Start menu entry for this account'
Check (Test-Path $uninstallKey) 'listed in Installed apps'
$build = (Get-ItemProperty 'HKLM:\SOFTWARE\Passthrough' -ErrorAction SilentlyContinue).Build

# 2. The same installer again: an update, which updates the service from the new copy.
Check ((Run-Setup 'update' @()) -eq 0) 'install over it exits 0'
Check ((Get-Content (Join-Path $logs 'update.log') -Raw) -match 'Remote access updated') 'the service was updated'
Check ((Get-Service PassthroughService -ErrorAction SilentlyContinue).Status -eq 'Running') 'the service runs after the update'
Check ((Get-ItemProperty 'HKLM:\SOFTWARE\Passthrough' -ErrorAction SilentlyContinue).Build -eq $build) "the same build ($build)"

# 3. Uninstall. Inno's uninstaller hands over to a copy of itself, so wait for what it removes.
$uninstaller = (Get-ItemProperty $uninstallKey).UninstallString.Trim('"')
Start-Process -FilePath $uninstaller -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$(Join-Path $logs 'uninstall.log')`"") -Wait
$deadline = (Get-Date).AddMinutes(3)
while ((Test-Path $uninstallKey) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
Check (-not (Test-Path $uninstallKey)) 'no longer listed in Installed apps'
Check (-not (Test-Path (Join-Path $appFolder 'app'))) 'the app folder is gone'
Check ($null -eq (Get-Service PassthroughService -ErrorAction SilentlyContinue)) 'no service'
Check (-not (Test-Path 'HKLM:\SOFTWARE\Passthrough')) 'no Remote access key'
# The service's exe ran --remove and can't delete itself: what is left of Program Files\Passthrough goes at the next
# restart (as in install-round-trip.ps1).
$program = Split-Path $launcher
Check (-not (Test-Path $program) -or @(Get-ChildItem $program -Recurse -File).Count -le 1) 'Program Files folder gone or queued'
Check ($null -eq (Get-ItemProperty $runKey -Name Passthrough -ErrorAction SilentlyContinue)) 'no Start at login entry'
Check (-not (Test-Path $userShortcut) -and -not (Test-Path $commonShortcut)) 'no Start menu entry'

if ($failures.Count -gt 0) {
    Get-ChildItem $logs | ForEach-Object { Write-Host "--- $($_.Name)"; Get-Content $_.FullName | Select-Object -Last 60 | ForEach-Object { Write-Host "     $_" } }
    Write-Host "$($failures.Count) check(s) failed: $($failures -join '; ')"
    exit 1
}
Write-Host 'The installer installs, updates and uninstalls cleanly.'
