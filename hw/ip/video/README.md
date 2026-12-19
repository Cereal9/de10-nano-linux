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

A scope screen (F3) can't be drawn straight from the samples: they come
on the 50 MHz clock at the ADC's rate, the pixels on the pixel clock in
raster order. So the waveform is first reduced to one entry a screen
column, `{max, min}` of the samples that column covers, and kept in block
RAM. Drawing is then a lookup: for pixel (x, y), read column x and light
the pixel if y lies between the rows of its max and min. Two banks of
columns let the capture fill one while the screen shows the other, and
they swap only in vertical blanking, so a frame never shows parts of two
sweeps.

## Blocks

Each block has its own testbench; `hw/adc/de10_nano_adc.v` wires them up.

| # | Module | What it is | Builds on |
|:--|:-------|:-----------|:----------|
| 1 | `video_timing` | Line and frame counters: x, y, DE, HSYNC, VSYNC, `frame_start`; the mode is parameters | — |
| 2 | `colour_bars` | Eight vertical test bars from x; one pipeline stage, syncs delayed with the colour. F1's first picture; no longer in `hw/adc` | 1 |
| 3 | `scope_capture` | 50 MHz: trigger (rising through mid-scale, with hysteresis; auto after a sweep's worth of samples), then 640 columns of `{max, min}` over 2^shift samples each | — |
| 4 | `scope_frame_buf` | Two banks of 640 columns in block RAM, written at 50 MHz, read at the pixel clock; a req/ack toggle handshake swaps them only when the display asks (vertical blanking) | — |
| 5 | `scope_render` | Pixel clock: reads column x, turns max/min into rows, joins each column to the previous one, draws trace, grid and axes; three pipeline stages | 1, 4 |

Testbenches (`tb/`):

- `tb_video_timing.v`: measures the outputs instead of copying the
  counters. 640×480 for three frames and a tiny 8×5 mode with positive
  syncs for thousands: line and frame length, porches, pulse widths,
  visible pixels and lines, x and y in order, `frame_start` only at
  (0, 0), idle in reset and a clean restart after it.
- `tb_colour_bars.v`: driven by `video_timing`; every visible pixel
  against a hand-written table of the eight colours, 80 pixels a bar on
  every line, black in blanking, DE/HSYNC/VSYNC exactly one clock late.
- `tb_scope_capture.v`: sine, DC and noise streams; every column of
  every sweep against a reference model that applies the trigger rules
  to a list of samples. Trigger point, auto timeout, hysteresis (noise
  around the level never triggers), `ready` dropping one clock after
  `sweep_done` as the buffer does it, the timebase taken once a sweep,
  reset mid-sweep.
- `tb_scope_frame_buf.v`: the two real clocks; a reader scans all
  columns continuously and checks each word against what should be on
  screen: old picture kept until `swap`, `ready` held 0 until the swap
  is acknowledged, a swap with nothing waiting changes nothing, the
  banks alternate.
- `tb_scope_render.v`: `video_timing` drives it; every pixel of two
  frames against a reference model (trace span with the joining rule,
  grid, axes), the syncs exactly three clocks late.
- `tb_scope_frame.v`: the whole chain on its two clocks with a test
  sine; checks the trace's height, no empty column and the trigger point,
  and writes the frame to `out/build/sim/scope_frame.ppm`, a picture of
  what the monitor should show.
