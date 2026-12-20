# SPDX-License-Identifier: GPL-2.0-only
# Platform Designer system for the adc design: hw/base plus the LTC2308
# register block. Built by build-fpga.sh with qsys-script:
#
#   qsys-script --search-path='<build>/ip/**/*,$' --script=soc_system.tcl
#
# HPS with the lightweight HPS-to-FPGA bridge (Linux sees it at
# 0xFF200000), and behind it:
#
#   0xFF200000  led_pio   8 outputs  -> LED[7:0]
#   0xFF200010  sw_pio    4 inputs   <- SW[3:0]
#   0xFF200020  key_pio   2 inputs   <- KEY[1:0] (low when pressed)
#   0xFF200040  adc_regs  16 registers (64 bytes), hw/ip/ltc2308/rtl/
#                         ltc2308_regs.v; its interrupt is f2h_irq0[0],
#                         GIC SPI 40 (see hw/adc/adc.dtso)
#   0xFF200030  hdmi_int_pio 1 input <- the ADV7513's INT, inverted in the
#                         top level (so 1 = interrupt); level interrupt on
#                         f2h_irq0[3], GIC SPI 43 (milestone F2)
#   0xFF200080  adc_stream 16 registers (64 bytes), hw/ip/ltc2308/rtl/
#                         adc_stream.v: every sample through a FIFO,
#                         then by DMA to DDR (milestone C); its
#                         interrupt is f2h_irq0[1],
#                         GIC SPI 41
#   0xFF2000C0  hdmi_i2c  Intel's Avalon I2C master (altera_avalon_i2c,
#                         64 bytes), the bus to the ADV7513 HDMI transmitter;
#                         its interrupt is f2h_irq0[2], GIC SPI 42 (F2)
#   0xFF200100  hdmi_text text layer registers (64 bytes),
#                         hw/ip/video/rtl/text_regs.v: Linux writes the
#                         characters drawn over the scope screen (F5)
#   0xFF200140  fft_regs  FFT registers (64 bytes), hw/ip/fft/rtl/fft_regs.v:
#                         on/off, window, PATTERN, FIR; frames, compute
#                         time and a check sum (milestone E3); the
#                         spectrum DMA's ring and FRAME_DIV (E4). Its
#                         interrupt is f2h_irq0[4], GIC SPI 44
#
# adc_regs is at 0x40, not 0x30: Platform Designer wants a slave's base
# aligned to its span (64 bytes).
#
# And the FPGA-to-HPS bridge (milestone C step C3), 64 bits wide, with two
# masters on it: adc_stream.m0, the DMA that writes sample words into a
# ring buffer in DDR, and fft_regs.m0 (E4), which writes spectrum frames
# into a second ring. Platform Designer arbitrates between them. It sees the whole 4 GiB L3 address space from 0, so
# the address it puts out is the physical address the kernel's DMA API
# gives the driver (docs/milestone-c.md, "Facts this plan relies on").
# Platform Designer adds the width adapter (32 to 64 bits) and the
# Avalon-to-AXI translator between them.
#
# The HPS memory settings describe the board's DDR3 (two 8-bit x 4 Gbit chips
# behind a 32-bit interface, 400 MHz, CL 7). They match the register values in
# U-Boot's board/terasic/de10-nano/qts/sdram_config.h, which is what actually
# programs the controller at boot: U-Boot's handoff files, not this design,
# set up DDR, clocks and HPS pin mux. That's also why every HPS peripheral is
# left "Unused" here.

package require -exact qsys 18.0

create_system soc_system
set_project_property DEVICE_FAMILY {Cyclone V}
set_project_property DEVICE {5CSEBA6U23I7}

# --- Clock: FPGA_CLK1_50 ----------------------------------------------------
add_instance clk_0 clock_source
set_instance_parameter_value clk_0 clockFrequency 50000000.0
set_instance_parameter_value clk_0 clockFrequencyKnown true
set_instance_parameter_value clk_0 resetSynchronousEdges NONE

# --- HPS ----------------------------------------------------------------------
add_instance hps_0 altera_hps

# Bridges: lightweight HPS-to-FPGA, and FPGA-to-HPS at 64 bits (F2S_Width 2:
# 0 unused, 1 32-bit, 2 64-bit, 3 128-bit) for the DMA. No HPS-to-FPGA
# bridge, no FPGA-to-SDRAM ports. FPGA-to-HPS interrupts on, for adc_regs,
# adc_stream, the HDMI blocks and fft_regs.
set_instance_parameter_value hps_0 LWH2F_Enable true
set_instance_parameter_value hps_0 S2F_Width 0
set_instance_parameter_value hps_0 F2S_Width 2
set_instance_parameter_value hps_0 F2SDRAM_Type {}
set_instance_parameter_value hps_0 F2SDRAM_Width {}
set_instance_parameter_value hps_0 F2SINTERRUPT_Enable true
set_instance_parameter_value hps_0 MPU_EVENTS_Enable false

