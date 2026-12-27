#!/bin/bash
# Random transistor mismatch on the write pulse: many random chips per corner.
# usage: spice_mismatch.sh runs/wokwi/final path/to/ihp-sg13cmos5l RUNS [parallel] ["--ram src/ram"]
# Prints failures and the spread of the narrowest of three pulses.
set -eu
F=$1 PDK=$2 N=$3 P=${4:-8} MORE=${5:-}
O=build/spice/mc; mkdir -p $O; rm -f $O/*.res
echo "set num_threads=1" > $O/.spiceinit
export F PDK O MORE
one() {
  read -r c v t h s <<< "$1"
  python3 -B scripts/spice_ring.py "$F" "$PDK" $O/$c-$s.sp --corner ${c}_mismatch --vdd $v --temp $t --time $h --write-only --seed $s $MORE > /dev/null
  (cd $O && ngspice -b $c-$s.sp 2>&1 | grep -E '^[wq][123] ' | awk '{printf "%s ", $3}' > $c-$s.res)
  rm -f $O/$c-$s.sp $O/$c-$s.dat
}
export -f one
for c in "ff 1.32 -40 22" "ss 1.08 125 22" "fs 1.2 25 22"; do for s in $(seq $N); do echo "$c $s"; done; done |
  xargs -P $P -I{} bash -c 'one "{}"'
python3 - $O <<'P'
import glob, statistics as st, sys
for c, vdd in (("ff", 1.32), ("ss", 1.08), ("fs", 1.2)):
    r = [[float(x) for x in open(f).read().split()] for f in glob.glob(f"{sys.argv[1]}/{c}-*.res")]
    good = [x for x in r if len(x) == 6]
    bad = sum(not (x[3] > 0.95 * vdd and x[4] < 0.05 * vdd and x[5] > 0.95 * vdd) for x in good)
    w = [min(x[:3]) * 1e9 for x in good]
    m, s = st.mean(w), st.stdev(w)
    print(f"{c}: {len(good)} of {len(r)} runs complete, {bad} wrong writes; narrowest pulse mean {m:.3f} ns, "
          f"sigma {s:.4f}, smallest {min(w):.3f}, mean - 5 sigma {m - 5 * s:.3f}")
P
