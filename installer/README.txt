ATS Status Light installer
======================

This Neo Trinkey carries its own PC app. A slow, dim rainbow on the Trinkey means no
ATS Status Light app has talked to it since it was plugged in, usually because this PC doesn't have
it yet. (Windows doesn't let a USB drive start an installer by itself.)

To set it up on another Windows PC:

  1. Plug in the Trinkey. A drive called CIRCUITPY appears.
  2. Open it and double-click "Install ATS Status Light.cmd".
  3. Answer the questions in the window, then press a key to close it.

The installer copies the app to %USERPROFILE%\ATS Status Light, adds a shortcut so it starts
when you sign in to Windows, and starts it. Look for the little robot by the clock and
right-click it to pick a program (Teams status, Claude status, Off) or the brightness.

It asks before adding the Claude status hooks to your Claude Code settings
(%USERPROFILE%\.claude\settings.json), and saves a backup of that file first.

Running the installer again updates the app and keeps your saved choices.
To remove it: right-click the robot and choose Exit, delete the ATS Status Light shortcut from
your Startup folder (Win+R, shell:startup), delete %USERPROFILE%\ATS Status Light, and remove
the ATS Status Light hooks from your Claude settings (or restore the backup).

Files in this folder:
  ATSStatusLight-PC.zip       the app
  Install-ATSStatusLight.ps1  the installer that "Install ATS Status Light.cmd" runs
