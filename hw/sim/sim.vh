// SPDX-License-Identifier: GPL-2.0-only
// Shared testbench helpers. `include "sim.vh" inside the testbench module.
//
//   `CHECK(cond, "message")   count and print a failure if cond is false
//   sim_finish;               print PASS or FAIL and end the simulation
//
// run-sim.sh decides pass/fail from the output: a line "PASS" and no line
// starting with "FAIL". It also passes +vcd=<file>, which turns on the
// waveform dump for `make wave`.

integer sim_errors = 0;
reg [8*512-1:0] sim_vcd;

initial begin
	$timeformat(-9, 0, " ns", 1);	// %t in ns, not the 1 ps precision
	if ($value$plusargs("vcd=%s", sim_vcd)) begin
		$dumpfile(sim_vcd);
		$dumpvars(0);
	end
end

// Wrapped in begin/end so a following `else` can't attach to the macro's
// own `if` (if (a) `CHECK(...) else ... would otherwise misbehave).
`define CHECK(cond, msg) \
	begin \
		if (!(cond)) begin \
			sim_errors = sim_errors + 1; \
			$display("FAIL at %0t: %0s", $realtime, msg); \
		end \
	end

task sim_finish;
	begin
		if (sim_errors == 0)
			$display("PASS");
		else
			$display("FAIL: %0d error(s)", sim_errors);
		$finish;
	end
endtask
