# Every click block has its own local clock, made at a u_blk_root cell. In each
# step they fire together, so they are declared as clocks of the same period:
# the tools then build a tree for each and check the logic between them.
# Whether the matched delay really is this long, and everything about the write
# pulse, is checked on the finished layout by scripts/click_timing.py.
set period $::env(CLOCK_PERIOD)

# The DEMUX fires first; the blocks follow a flip-flop, an XOR and a buffer later.
create_clock -name demux -period $period [get_pins -hierarchical *u_d_root*/X]
set blocks {}
set n 0
foreach pin [get_pins -hierarchical *u_blk_root*/X] {
  create_clock -name blk$n -period $period $pin
  lappend blocks blk$n
  incr n
}
set_clock_latency -source 0.6 [get_clocks $blocks]

# The pausible clock of the SPI interface. A tick takes at least its delay line,
# which is longer than this period in the slow corner. The two sides exchange
# data that is stable around every handshake; click_timing.py checks that.
create_clock -name spi -period $period [get_pins -hierarchical *u_spi_root*/X]
set_clock_groups -asynchronous -group [get_clocks "demux $blocks"] -group {spi}

# Register file inputs must be ready when the write pulse comes, about 2 ns
# before the end of a step.
set_max_delay [expr $period - 2.5] -to [get_pins -hierarchical {*u_latch/D *u_gate/B}]

set_clock_uncertainty 0.15 [all_clocks]
# The blocks do not fire at exactly the same moment
foreach a $blocks {
  foreach b $blocks {
    if {$a ne $b} { set_clock_uncertainty -hold 0.30 -from [get_clocks $a] -to [get_clocks $b] }
  }
}
set_propagated_clock [all_clocks]
set_false_path -from [get_ports {rst_n ena ui_in* uio_in*}]
set_false_path -to [all_outputs]
set_input_transition 0.5 [all_inputs]
set_load 0.05 [all_outputs]
set_max_fanout 16 [current_design]
