# SPDX-License-Identifier: GPL-2.0-only
# Platform Designer component for text_regs.v (milestone F5).
#
# Describes the Verilog module to Platform Designer, as
# hw/ip/ltc2308/rtl/ltc2308_regs_hw.tcl does for the ADC, so soc_system.tcl
# can add it on the lightweight bridge. Platform Designer finds it through
# build-fpga.sh's --search-path (ip/**/*), and copies text_regs.v into the
# generated system. text_buf and text_render stay in the top level: the
# buffer's read side and the renderer run on the pixel clock, which
# Platform Designer doesn't have.
#
# Interfaces:
#   clock      clk
#   reset      rst_n                      (synchronous, active low)
#   s0         Avalon-MM slave, 16 words of 32 bits (64 bytes), read
#              latency 1, no waitrequest: the registers in text_regs.v
#   text       conduit to the top level: buf_we, buf_waddr, buf_wdata
#              (text_buf's write port) and enable (text_render), all out
#
# No interrupt.

package require -exact qsys 16.1

set_module_property NAME text_regs
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "Text layer registers"
set_module_property DESCRIPTION "Character buffer write port for the de10-nano-linux HDMI text layer"
set_module_property GROUP "de10-nano-linux"
set_module_property AUTHOR "de10-nano-linux"
set_module_property EDITABLE false
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL text_regs
add_fileset_file text_regs.v VERILOG PATH text_regs.v TOP_LEVEL_FILE

add_parameter COLS INTEGER 80
set_parameter_property COLS DISPLAY_NAME "Character columns"
set_parameter_property COLS HDL_PARAMETER true
add_parameter ROWS INTEGER 30
set_parameter_property ROWS DISPLAY_NAME "Character rows"
set_parameter_property ROWS HDL_PARAMETER true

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

# --- Conduit to text_buf and text_render ------------------------------------------
add_interface text conduit end
set_interface_property text associatedClock clock
add_interface_port text buf_we    buf_we    Output 1
add_interface_port text buf_waddr buf_waddr Output 12
add_interface_port text buf_wdata buf_wdata Output 10
add_interface_port text enable    enable    Output 1
