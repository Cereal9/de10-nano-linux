# SPDX-License-Identifier: GPL-2.0-only
# Platform Designer component for adc_stream.v (milestone C steps C1, C3).
#
# Same idea as ltc2308_regs_hw.tcl: describes the module's ports so
# soc_system.tcl can add it. adc_stream instantiates sync_fifo and
# dma_writer, which live with the shared blocks in hw/ip/common/rtl/ (the
# FFT's fft_regs uses them too); build-fpga.sh copies both directories into
# the build, so the relative paths below find them there.
#
# Interfaces:
#   clock      clk
#   reset      rst_n                      (synchronous, active low)
#   s0         Avalon-MM slave, 16 words of 32 bits, read latency 2 (a FIFO
#              read pops on the first edge, the word is on readdata after
#              the second), no waitrequest
#   irq        interrupt sender, to the HPS's f2h_irq0
#   m0         Avalon-MM write master (DMA mode), byte addresses, 32 bits,
#              no bursts, with writeresponsevalid and response so the write
#              responses reach dma_writer: WPTR and the block interrupt
#              move only on them. Connected to the FPGA-to-HPS bridge
#   stream     conduit from ltc2308_ctrl in the top level: sample,
#              sample_ch, valid in (the same signals adc_regs gets)

package require -exact qsys 16.1

set_module_property NAME adc_stream
set_module_property VERSION 1.1
set_module_property DISPLAY_NAME "ADC sample stream"
set_module_property DESCRIPTION "FIFO, sequence numbers, interrupt and DMA write master for streaming LTC2308 samples to Linux"
set_module_property GROUP "de10-nano-linux"
set_module_property AUTHOR "de10-nano-linux"
set_module_property EDITABLE false
set_module_property INSTANTIATE_IN_SYSTEM_MODULE true

add_fileset QUARTUS_SYNTH QUARTUS_SYNTH "" ""
set_fileset_property QUARTUS_SYNTH TOP_LEVEL adc_stream
add_fileset_file adc_stream.v VERILOG PATH adc_stream.v TOP_LEVEL_FILE
add_fileset_file dma_writer.v VERILOG PATH ../../common/rtl/dma_writer.v
add_fileset_file sync_fifo.v VERILOG PATH ../../common/rtl/sync_fifo.v

add_parameter AW INTEGER 10
set_parameter_property AW DISPLAY_NAME "FIFO address bits (depth 2^AW words)"
set_parameter_property AW HDL_PARAMETER true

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
set_interface_property s0 readLatency 2
set_interface_property s0 readWaitTime 0
set_interface_property s0 writeWaitTime 0
set_interface_property s0 maximumPendingReadTransactions 0
add_interface_port s0 address   address   Input  4
add_interface_port s0 read      read      Input  1
add_interface_port s0 write     write     Input  1
add_interface_port s0 writedata writedata Input  32
add_interface_port s0 readdata  readdata  Output 32

# --- Avalon-MM write master (DMA) ----------------------------------------------
# A write-only master: no read, readdata or burstcount ports. The write
# response signals are what make the interconnect pass the AXI B channel
# back instead of answering the write itself.
add_interface m0 avalon start
set_interface_property m0 associatedClock clock
set_interface_property m0 associatedReset reset
set_interface_property m0 addressUnits SYMBOLS
add_interface_port m0 m_address            address            Output 32
add_interface_port m0 m_write              write              Output 1
add_interface_port m0 m_writedata          writedata          Output 32
add_interface_port m0 m_byteenable         byteenable         Output 4
add_interface_port m0 m_waitrequest        waitrequest        Input  1
add_interface_port m0 m_writeresponsevalid writeresponsevalid Input  1
add_interface_port m0 m_response           response           Input  2

# --- Interrupt ----------------------------------------------------------------------
add_interface irq interrupt end
set_interface_property irq associatedClock clock
set_interface_property irq associatedReset reset
set_interface_property irq associatedAddressablePoint s0
add_interface_port irq irq irq Output 1

# --- Conduit from the controller ----------------------------------------------------
add_interface stream conduit end
set_interface_property stream associatedClock clock
add_interface_port stream sample    sample    Input 12
add_interface_port stream sample_ch sample_ch Input 3
add_interface_port stream valid     valid     Input 1
