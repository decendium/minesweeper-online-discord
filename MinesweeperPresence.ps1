# Shows your live Minesweeper Online game as Discord Rich Presence.
param(
    [string]$ClientId,            # Discord application ID (overrides config.json)
    [switch]$DryRun,              # print the status instead of sending it to Discord
    [switch]$Once,                # read the game once, then exit
    [switch]$Background,          # running hidden: only write to bridge.log
    [string]$PipeName,            # for testing; default is Discord's own pipe
    [switch]$LoadOnly             # for testing; define the functions and stop
)
$ErrorActionPreference = 'Stop'
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::InvariantCulture
$version = '1.0.2'

# ---------- The log ----------

# Everything goes to bridge.log, for people to send in when something breaks. So it must
# never hold anything personal: no game links, and no Windows user name.
$logPath = Join-Path $PSScriptRoot 'bridge.log'
$logged = @{ screen = ''; file = '' }

function Add-LogLine([string]$text) {
    if ($env:USERPROFILE) { $text = $text -replace [regex]::Escape($env:USERPROFILE), '~' }
    try { Add-Content $logPath ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $text) -Encoding UTF8 } catch { }
}

function Add-LogHeader {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
    Add-LogLine "---- Minesweeper Online on Discord $version ----"
    Add-LogLine ("Windows $([Environment]::OSVersion.Version), PowerShell $($PSVersionTable.PSVersion), " +
        "$([IntPtr]::Size * 8)-bit, administrator: $(if ($admin) { 'yes' } else { 'no' })")
}

# Repeats are skipped. Live stats change every second, so for those the file gets a
# shorter text that only changes with the game.
function Write-Log([string]$text, [string]$fileText = $text, [switch]$FileOnly) {
    if (-not $FileOnly -and -not $Background -and $text -ne $logged.screen) {
        $logged.screen = $text
        Write-Host ('{0:HH:mm:ss}  {1}' -f (Get-Date), $text)
    }
    if ($fileText -eq $logged.file) { return }
    $logged.file = $fileText
    try {
        # Start over at about 100 KB, so it never grows large.
        if ((Test-Path $logPath) -and (Get-Item $logPath).Length -gt 100KB) { Remove-Item $logPath; Add-LogHeader }
    } catch { }
    Add-LogLine $fileText
}

function Format-Error($record) {
    $e = $record.Exception.GetBaseException()
    $where = if ($e.StackTrace -match 'at (PageReader\.\w+)') { $Matches[1] } else { "line $($record.InvocationInfo.ScriptLineNumber)" }
    return "$($e.Message) [$($e.GetType().Name), $where]"
}

# Anything unexpected still ends up in the log before the script stops.
trap {
    if ($LoadOnly) { break }
    Write-Log "Stopped by an error: $(Format-Error $_)"
    exit 1
}
if (-not $LoadOnly) { Add-LogHeader }

# ---------- Settings ----------

$config = @{ clientId = ''; showGameLink = $false
             largeImage = 'https://minesweeper.online/img/world-of-minesweeper.png' }
$configPath = Join-Path $PSScriptRoot 'config.json'
if (Test-Path $configPath) {
    $file = try { Get-Content $configPath -Raw | ConvertFrom-Json } catch { throw "config.json isn't valid: $($_.Exception.Message)" }
    foreach ($p in $file.PSObject.Properties) { $config[$p.Name] = $p.Value }
}
if ($ClientId) { $config.clientId = $ClientId }
if (-not $DryRun -and -not $LoadOnly -and "$($config.clientId)" -notmatch '^\d{15,22}$') {
    Write-Log 'No Discord application ID. Put it in config.json as "clientId", or run with -DryRun to preview the status without Discord.'
    exit 1
}

Add-Type -Path (Join-Path $PSScriptRoot 'Reader.cs') -ReferencedAssemblies Accessibility

# ---------- Turning the page into a status ----------

$standardBoards = @{ '9x9' = 'Beginner'; '16x16' = 'Intermediate'; '30x16' = 'Expert' }
# What to say on each tab when no board is open. First match wins; edit to taste.
$pages = [ordered]@{
    '^/(run)?$'            = 'Browsing the home page...'
    '^/new-game/ng'        = 'Starting a no guessing game...'
    '^/(new-game|start)'   = 'Starting a new game...'
    '^/pvp'                = 'Browsing multiplayer...'
    '^/ranking'            = 'Browsing the ranking...'
    '^/my-games'           = 'Browsing past games...'
    '^/best-players-(\d+)' = 'Browsing the best players of {0}...'
    '^/best-players'       = 'Browsing the best players...'
    '^/season-leaders'     = 'Browsing the season leaders...'
    '^/quests'             = 'Browsing quests...'
    '^/arena'              = 'Browsing the arena...'
    '^/equipment'          = 'Browsing equipment...'
    '^/marketplace'        = 'Browsing the marketplace...'
    '^/events'             = 'Browsing events...'
    '^/event-quests'       = 'Browsing event quests...'
    '^/championship'       = 'Browsing the championship...'
    '^/players-online'     = "Browsing who's online..."
    '^/news'               = 'Reading the news...'
    '^/statistics'         = 'Browsing statistics...'
    '^/player/'            = 'Browsing a player profile...'
    '^/chat'               = 'Hanging out in chat...'
    '^/help'               = 'Reading the help pages...'
    '^/premium'            = 'Browsing premium...'
    '^/shop'               = 'Browsing the shop...'
    '^/settings'           = 'Tweaking settings...'
}

