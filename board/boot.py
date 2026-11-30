# Runs once when the Trinkey powers up or resets, before code.py.
# ATS Status Light only needs the USB serial port and the CIRCUITPY drive. CircuitPython also turns on
# keyboard, mouse and MIDI interfaces by default; they are switched off here, so this board can't
# type, click or send media keys. (Changes to this file apply after unplugging and replugging.)
try:
    import usb_hid

    usb_hid.disable()
except ImportError:
    pass

try:
    import usb_midi

    usb_midi.disable()
except ImportError:
    pass
