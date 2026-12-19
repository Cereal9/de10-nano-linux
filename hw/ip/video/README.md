# Video output

Blocks that make a picture for the board's ADV7513 HDMI transmitter
(milestone F). See `docs/milestone-f.md`.

## Theory

A monitor is sent one pixel per clock, line by line, left to right and
top to bottom. Around the visible picture are blanking intervals, left
from the days of CRT monitors: a front porch, a sync pulse that tells the
monitor "new line" (HSYNC) or "new frame" (VSYNC), and a back porch. DE
(data enable) is high only while a visible pixel is on the bus. For
640×480 at 60 Hz a line is 800 clocks (640 visible) and a frame 525 lines
(480 visible), at 25.175 MHz: 59.94 frames a second.

The ADV7513 takes exactly these signals on parallel pins (24-bit RGB,
pixel clock, HSYNC, VSYNC, DE) and turns them into HDMI. It does not
store a picture: the FPGA has to produce every pixel, every frame.

## Blocks

Each block has its own testbench; `hw/adc/de10_nano_adc.v` wires them up.

| # | Module | What it is | Builds on |
|:--|:-------|:-----------|:----------|
| 1 | `video_timing` | Line and frame counters: x, y, DE, HSYNC, VSYNC, `frame_start`; the mode is parameters | — |
| 2 | `colour_bars` | Eight vertical test bars from x; one pipeline stage, syncs delayed with the colour | 1 |

Testbenches (`tb/`):

- `tb_video_timing.v`: measures the outputs instead of copying the
  counters. 640×480 for three frames and a tiny 8×5 mode with positive
  syncs for thousands: line and frame length, porches, pulse widths,
  visible pixels and lines, x and y in order, `frame_start` only at
  (0, 0), idle in reset and a clean restart after it.
- `tb_colour_bars.v`: driven by `video_timing`; every visible pixel
  against a hand-written table of the eight colours, 80 pixels a bar on
  every line, black in blanking, DE/HSYNC/VSYNC exactly one clock late.
