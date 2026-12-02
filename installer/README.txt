ATS Status Light installer
======================

This Neo Trinkey carries its own PC app. A slow, dim rainbow on the Trinkey means no
ATS Status Light app has talked to it since it was plugged in, usually because this PC doesn't have
it yet. (Windows doesn't let a USB drive start an installer by itself.)

To set it up on another Windows PC:

  1. Plug in the Trinkey. A drive called CIRCUITPY appears.
  2. Open it and double-click "Install ATS Status Light.cmd".
  3. A console flashes for a moment, then the install window opens.
     Pick the options and click Install.

The installer copies the app to %USERPROFILE%\ATS Status Light, adds a shortcut so it starts
when you sign in to Windows (a checkbox), and starts it. Look for the little robot by the clock and
right-click it to pick a program (Teams status, Claude status, Off) or the brightness.

It adds the Claude status hooks to your Claude Code settings
(%USERPROFILE%\.claude\settings.json) only if you tick "Show my Claude Code status too",
and saves a backup of that file first.

It keeps itself up to date: once a day it checks GitHub for a new version signed by ATS
and installs it (turn that off with the checkbox, or later from the robot's menu).
Running the installer again also updates the app and keeps your saved choices.
To remove it: right-click the robot and choose Exit, delete the ATS Status Light shortcut from
your Startup folder (Win+R, shell:startup), delete %USERPROFILE%\ATS Status Light, and remove
the ATS Status Light hooks from your Claude settings (or restore the backup).

Files in this folder:
  ATSStatusLight-PC.zip       the app
  Install-ATSStatusLight.ps1  the install window that "Install ATS Status Light.cmd" opens
  ats-logo.png                the logo it shows
