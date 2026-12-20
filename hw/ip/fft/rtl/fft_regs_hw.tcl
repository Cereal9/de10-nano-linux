# SPDX-License-Identifier: GPL-2.0-only
# Platform Designer component for fft_regs.v (milestone E3).
#
# Describes the Verilog module to Platform Designer, as
# hw/ip/video/rtl/text_regs_hw.tcl does for the text layer. Platform
# Designer finds it through build-fpga.sh's --search-path (ip/**/*). The
# FFT itself (fft_stream and below) stays in the top level, where the
# samples are.
#
# Interfaces:
#   clock      clk
#   reset      rst_n                      (synchronous, active low)
#   s0         Avalon-MM slave, 16 words of 32 bits (64 bytes), read
#              latency 1, no waitrequest: the registers in fft_regs.v
#   fft        conduit to the top level: en, window, pattern, fir out;
#              frames, cycles, check, dropped in
#
# No interrupt (E4 adds one, with the DMA).

package require -exact qsys 16.1

set_module_property NAME fft_regs
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "FFT registers"
set_module_property DESCRIPTION "Control and status of the de10-nano-linux FFT"
set_module_property GROUP "de10-nano-linux"
set_module_property AUTHOR "de10-nano-linux"
set_module_property EDITABLE false
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL fft_regs
add_fileset_file fft_regs.v VERILOG PATH fft_regs.v TOP_LEVEL_FILE

# --- Clock and reset ----------------------------------------------------------
add_interface clock clock end
add_interface_port clock clk clk Input 1

add_interface reset reset end
set_interface_property reset associatedClock clock
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset rst_n reset_n Input 1

# --- Avalon-MM slave ------------------------------------------------------------
add_interface s0 avalon end
set_interface_property s0 associatedClock clock
set_interface_property s0 associatedReset reset
set_interface_property s0 addressUnits WORDS
set_interface_property s0 readLatency 1
set_interface_property s0 readWaitTime 0
set_interface_property s0 writeWaitTime 0
set_interface_property s0 maximumPendingReadTransactions 0
add_interface_port s0 address   address   Input  4
add_interface_port s0 read      read      Input  1
add_interface_port s0 write     write     Input  1
add_interface_port s0 writedata writedata Input  32
add_interface_port s0 readdata  readdata  Output 32

# --- Conduit to fft_stream --------------------------------------------------------
add_interface fft conduit end
set_interface_property fft associatedClock clock
add_interface_port fft en      en      Output 1
add_interface_port fft window  window  Output 1
add_interface_port fft pattern pattern Output 1
add_interface_port fft fir     fir     Output 1
add_interface_port fft frames  frames  Input  32
add_interface_port fft cycles  cycles  Input  16
add_interface_port fft check   check   Input  32
add_interface_port fft dropped dropped Input  32
