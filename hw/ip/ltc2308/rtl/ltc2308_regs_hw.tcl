# SPDX-License-Identifier: GPL-2.0-only
# Platform Designer component for ltc2308_regs.v (milestone B step 4).
#
# This file describes the Verilog module to Platform Designer, so
# soc_system.tcl can add it like any built-in IP: which ports form the
# Avalon-MM slave, which one is the interrupt, which are exported to the top
# level. Platform Designer finds it through build-fpga.sh's --search-path
# (ip/**/*), and copies ltc2308_regs.v into the generated system.
#
# Interfaces:
#   clock      clk
#   reset      rst_n                      (synchronous, active low)
#   s0         Avalon-MM slave, 16 words of 32 bits, read latency 1, no
#              waitrequest: the registers in ltc2308_regs.v
#   irq        interrupt sender, to the HPS's f2h_irq0
#   adc        conduit to ltc2308_ctrl in the top level: run, sample_div out;
#              sample, sample_ch, valid in

package require -exact qsys 16.1

set_module_property NAME ltc2308_regs
set_module_property VERSION 1.0
set_module_property DISPLAY_NAME "LTC2308 ADC registers"
set_module_property DESCRIPTION "Register block and interrupt for the de10-nano-linux LTC2308 controller"
set_module_property GROUP "de10-nano-linux"
set_module_property AUTHOR "de10-nano-linux"
set_module_property EDITABLE false
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL ltc2308_regs
add_fileset_file ltc2308_regs.v VERILOG PATH ltc2308_regs.v TOP_LEVEL_FILE

add_parameter MIN_DIV INTEGER 134
set_parameter_property MIN_DIV DISPLAY_NAME "Shortest sample period (clk cycles)"
set_parameter_property MIN_DIV HDL_PARAMETER true
add_parameter RST_DIV INTEGER 5000
set_parameter_property RST_DIV DISPLAY_NAME "Sample period after reset (clk cycles)"
set_parameter_property RST_DIV HDL_PARAMETER true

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

# --- Interrupt ----------------------------------------------------------------------
add_interface irq interrupt end
set_interface_property irq associatedClock clock
set_interface_property irq associatedReset reset
set_interface_property irq associatedAddressablePoint s0
add_interface_port irq irq irq Output 1

# --- Conduit to the controller ------------------------------------------------------
add_interface adc conduit end
set_interface_property adc associatedClock clock
add_interface_port adc run        run        Output 1
add_interface_port adc sample_div sample_div Output 24
add_interface_port adc sample     sample     Input  12
add_interface_port adc sample_ch  sample_ch  Input  3
add_interface_port adc valid      valid      Input  1
