# SPDX-License-Identifier: GPL-2.0-only
# Timing constraints for the base design.

create_clock -name FPGA_CLK1_50 -period 20.000 [get_ports FPGA_CLK1_50]

derive_pll_clocks
derive_clock_uncertainty

# LEDs, switches and buttons are slow, asynchronous board I/O: no timing.
set_false_path -to   [get_ports {LED[*]}]
set_false_path -from [get_ports {SW[*] KEY[*]}]
