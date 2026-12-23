# Two clocks are made on the chip, at u_clkroot (CPU registers) and
# u_wclkroot (register file latches). Declaring them there makes the tools
# build balanced trees and check the logic between them. Whether the ring
# really is this slow is checked separately, by scripts/ring_timing.py.
set period $::env(CLOCK_PERIOD)
create_clock -name core -period $period [get_pins -hierarchical *u_clkroot/X]
# The write pulse comes late in the step, once the matched delay has passed.
create_clock -name wclk -period $period \
  -waveform [list [expr 0.6 * $period] [expr 0.8 * $period]] \
  [get_pins -hierarchical *u_wclkroot/X]
# Only the SPI interface runs on the external clock.
create_clock -name clk -period 20 [get_ports clk]

# The SPI side and the CPU talk through synchronisers and data that is stable
# around every handshake.
set_clock_groups -asynchronous -group {core wclk} -group {clk}
# A byte is never read in the step that writes it (asserted in tb_serv.sv).
set_multicycle_path 2 -setup -from [get_clocks wclk] -to [get_clocks core]
set_multicycle_path 1 -hold -from [get_clocks wclk] -to [get_clocks core]

set_clock_uncertainty 0.15 [all_clocks]
set_propagated_clock [all_clocks]
set_false_path -from [get_ports {rst_n ena ui_in* uio_in*}]
set_false_path -to [all_outputs]
set_input_transition 0.5 [all_inputs]
set_load 0.05 [all_outputs]
set_max_fanout 10 [current_design]
