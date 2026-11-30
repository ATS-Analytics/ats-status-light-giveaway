# ATS Status Light board program: shows whatever color ATSStatusLight.ps1 on the PC sends.
#
# PC -> board, one command per line:
#   SET rrggbb     set all four LEDs to exactly that hex color
#   FLASH rrggbb   blink that color twice, then go back to the current color
# Board -> PC:
#   READY          this program just started (the PC sends the color again)
#   TOUCH          either gold pad was touched (the PC switches to the next program)
#
# Touch switching can be turned off with this line in ats-status-light.txt on the CIRCUITPY drive:
#   touch = off
# Setup-NewTrinkey.ps1 writes it on giveaway boards, so their pads do nothing and there's no
# reason to press the board while it's plugged in. Without the file, touch switching is on.
# (This board's CircuitPython can't read settings.toml, so the file is read here.)
#
# Brightness is set in the ATS Status Light tray menu; the PC scales colors before sending them.
# If nothing arrives for 90 seconds (PC asleep or ATS Status Light stopped), the LEDs turn off.
#
# Until the PC app first talks to it after being plugged in, the board shows a slow, dim
# rainbow meaning "needs setup: open the CIRCUITPY drive and run Install ATS Status Light.cmd".
# The rainbow stops when the app connects, or after 10 minutes.
import sys
import time
import board
import digitalio
import neopixel_write
import supervisor
import touchio

NUM_PIXELS = 4
TIMEOUT_MS = 90000
TICKS_PERIOD = 1 << 29  # supervisor.ticks_ms() wraps around at this value
OFF = (0, 0, 0)
SETUP_LIMIT_MS = 10 * 60 * 1000  # how long the "needs setup" rainbow runs at most
SETUP_LEVEL = 24  # rainbow brightness, 0-255
SETUP_CYCLE_MS = 4000  # one trip around the color wheel

supervisor.status_bar.console = False  # keep the serial line clean for the PC

pixels = digitalio.DigitalInOut(board.NEOPIXEL)
pixels.direction = digitalio.Direction.OUTPUT
def touch_switch_setting():
    """False if ats-status-light.txt says touch = off (or 0/false/no); True otherwise."""
    try:
        with open("/ats-status-light.txt") as f:
            text = f.read()
    except OSError:
        return True
    for line in text.split("\n"):
        parts = line.split("=", 1)
        if len(parts) == 2 and parts[0].strip().lower() == "touch":
            return parts[1].strip().lower() not in ("off", "0", "false", "no")
    return True


TOUCH_SWITCH = touch_switch_setting()
pads = [touchio.TouchIn(board.TOUCH1), touchio.TouchIn(board.TOUCH2)] if TOUCH_SWITCH else []


def show(color):
    r, g, b = color
    neopixel_write.neopixel_write(pixels, bytearray([g, r, b] * NUM_PIXELS))  # pixels take GRB order


def parse_hex(text):
    if len(text) != 6:
        return None
    try:
        value = int(text, 16)
    except ValueError:
        return None
    return ((value >> 16) & 255, (value >> 8) & 255, value & 255)


def ms_since(ticks):
    return (supervisor.ticks_ms() - ticks) % TICKS_PERIOD


def hue_to_rgb(hue):
    """Fully saturated color for a hue (any number; 1.0 is a full turn), as 0.0-1.0 values."""
    h = (hue % 1.0) * 6
    i = int(h) % 6
    f = h - int(h)
    return [(1, f, 0), (1 - f, 1, 0), (0, 1, f), (0, 1 - f, 1), (f, 0, 1), (1, 0, 1 - f)][i]


def show_rainbow():
    turn = (supervisor.ticks_ms() % SETUP_CYCLE_MS) / SETUP_CYCLE_MS
    data = bytearray()
    for n in range(NUM_PIXELS):
        r, g, b = hue_to_rgb(turn + n / NUM_PIXELS)
        data += bytes((int(g * SETUP_LEVEL), int(r * SETUP_LEVEL), int(b * SETUP_LEVEL)))  # GRB order
    neopixel_write.neopixel_write(pixels, data)


current = OFF
show(current)
print("touch switching", "on" if TOUCH_SWITCH else "off")
print("READY")
started = supervisor.ticks_ms()
rainbow = True  # "needs setup" until the PC app first talks to the board
last_message = None
buffer = ""
was_touched = False

while True:
    waiting = supervisor.runtime.serial_bytes_available
    if waiting:
        buffer += sys.stdin.read(waiting)
        while "\n" in buffer:
            line, buffer = buffer.split("\n", 1)
            parts = line.strip().upper().split()
            if len(parts) != 2 or parts[0] not in ("SET", "FLASH"):
                continue
            color = parse_hex(parts[1])
            if color is None:
                continue
            last_message = supervisor.ticks_ms()
            if parts[0] == "SET":
                current = color
                show(current)
            else:
                for _ in range(2):
                    show(color)
                    time.sleep(0.18)
                    show(OFF)
                    time.sleep(0.12)
                show(current)
        if len(buffer) > 64:  # drop junk that never ends in a newline
            buffer = ""

    touched = any(pad.value for pad in pads)
    if touched and not was_touched:
        print("TOUCH")
    was_touched = touched

    if rainbow:
        if last_message is not None or ms_since(started) > SETUP_LIMIT_MS:
            rainbow = False
            show(current)
        else:
            show_rainbow()

    if last_message is not None and current != OFF and ms_since(last_message) > TIMEOUT_MS:
        current = OFF
        show(current)

    time.sleep(0.02)