# DDR3 (see sdram_config.h: ROWBITS 15, COLBITS 10, BANKBITS 3, IFWIDTH 32,
# DEVWIDTH 8, TCL/TCWL 7; SDR PLL 25 MHz * 32 / 2 = 400 MHz).
set_instance_parameter_value hps_0 MEM_VENDOR Other
set_instance_parameter_value hps_0 MEM_FORMAT DISCRETE
set_instance_parameter_value hps_0 MEM_VOLTAGE {1.5V DDR3}
set_instance_parameter_value hps_0 RATE Full
set_instance_parameter_value hps_0 SPEED_GRADE 7
set_instance_parameter_value hps_0 REF_CLK_FREQ 25.0
set_instance_parameter_value hps_0 MEM_CLK_FREQ 400.0
set_instance_parameter_value hps_0 MEM_CLK_FREQ_MAX 800.0
set_instance_parameter_value hps_0 MEM_DQ_WIDTH 32
set_instance_parameter_value hps_0 MEM_DQ_PER_DQS 8
set_instance_parameter_value hps_0 MEM_ROW_ADDR_WIDTH 15
set_instance_parameter_value hps_0 MEM_COL_ADDR_WIDTH 10
set_instance_parameter_value hps_0 MEM_BANKADDR_WIDTH 3
set_instance_parameter_value hps_0 MEM_CS_WIDTH 1
set_instance_parameter_value hps_0 MEM_CK_WIDTH 1
set_instance_parameter_value hps_0 MEM_CLK_EN_WIDTH 1
set_instance_parameter_value hps_0 MEM_IF_DM_PINS_EN true
set_instance_parameter_value hps_0 MEM_IF_DQSN_EN true
set_instance_parameter_value hps_0 MEM_TCL 7
set_instance_parameter_value hps_0 MEM_WTCL 7
set_instance_parameter_value hps_0 MEM_DRV_STR RZQ/6
set_instance_parameter_value hps_0 MEM_RTT_NOM RZQ/6
set_instance_parameter_value hps_0 MEM_TINIT_US 500
set_instance_parameter_value hps_0 MEM_TMRD_CK 4
set_instance_parameter_value hps_0 MEM_TRAS_NS 35.0
set_instance_parameter_value hps_0 MEM_TRCD_NS 13.75
set_instance_parameter_value hps_0 MEM_TRP_NS 13.75
set_instance_parameter_value hps_0 MEM_TREFI_US 7.8
set_instance_parameter_value hps_0 MEM_TRFC_NS 300.0
set_instance_parameter_value hps_0 MEM_TWR_NS 15.0
set_instance_parameter_value hps_0 MEM_TWTR 4
set_instance_parameter_value hps_0 MEM_TFAW_NS 37.5
set_instance_parameter_value hps_0 MEM_TRRD_NS 7.5
set_instance_parameter_value hps_0 MEM_TRTP_NS 7.5

# --- PIOs ---------------------------------------------------------------------
proc add_pio {name width direction} {
	add_instance $name altera_avalon_pio
	set_instance_parameter_value $name width $width
	set_instance_parameter_value $name direction $direction
	set_instance_parameter_value $name resetValue 0
}
add_pio led_pio 8 Output
add_pio sw_pio  4 Input
add_pio key_pio 2 Input

# The ADV7513's interrupt (milestone F2): a 1-bit input PIO that raises its
# own interrupt while the input is 1 (level, the only kind gpio-altera's
# irq_chip takes as "level high"). The top level inverts the open-drain,
# active-low INT pin into it.
add_pio hdmi_int_pio 1 Input
set_instance_parameter_value hdmi_int_pio generateIRQ true
set_instance_parameter_value hdmi_int_pio irqType LEVEL

# --- HDMI I2C: Intel's Avalon I2C master (milestone F2) ------------------------
# The ADV7513's I2C pins go to the FPGA, not the HPS, so Linux reaches the
# chip through this core (mainline driver i2c-altera). 4-entry FIFOs, the
# default; the bus pins are open drain in the top level.
add_instance hdmi_i2c altera_avalon_i2c
set_instance_parameter_value hdmi_i2c FIFO_DEPTH 4

# --- Text layer registers (custom component: text_regs_hw.tcl, milestone F5) --
# 80 x 30 character cells over the scope screen; the buffer and the drawing
# are in the top level, this is only the bus side.
add_instance hdmi_text text_regs
set_instance_parameter_value hdmi_text COLS 160
set_instance_parameter_value hdmi_text ROWS 45

