# ATS Status Light

A small USB light that shows your Microsoft Teams status at your desk: green when you're
available, yellow when away, red when busy, orange for do not disturb, and off when you're offline.

It's an [Adafruit Neo Trinkey](https://www.adafruit.com/product/4870) (a USB key with four RGB
LEDs, about $7) running [CircuitPython](https://circuitpython.org/board/neopixel_trinkey_m0/), plus
a small Windows tray app written in PowerShell. Each light carries its own installer.

## If you were given a light

1. Plug it in. A slow, dim rainbow means it's waiting for the app on this PC.
2. Open the **CIRCUITPY** drive that appears and double-click **Install ATS Status Light.cmd**.
3. A console flashes for a moment, then the install window opens. Pick the options and click
   **Install**. The light switches to your Teams status.

A little robot appears by the clock. Right-click it to pick a program (Teams status, Claude status or
Off) or a brightness. The app starts when you sign in to Windows.

To remove it: right-click the robot and choose Exit, delete **ATS Status Light** from your Startup
folder (Win+R, `shell:startup`), and delete `%USERPROFILE%\ATS Status Light`.

## Programs

| Program | Colors |
| --- | --- |
| Teams status | Available green, Away/Be right back yellow, Busy red, Do not disturb orange, Offline or Teams closed off |
| Claude status | Waiting on you orange, unread reply blue, working green, nothing running off |
| Off | Always off |

**Teams status** reads the availability the new Teams app writes to its own log files under
`%LOCALAPPDATA%\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\Logs`. That log format
isn't documented, so a Teams update could break it; the planned fix is Microsoft Graph's presence API.

**Claude status** covers all your [Claude Code](https://claude.com/claude-code) sessions. Orange
beats blue, and blue beats green. It relies on hooks in `~/.claude/settings.json` (the installer adds
them only when you tick **Show my Claude Code status too**, and backs that file up first; the box
starts ticked only if the hooks are already there) that run `claude-hook.ps1`, which writes one status
file per session to `claude-sessions\`. Blue clears once you've seen the reply in the Claude desktop
app; this reads the app's own session records (`lastFocusedAt`), an internal format, so for
terminal sessions or if that format changes, blue fades after 10 minutes instead.

## What it does and doesn't do

- Runs as the signed-in user, with no admin rights and no drivers. It installs to
  `%USERPROFILE%\ATS Status Light` and adds one Startup shortcut.
- Makes no network connections. It reads only the local status values described above.
- The board shows Windows only a USB serial port and a small drive. `board\boot.py` turns off the
  keyboard, mouse and MIDI interfaces CircuitPython enables by default, so it can't type or click.
- If PowerShell blocks local scripts on a PC, the install window says so, and clicking Install runs
  the app's scripts with a RemoteSigned setting for those processes only. A Group Policy setting is
  left alone: if it stops the installer from starting, a message box says to ask IT.

## Preparing lights to give away

You need Windows, this repo, and the CircuitPython firmware for the Neo Trinkey in `firmware\`
(see [firmware/README.md](firmware/README.md)).

Plug in ONE Neo Trinkey and run:

```powershell
powershell -NoProfile -File .\Setup-NewTrinkey.ps1
```

In about 30 seconds it:

1. refuses any board that isn't a Neo Trinkey,
2. installs CircuitPython if needed (new boards ship with a demo program),
3. turns off touch switching (`touch = off` in `ats-status-light.txt` on the board), so nobody has a
   reason to press the plugged-in board,
4. copies the board program and the installer on (`Copy-ToTrinkey.ps1`), hiding everything on the
   drive except `Install ATS Status Light.cmd`,
5. resets the board and checks the keyboard, mouse and MIDI interfaces are gone.

It pauses the app on this PC while it works. `-KeepTouch` leaves touch switching on (the gold pads
then switch programs); `-Reflash` reinstalls CircuitPython on a board that already has it.

After changing anything in the repo, run `Copy-ToTrinkey.ps1` with a light plugged in to refresh the
installer it carries. Writing to the drive restarts the board's program for a moment. The drive holds
about 60 KB, so the app zip carries only what a PC runs (`ATSStatusLight.ps1`, `claude-hook.ps1`,
`programs\`, `LICENSE`); the board tools stay in the repo.

To test the installer without the drive, run
`installer\Install-ATSStatusLight.ps1 -NoWindow -Destination <folder> -ClaudeHooks no -NoShortcut -NoStart`
next to a copy of the zip.

## Repo layout

| Path | What it is |
| --- | --- |
| `ATSStatusLight.ps1` | The tray app: owns the serial port, runs the selected program, menu, brightness |
| `programs\` | One file per program (Teams, Claude, Off) |
| `claude-hook.ps1` | Claude Code hook that records each session's state |
| `board\code.py`, `board\boot.py` | The board program and its USB setup |
| `installer\` | What goes on the drive: `Install ATS Status Light.cmd`, the install window script, its README, and `ats-logo.png` (the ATS logo as a 3 KB, 16-color PNG) |
| `Setup-NewTrinkey.ps1` | Prepares a new board |
| `Copy-ToTrinkey.ps1` | Puts the current installer on a connected board |
| `firmware\` | Where the CircuitPython `.uf2` goes (not committed) |

## Adding a program

Put a new `.ps1` file in `programs\`, then restart the app (Exit, then double-click the Startup
shortcut). The file needs:

```powershell
param($LightRoot)            # the app's folder
$Name = 'My program'         # menu name
$Order = 3                   # menu position
$FlashColor = '00FFFF'       # blink color when picked
function Get-Light { @{ Color = 'rrggbb'; Label = 'what the color means' } }
Export-ModuleMember -Function Get-Light
```

`Get-Light` runs about once a second, so keep it quick.

## How the board and app talk

The app sends one command per line over USB serial: `SET rrggbb` sets the four LEDs and
`FLASH rrggbb` blinks a color twice. The app applies brightness before sending, so the board shows
colors exactly. The board sends `READY` when its program starts (the app resends the color) and
`TOUCH` when a pad is touched, unless touch switching is off. With no message for 90 seconds, the
board turns its LEDs off. This board's CircuitPython build can't read `settings.toml`, which is why
the touch setting lives in `ats-status-light.txt`.

If the board's program stops (after an error, or left at its `>>>` prompt), the app restarts it:
once each time it connects, and whenever the board reports it stopped or echoes commands back.

## Troubleshooting

- **"Power surge" warning from Windows:** the bare board most likely shorted or got a static shock
  while being pressed or seated at an angle. Unplug it, click Reset on the warning or use another
  port, and plug it in straight and all the way. A case or a short USB extension cable helps.
- **Rainbow keeps going after installing:** the board has power but no data connection. It isn't
  fully seated, or the port only supplies power (some monitor and keyboard ports).
- **Light stays off on Teams status:** check the new Teams app is running and signed in. Hover over
  the robot to see what the app sees.
- **Activity log:** `ATSStatusLight.log` in `%USERPROFILE%\ATS Status Light`.

## License

MIT; see [LICENSE](LICENSE). CircuitPython, which runs on the board, is a separate open-source
project under its own MIT license.