# Remembered between reads. Times are Unix milliseconds.
$memory = @{ sessionStart = 0; url = ''; live = $false; start = 0; clock = -1; outcome = ''; final = $null }

function Get-NowMs { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }

function Format-Time([double]$seconds) {
    if ($seconds -lt 60) { return '{0:0.00}s' -f $seconds }
    $whole = [int][Math]::Floor($seconds)
    return '{0}m{1:00}s' -f [int][Math]::Floor($whole / 60), ($whole % 60)
}

function Get-Difficulty($view) {
    $size = "$($view.Width)x$($view.Height)"
    $name = $view.Level
    if (-not $name) { $name = $standardBoards[$size] }
    if (-not $name) { $name = 'Custom' }
    if (-not $standardBoards.ContainsKey($size)) { $name += " $size" }
    if ($view.NoGuessing) { $name += ' (no guessing)' }
    return $name
}

# Works out when the game clock started, so Discord's own timer ticks along with it.
function Update-GameStart($view) {
    if ($view.Seconds -le 0 -and $view.Opened -eq 0) { $memory.start = 0; return }
    $t = $view.Seconds
    $now = $view.ClockReadAt
    # While the game is minimized its digits stop updating but the real clock runs on,
    # so digits that haven't moved never pull our start time.
    $moved = $t -ne $memory.clock
    $memory.clock = $t
    if ($t -lt 0) {                                     # clock hidden in the site settings
        if (-not $memory.start) { $memory.start = $now }
        return
    }
    $elapsed = ($now - $memory.start) / 1000
    if (-not $memory.start -or $elapsed -lt $t - 0.5 -or ($moved -and $elapsed -gt $t + 1.6 -and $t -lt 999)) {
        $memory.start = [long]($now - $t * 1000 - 500)
    }
}

function Get-FinalStats($view, [long]$now) {
    # The site's own figures, e.g. "Time: 16.403 sec 3BV: 1 / 55 ... Efficiency: 50%".
    # The words change with the site's language; the numbers and "3BV" don't.
    if ($view.Result -match '(\d+\.\d{3})\b.*?3BV\D*?(\d+)(?:\s*/\s*(\d+))?') {
        $final = @{ time = [double]$Matches[1]; solved = [int]$Matches[2]; total = [int]$Matches[3]; efficiency = '' }
        if ($view.Result -match '(\d+)\s*%') { $final.efficiency = "$($Matches[1])%" }
        return $final
    }
    # Panel not up yet: use what we counted ourselves.
    $time = if ($view.Seconds -ge 0 -and $view.Seconds -lt 999) { $view.Seconds } else { ($now - $memory.start) / 1000 }
    return @{ time = [double]$time; solved = $view.Solved3BV; total = 0; efficiency = '' }
}