# --- FFT registers and DMA (custom component: fft_regs_hw.tcl, E3, E4) ---------
# The FFT itself (fft_stream) is in the top level, beside the samples.
add_instance fft_regs fft_regs

# --- ADC registers (custom component: ltc2308_regs_hw.tcl) ---------------------
add_instance adc_regs ltc2308_regs
set_instance_parameter_value adc_regs MIN_DIV 134
set_instance_parameter_value adc_regs RST_DIV 5000

# --- ADC stream (custom component: adc_stream_hw.tcl) ---------------------------
add_instance adc_stream adc_stream
set_instance_parameter_value adc_stream AW 10

# --- Clocks and resets ---------------------------------------------------------
foreach m {hps_0.h2f_lw_axi_clock hps_0.f2h_axi_clock led_pio.clk sw_pio.clk key_pio.clk adc_regs.clock adc_stream.clock hdmi_int_pio.clk hdmi_i2c.clock hdmi_text.clock fft_regs.clock} {
	add_connection clk_0.clk $m
}
foreach r {led_pio.reset sw_pio.reset key_pio.reset adc_regs.reset adc_stream.reset hdmi_int_pio.reset hdmi_i2c.reset_sink hdmi_text.reset fft_regs.reset} {
	add_connection clk_0.clk_reset $r
	add_connection hps_0.h2f_reset $r
}

# --- Address map behind the lightweight bridge ---------------------------------
proc map {slave base} {
	add_connection hps_0.h2f_lw_axi_master $slave
	set_connection_parameter_value hps_0.h2f_lw_axi_master/$slave baseAddress $base
}
map led_pio.s1 0x0000
map sw_pio.s1  0x0010
map key_pio.s1 0x0020
map hdmi_int_pio.s1 0x0030
map adc_regs.s0 0x0040
map adc_stream.s0 0x0080
map hdmi_i2c.csr 0x00C0
map hdmi_text.s0 0x0100
map fft_regs.s0 0x0140

# --- DMA: adc_stream.m0 -> FPGA-to-HPS bridge, whole address space ----------------
add_connection adc_stream.m0 hps_0.f2h_axi_slave
set_connection_parameter_value adc_stream.m0/hps_0.f2h_axi_slave baseAddress 0x0000
# fft_regs.m0 -> the same bridge (E4)
add_connection fft_regs.m0 hps_0.f2h_axi_slave
set_connection_parameter_value fft_regs.m0/hps_0.f2h_axi_slave baseAddress 0x0000

# --- Interrupts: adc_regs -> f2h_irq0[0], adc_stream -> f2h_irq0[1] -----------------
add_connection hps_0.f2h_irq0 adc_regs.irq
set_connection_parameter_value hps_0.f2h_irq0/adc_regs.irq irqNumber 0
add_connection hps_0.f2h_irq0 adc_stream.irq
set_connection_parameter_value hps_0.f2h_irq0/adc_stream.irq irqNumber 1
# HDMI (milestone F2): hdmi_i2c -> f2h_irq0[2], hdmi_int_pio -> f2h_irq0[3]
add_connection hps_0.f2h_irq0 hdmi_i2c.interrupt_sender
set_connection_parameter_value hps_0.f2h_irq0/hdmi_i2c.interrupt_sender irqNumber 2
add_connection hps_0.f2h_irq0 hdmi_int_pio.irq
set_connection_parameter_value hps_0.f2h_irq0/hdmi_int_pio.irq irqNumber 3
# FFT DMA (milestone E4): fft_regs -> f2h_irq0[4], GIC SPI 44
add_connection hps_0.f2h_irq0 fft_regs.irq
set_connection_parameter_value hps_0.f2h_irq0/fft_regs.irq irqNumber 4

# --- Exported conduits -----------------------------------------------------------
set_interface_property clk EXPORT_OF clk_0.clk_in
set_interface_property reset EXPORT_OF clk_0.clk_in_reset
set_interface_property memory EXPORT_OF hps_0.memory
set_interface_property led EXPORT_OF led_pio.external_connection
set_interface_property sw EXPORT_OF sw_pio.external_connection
set_interface_property key EXPORT_OF key_pio.external_connection
set_interface_property adc EXPORT_OF adc_regs.adc
set_interface_property stream EXPORT_OF adc_stream.stream
set_interface_property hdmi_int EXPORT_OF hdmi_int_pio.external_connection
set_interface_property hdmi_i2c EXPORT_OF hdmi_i2c.i2c_serial
set_interface_property text EXPORT_OF hdmi_text.text
set_interface_property fft EXPORT_OF fft_regs.fft

save_system soc_system.qsys
