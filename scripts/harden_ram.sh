#!/bin/bash
# Run the layout flow with the SRAM macro, in build/. Like harden.sh, but in two
# parts. LibreLane places the ring cells of MACRO_PLACEMENT_CFG together with the
# macros, and then cuts the rows of cells round the macros. It leaves rows that
# hold a fixed cell uncut, so those would run through the SRAM. Hence first the
# SRAM alone and the cut, then the ring and everything else.
#
# Needs LibreLane 3.1.0, OpenROAD and the other tools in PATH, and an active Python
# environment, in a folder called venv, with the requirements of tt-support-tools.
# TT_TOOLS points at a clone of that, PDK_ROOT is the folder above ciel/, and DIR
# is the build folder.
set -eu
cd "$(dirname "$0")/.."
dir=build/${DIR:-ram}
rm -rf "$dir"
mkdir -p "$dir"
tar c --exclude=./build --exclude=.git --exclude=./.direnv --exclude=./.claude . | tar x -C "$dir"
cp -r "$TT_TOOLS" "$dir/tt"
cd "$dir"
git init -q && git add -A >/dev/null 2>&1
git -c user.name=local -c user.email=local@localhost commit -qm local
git remote add origin https://github.com/example/local
python tt/tt_tool.py --create-user-config --pdk ihp-sg13cmos5l
python - <<'P'
import json
c = json.load(open("src/config_merged.json"))
del c["MACRO_PLACEMENT_CFG"]
json.dump(c, open("src/config_ram.json", "w"), indent=1)
P
mkdir -p runs/ram runs/wokwi
# LibreLane itself runs outside that Python environment, as in tt_tool.py --no-venv
tools=$(echo "$PATH" | tr : '\n' | grep -v /venv/ | paste -sd :)
flow() { PATH=$tools python3 -m librelane --pdk-root "$PDK_ROOT" --pdk ihp-sg13cmos5l --hide-progress-bar "$@"; }
flow --run-tag ram --force-run-dir runs/ram --to OpenROAD.CutRows src/config_ram.json
flow --run-tag wokwi --force-run-dir runs/wokwi --with-initial-state "$(ls -d runs/ram/*-openroad-cutrows)/state_out.json" \
    --from Odb.ManualMacroPlacement --skip OpenROAD.CutRows src/config_merged.json
