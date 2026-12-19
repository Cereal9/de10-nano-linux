# SPDX-License-Identifier: GPL-2.0-only
# Timing constraints for the adc design.

create_clock -name FPGA_CLK1_50 -period 20.000 [get_ports FPGA_CLK1_50]

derive_pll_clocks
derive_clock_uncertainty

# LEDs, switches and buttons are slow, asynchronous board I/O: no timing.
set_false_path -to   [get_ports {LED[*]}]
set_false_path -from [get_ports {SW[*] KEY[*]}]

# --- LTC2308 ADC -------------------------------------------------------------
# All four pins are driven or sampled by registers on FPGA_CLK1_50; SCK is a
# register output (clk/4), not a clock inside the FPGA. The protocol gives
# each signal two clk periods (40 ns), so the constraints below only bound
# the FPGA's own delay between clk and each pin.
#
# Tightest path, SDO (LTC2308 datasheet rev B, timing table):
#   SCK falls (clk edge n)  -> SCK pin       <= 10 ns  (constrained here)
#   board trace                                ~1 ns
#   chip: SDO valid after SCK falls          <= 12.5 ns (tdDO)
#   board trace                                ~1 ns
#   SDO pin -> capture register              <= 10 ns  (constrained here)
#   captured at clk edge n+2 (SCK rise)        = 40 ns   -> >= 5.5 ns slack
# Hold: the chip keeps SDO >= 4 ns after SCK falls (thDO) and SDO is captured
# 40 ns before that, so hold can't fail. SDI and CONVST change 40 ns before
# the chip samples them (tSUDI 0 ns, tHD 2.5 ns, tWHCONV 20 ns).
set adc_out [get_ports {ADC_CONVST ADC_SCK ADC_SDI}]
set adc_in  [get_ports {ADC_SDO}]

# Delay of 0 outside the FPGA: the max/min delays below are then the
# FPGA-internal clk-to-pin and pin-to-register times.
set_output_delay -clock FPGA_CLK1_50 0 $adc_out
set_input_delay  -clock FPGA_CLK1_50 0 $adc_in

set_max_delay -to   $adc_out 10.000
set_min_delay -to   $adc_out 0.000
set_max_delay -from $adc_in  10.000
set_min_delay -from $adc_in  0.000

# --- ADV7513 video bus (milestone F1) -----------------------------------------
# The pixel bus leaves on pix_clk (the PLL output, named by
# derive_pll_clocks), and HDMI_TX_CLK is pix_clk inverted, sent out through
# a DDIO register. Describe that forwarded clock at the pin, then constrain
# the bus against it with the ADV7513's input timing (Hardware User's
# Guide, AC specifications): data valid tVSU = 1 ns before HDMI_TX_CLK
# rises, held tVHLD = 0.7 ns after. Board traces are short and matched;
# no trace delay is added.
#
# pix_clk is the PLL output counter's clock pin; HDMI_TX_CLK is generated
# from it, inverted, through the DDIO register (part of the clock path).
set pix_clk_pin {u_pix_pll|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}
create_generated_clock -name hdmi_tx_clk -source [get_pins $pix_clk_pin] \
	-invert [get_ports HDMI_TX_CLK]
set hdmi_bus [get_ports {HDMI_TX_D[*] HDMI_TX_DE HDMI_TX_HS HDMI_TX_VS}]
set_output_delay -clock hdmi_tx_clk -max  1.0 $hdmi_bus
set_output_delay -clock hdmi_tx_clk -min -0.7 $hdmi_bus
# The forwarded clock is not a data path.
set_false_path -to [get_ports HDMI_TX_CLK]

# --- ADV7513 control (milestone F2) -------------------------------------------
# I2C at 100 kHz is driven and sampled by the I2C core's registers on
# FPGA_CLK1_50 with microseconds to spare; INT is synchronised by two
# flip-flops. Neither has a timing relation to the clock worth checking.
set_false_path -to   [get_ports {HDMI_I2C_SCL HDMI_I2C_SDA}]
set_false_path -from [get_ports {HDMI_I2C_SCL HDMI_I2C_SDA HDMI_TX_INT}]

# --- Scope screen (milestone F3) ----------------------------------------------
# pix_clk comes from a fractional PLL on FPGA_CLK1_50, so Quartus would
# time paths between the two as related clocks. The only paths between
# them are scope_frame_buf's: its RAM (written on one clock, read on the
# other only after a handshake says the bank is stable) and its req/ack
# toggles (each into two synchronising flip-flops). Both are designed for
# unrelated clocks, so the clocks are declared asynchronous.
set_clock_groups -asynchronous \
	-group [get_clocks FPGA_CLK1_50] \
	-group [get_clocks [list $pix_clk_pin hdmi_tx_clk]]
