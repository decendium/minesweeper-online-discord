# Minesweeper Online on Discord

Shows your live game from the [Minesweeper Online](https://minesweeper.online) **desktop app** on
your Discord profile:

    Minesweeper Online                      Minesweeper Online
    Difficulty: Expert                      Browsing quests...
    12 of 99 bombs found | 2.44 3BV/s       12:40 elapsed
    1:23 elapsed

When a game ends it shows the result, e.g. `Difficulty: Expert | Won in 1m23s` and
`125 3BV | 1.50 3BV/s | 82% efficiency`.

Unofficial fan project. Not made or endorsed by Minesweeper Online or Discord.

## Use

1. Download `MinesweeperPresence.zip` from the [latest release](https://github.com/decendium/minesweeper-online-discord/releases/latest) and extract it
   anywhere.
2. Double-click `start.cmd` and leave its window open. Close it to stop.

There is nothing to install: it uses the PowerShell that comes with Windows 10 and 11. Start and
quit the game or Discord in any order. Windows may warn you about a downloaded script; the whole
program is two short text files, so you can read it before you run it.

Nothing on your profile? In Discord, turn on sharing your activity under
**User Settings > Activity Privacy**.

### Start with Windows (optional)

- `autostart-on.cmd` copies the program to `%LOCALAPPDATA%\MinesweeperPresence`, runs it with no
  window, and adds a small starter file to your Startup folder so it does that at every sign-in.
- `autostart-off.cmd` stops it and removes that file.

That copy has its own `config.json`, and a `bridge.log` that shows what it is doing.

## What it reads, and is it fair?

- It reads the game's page through the Windows accessibility interface, the one screen readers use:
  the timer, mine counter, difficulty, and the cells that are **already open or flagged**.
- It never clicks, never changes the game and never gives hints.
- Live 3BV/s comes only from opened cells and the clock, so it can't reveal anything about closed
  ones.
- It sends the status to the Discord app on your own PC and nowhere else.

The [site's rules](https://minesweeper.online/help/website-rules) forbid programs that click for
you or help solve the board. This does neither, but the site hasn't reviewed it, so use your own
judgment.

## Settings (`config.json`)

- `showGameLink`: `true` adds a "View game" button. The game page shows your player name.
- `largeImage`: address of the picture next to the status. It's set to the game's own logo.
- `clientId`: the Discord application the status appears under. It isn't secret, and the one here
  works as it is. For your own name or picture, make an application at
  <https://discord.com/developers/applications> and use its Application ID.

The wording for each tab is the `$pages` list in `MinesweeperPresence.ps1`.

## Good to know

- Desktop app only. It doesn't see the game in a normal browser.
- The timer ticks every second. The rest changes about every 5 seconds, because Discord accepts
  only 5 updates per 20 seconds. New games and results go out straight away.
- "Bombs found" counts your flags, right or wrong.
- Live 3BV/s can run slightly high until you clear an opening next to an opened number. Final
  figures are the site's own.
- While the game is minimized or fully covered, the page stops updating, so the text pauses.
- If a site update renames things, `Reader.cs` is the place to fix it.
