# Installs the bridge for this Windows user and starts it, hidden, at every sign-in.
# autostart-on.cmd runs this; autostart-off.cmd runs it with -Remove.
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
$target = Join-Path $env:LOCALAPPDATA 'MinesweeperPresence'
$startup = [Environment]::GetFolderPath('Startup')
$starter = Join-Path $startup 'Minesweeper Presence.vbs'

function Get-Installed {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains("$target\MinesweeperPresence.ps1") }
}
Get-Installed | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

Get-ChildItem $startup -Filter 'Minesweeper Presence.*' | Remove-Item

if ($Remove) {
    Write-Host 'Off. It has stopped and will no longer start with Windows.'
    Write-Host "You can delete its folder: $target"
    return
}

if ($PSScriptRoot -ne $target) {
    New-Item -ItemType Directory -Force $target | Out-Null
    foreach ($f in 'MinesweeperPresence.ps1', 'Reader.cs', 'config.json', 'start.cmd',
                   'install.ps1', 'autostart-on.cmd', 'autostart-off.cmd', 'README.md') {
        Copy-Item (Join-Path $PSScriptRoot $f) $target -Force
    }
}

# Windows runs this file at sign-in. Windows Script Host can start PowerShell without a
# window flashing up, and it fills in %LOCALAPPDATA% itself.
Set-Content $starter -Encoding Ascii @'
' Shows your Minesweeper Online game on Discord. Added by autostart-on.cmd; autostart-off.cmd removes it.
CreateObject("WScript.Shell").Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""%LOCALAPPDATA%\MinesweeperPresence\MinesweeperPresence.ps1"" -Background", 0, False
'@

# Start it now, the same way Windows will.
explorer.exe $starter
Start-Sleep -Seconds 4
Write-Host "On. It starts with Windows, with no window, from $target"
if (Get-Installed) { Write-Host "It's running now." }
else { Write-Host 'Another copy is open right now. Close that window, then run this again.' }
