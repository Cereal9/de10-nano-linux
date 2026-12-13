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