function ConvertTo-Activity($view, [long]$now) {
    # Other site languages put a code first: /de/quests is /quests.
    $path = ([Uri]$view.Url).AbsolutePath -replace '^/[a-z]{2}(?=/|$)'
    if (-not $path) { $path = '/' }
    $activity = [ordered]@{
        details = 'Browsing Minesweeper Online...'
    }
    # With no picture set, Discord falls back to the application's own icon.
    if ($config.largeImage) {
        $activity.assets = [ordered]@{ large_image = $config.largeImage; large_text = 'Minesweeper Online' }
    }
    $sinceOpened = @{ start = $memory.sessionStart }

    if (-not $view.HasBoard) {
        foreach ($key in $pages.Keys) {
            if ($path -match $key) { $activity.details = $pages[$key] -f $Matches[1]; break }
        }
        $activity.timestamps = $sinceOpened
        return $activity
    }

    if ($memory.url -ne $view.Url) {
        $memory.url = $view.Url; $memory.live = $false; $memory.start = 0; $memory.clock = -1
        $memory.outcome = ''; $memory.final = $null
    }
    $ended = $view.Face -eq 'win' -or $view.Face -eq 'lose'
    # An unfinished board with no results panel is being played right now. Finished games
    # and replays opened from a list (maybe someone else's) never look like that.
    if (-not $ended -and -not $view.Result) { $memory.live = $true }

    $difficulty = "Difficulty: $(Get-Difficulty $view)"
    if ($config.showGameLink) { $activity.buttons = @(@{ label = 'View game'; url = $view.Url }) }

    if (-not $memory.live) {
        $activity.details = 'Looking back at a game...'
        $activity.state = $difficulty
        $activity.timestamps = $sinceOpened
        return $activity
    }

    if ($ended) {
        $memory.outcome = $view.Face
        if (-not $memory.final -or $view.Result) { $memory.final = Get-FinalStats $view $now }
    }
    if ($memory.outcome) {
        $f = $memory.final
        $verb = if ($memory.outcome -eq 'win') { 'Won in' } else { 'Lost at' }
        $activity.details = "$difficulty | $verb $(Format-Time $f.time)"
        $stats = @()
        $stats += if ($f.total) { "$($f.solved)/$($f.total) 3BV" } else { "$($f.solved) 3BV" }
        if ($f.time -gt 0) { $stats += '{0:0.00} 3BV/s' -f ($f.solved / $f.time) }
        if ($f.efficiency) { $stats += "$($f.efficiency) efficiency" }
        $activity.state = $stats -join ' | '
        return $activity
    }

    $activity.details = $difficulty
    Update-GameStart $view
    if (-not $memory.start) {
        $activity.state = 'Ready to start'
        return $activity
    }
    $activity.timestamps = @{ start = $memory.start }
    $found = if ($view.TotalMines -and $view.Counter -ge 0) { [Math]::Max(0, $view.TotalMines - $view.Counter) } else { $view.Flags }
    $bombs = if ($view.TotalMines) { "$found of $($view.TotalMines) bombs found" } else { "$found bombs found" }
    $seconds = [Math]::Max([double]1, [double](($now - $memory.start) / 1000))
    $activity.state = '{0} | {1:0.00} 3BV/s' -f $bombs, ($view.Solved3BV / $seconds)
    return $activity
}

# ---------- Discord's local IPC pipe ----------

function Read-Exactly($pipe, [int]$count) {
    $buffer = New-Object byte[] $count
    $done = 0
    while ($done -lt $count) {
        $task = $pipe.ReadAsync($buffer, $done, $count - $done)
        if (-not $task.Wait(5000)) { throw 'no answer' }
        if ($task.Result -eq 0) { throw 'connection closed' }
        $done += $task.Result
    }
    return , $buffer
}

function Send-Frame($pipe, [int]$op, [string]$json) {
    $body = [Text.Encoding]::UTF8.GetBytes($json)
    $frame = [byte[]]([BitConverter]::GetBytes($op) + [BitConverter]::GetBytes($body.Length) + $body)
    if (-not $pipe.WriteAsync($frame, 0, $frame.Length).Wait(5000)) { throw 'not responding' }
}

function Receive-Frame($pipe) {
    while ($true) {
        $header = Read-Exactly $pipe 8
        $op = [BitConverter]::ToInt32($header, 0)
        $json = [Text.Encoding]::UTF8.GetString((Read-Exactly $pipe ([BitConverter]::ToInt32($header, 4))))
        if ($op -eq 3) { Send-Frame $pipe 4 $json; continue }   # ping -> pong
        if ($op -eq 2) { throw "refused, $(($json | ConvertFrom-Json).message)" }
        return $json | ConvertFrom-Json
    }
}

