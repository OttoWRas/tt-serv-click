#!/bin/bash
# Run the self-test on the final netlist with post-layout
# delays, in three corners. The simulator does not check setup and hold; that is
# what click_timing.py is for.
# usage: sdf_sim.sh runs/wokwi/final path/to/sg13cmos5l_stdcell/verilog "0 1 2 3" [outputs] ["+out=1 +in=0.2"]
# outputs: 9 (default) is the first stage, 46 the whole test, about a minute
# The last argument sets the pin delays, see qspi_pmod in tb/spi_model.sv.
# With the SRAM macro in the netlist its model comes along, see tb/ram256x8_r90.v
# (+seed, +ramhold). Its access time is the longest one in the SDF file. Icarus
# cannot read delays of single bits of a bus, so everything else about the SRAM goes:
# its timing checks, and the wires at its pins, which are a few picoseconds.
set -u
F=$1; L=$2; O=build/sdf; mkdir -p $O; rm -f $O/*.log
# Icarus cannot annotate escaped names, so turn \a.b[0] into a_b_0_ everywhere.
perl -pe 's/\\(\S+)\s/my $n=$1; $n=~s{\W}{_}g; "$n "/ge' "$F"/nl/*.nl.v > $O/netlist.v
for dir in "$F"/sdf/*/; do
  c=$(basename "$dir")
  perl -pe 's/\\./_/g' "$dir"/*.sdf > $O/$c.sdf
  ram=
  if grep -q '^ *ram256x8_r90 ' $O/netlist.v; then
    t=$(grep -E 'IOPATH.* A_CLK\)? A_DOUT' "$dir"/*.sdf | grep -oE '[0-9]+\.[0-9]+' | sort -g | tail -1)
    ram="-DRAM_ACCESS=${t:?no access time of the SRAM} -I $L/../../sg13cmos5l_sram/verilog tb/ram256x8_r90.v"
    echo "$c: the SRAM takes $t ns"
    perl -0pi -e 's/\n \(CELL\s*\(CELLTYPE "ram256x8_r90"\).*?(?=\n \(CELL|\n\)\s*$)//s; s/\n *\(INTERCONNECT [^\n]*\.A_[A-Z_]*\[[^\n]*//g' $O/$c.sdf
  fi
  iverilog -g2012 -gspecify -ginterconnect -Ttyp -DSDF="\"$O/$c.sdf\"" -s tb_sdf $ram \
      -o $O/$c.vvp tb/tb_sdf.v tb/spi_model.sv $O/netlist.v "$L"/*udp.v "$L"/*stdcell.v > $O/$c.clog 2>&1 &
done
wait
for dir in "$F"/sdf/*/; do for d in $3; do echo "$(basename "$dir") $d"; done; done |
  xargs -P 12 -L 1 sh -c "timeout 3000 vvp $O/\$0.vvp +dly=\$1 +n=${4:-9} ${5:-} > $O/\$0-\$1.log 2>&1 || true"
for f in $O/*.log; do echo "$(basename "$f" .log)  $(grep -E 'PASS|FAIL' "$f" || echo 'no result')"; done
