# Compy robot

Driving an ElecFreaks TPBot Edu robot from a Compy.

| Path | What it is |
| --- | --- |
| `slalom/` | Sends `r.lua` to the micro:bit a line at a time, at its prompt |
| `demo-dance/` | A demo: a TPBot Edu dances to music by radio; Space starts and stops it |

The board runs `tpbot.lua` from Compy IDE's `microbit` project, the Lua
firmware Compy IDE bundles with the robot words; `move` is one of them.

`demo-dance` drives a robot whose micro:bit runs `tpbot-radio.lua`, through
a second micro:bit on the Compy's cable that carries the Compy's firmware.
It finds a listening robot with `scan()` and calls it; a `robot.txt` in the
project holding a five-letter board name picks that robot instead.