function Connect-Discord {
    $names = if ($PipeName) { @($PipeName) } else { 0..9 | ForEach-Object { "discord-ipc-$_" } }
    $open = [IO.Directory]::GetFiles('\\.\pipe\') | ForEach-Object { $_.Substring(9) }
    $name = $names | Where-Object { $open -contains $_ } | Select-Object -First 1
    if (-not $name) { throw 'not running' }
    $pipe = New-Object IO.Pipes.NamedPipeClientStream('.', $name, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pipe.Connect(2000)
        Send-Frame $pipe 0 (@{ v = 1; client_id = "$($config.clientId)" } | ConvertTo-Json -Compress)
        $null = Receive-Frame $pipe
        Write-Log "Connected to Discord ($name)" -FileOnly
        return $pipe
    } catch { $pipe.Dispose(); throw }
}

function Send-Activity($pipe, $activity, [int]$gamePid) {
    $message = @{ cmd = 'SET_ACTIVITY'; nonce = [guid]::NewGuid().ToString()
                  args = @{ pid = $gamePid; activity = $activity } }
    Send-Frame $pipe 1 ($message | ConvertTo-Json -Depth 8 -Compress)
    $reply = Receive-Frame $pipe
    if ($reply.evt -eq 'ERROR') { throw "status rejected, $($reply.data.message)" }
}

# Discord accepts 5 status changes per 20 seconds. Running stats go out every 5 seconds,
# which leaves one free so a new game, win or loss shows up straight away.
$sends = New-Object Collections.Generic.List[long]
function Test-CanSend([bool]$isEvent, [long]$now) {
    while ($sends.Count -and $now - $sends[0] -gt 20000) { $sends.RemoveAt(0) }
    if ($sends.Count -ge 5) { return $false }
    return $isEvent -or -not $sends.Count -or $now - $sends[$sends.Count - 1] -ge 5000
}

if ($LoadOnly) { return }

# ---------- Main loop ----------

$mutex = New-Object Threading.Mutex($false, 'MinesweeperPresenceBridge')
if (-not $DryRun -and -not $PipeName) {
    $mine = try { $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }
    if (-not $mine) { Write-Log 'The bridge is already running.'; exit 1 }
}

$pipe = $null; $sentKey = ''; $sentEvent = ''; $sentAt = 0; $retryAt = 0
$misses = 0; $activity = $null; $knownGame = 0; $knownStatus = ''

function Close-Pipe { if ($script:pipe) { $script:pipe.Dispose(); $script:pipe = $null } }

Write-Host 'Minesweeper Online -> Discord. Press Ctrl+C to stop.'
try {
    while ($true) {
        $now = Get-NowMs
        $running = @(Get-Process minesweeper-online-app -ErrorAction SilentlyContinue)
        $game = $running | Where-Object { [PageReader]::HasPage($_.Id) } | Select-Object -First 1

        $view = $null
        if ($game) {
            if ($game.Id -ne $knownGame) {
                $knownGame = $game.Id
                # Windows hides the file of a program that runs with more rights than we have.
                $gameVersion = try { (Get-Item $game.Path).VersionInfo.FileVersion } catch { 'unknown, is it running as administrator?' }
                Write-Log "Found Minesweeper Online (version $gameVersion)" -FileOnly
            }
            if (-not $memory.sessionStart) { $memory.sessionStart = $now }
            try {
                $view = [PageReader]::Read($game.Id)
                $now = Get-NowMs
                if ($view) { $activity = ConvertTo-Activity $view $now }
            } catch {
                # One odd page must not stop the bridge.
                $view = $null
                Write-Log "Couldn't read the page: $(Format-Error $_)"
            }
            if ([PageReader]::Status -ne $knownStatus) {
                $knownStatus = [PageReader]::Status
                Write-Log "Reading the game: $(if ($knownStatus) { $knownStatus } else { 'OK' })" -FileOnly
            }
        }
        if ($view) {
            $misses = 0
        } elseif (++$misses -ge 8) {
            # Pages are briefly unreadable while loading, so only give up after a while.
            $activity = $null
            $memory.sessionStart = 0
        }

        $text = if ($activity) { (@($activity.details, $activity.state) | Where-Object { $_ }) -join '  /  ' }
                elseif ($misses -lt 8) { '' }
                elseif ($game) { "Minesweeper Online is open, but its page can't be read yet. Click its window so nothing covers it. ($([PageReader]::Status))" }
                elseif ($running) { 'Minesweeper Online is running, but it has no window to read.' }
                else { 'Waiting for Minesweeper Online' }

        $logText = if ($activity) { $activity.details } else { $text }

        if ($DryRun) {
            if ($text) { Write-Log $text $logText }
        } elseif (-not $activity) {
            Close-Pipe                                  # closing the pipe clears the status
            if ($text) { Write-Log $text }
        } elseif ($now -ge $retryAt) {
            try {
                if (-not $pipe) { $pipe = Connect-Discord; $sentKey = ''; $sentEvent = ''; $sentAt = 0 }
                $key = $activity | ConvertTo-Json -Depth 8 -Compress
                $event = "$($activity.details)|$($activity.timestamps.start)"
                # Repeat an unchanged status now and then, to notice if Discord restarted.
                $due = $key -ne $sentKey -or $now - $sentAt -gt 60000
                if ($due -and (Test-CanSend ($event -ne $sentEvent) $now)) {
                    Send-Activity $pipe $activity $game.Id
                    $sentKey = $key; $sentEvent = $event; $sentAt = $now
                    $sends.Add($now)
                    Write-Log $text $logText
                }
            } catch {
                Close-Pipe
                $retryAt = $now + 5000
                Write-Log "Discord: $(Format-Error $_). Retrying."
            }
        }

        if ($Once -and ($view -or $misses -ge 8)) { break }
        Start-Sleep -Milliseconds 1000
    }
} finally { Close-Pipe }
