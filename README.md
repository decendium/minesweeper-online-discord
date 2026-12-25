# Minesweeper Online on Discord

Discord Rich Presence for the [Minesweeper Online](https://minesweeper.online) desktop app. Shows your
live game on your profile:

    Difficulty: Expert
    12 of 99 bombs found | 2.44 3BV/s
    1:23 elapsed

It also shows your result when a game ends, and the tab you're on between games.

## Use

1. Download `MinesweeperPresence.zip` from the
   [latest release](https://github.com/decendium/minesweeper-online-discord/releases/latest) and
   extract it.
2. Double-click `start.cmd`. Close its window to stop.

Needs Windows 10 or 11 and the desktop apps for both the game and Discord. If nothing shows up,
turn on activity sharing in Discord under **User Settings > Activity Privacy**.

To run it hidden every time Windows starts, use `autostart-on.cmd`. `autostart-off.cmd` undoes it.

## If something breaks

Open an [issue](https://github.com/decendium/minesweeper-online-discord/issues) and attach `bridge.log`,
which is next to `start.cmd` (with autostart, it's in `%LOCALAPPDATA%\MinesweeperPresence`). It holds
versions, errors and what the status said, but no game links and not your Windows user name.

## Is it cheating?

It never clicks or gives hints. It only reads the timer, mine counter, difficulty, and cells you've
already opened or flagged, so it can't reveal anything about closed ones.

It's unofficial and the site hasn't reviewed it, so check the
[rules](https://minesweeper.online/help/website-rules) and use your own judgment.

## Good to know

- Stats update about every 5 seconds (Discord's limit) and pause while the game is minimized or
  covered.
- Set `showGameLink` to `true` in `config.json` for a "View game" button. That page shows your
  player name.
- Autostart runs its own copy, with its own `config.json`, from `%LOCALAPPDATA%\MinesweeperPresence`.

[MIT license](LICENSE)
