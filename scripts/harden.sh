#!/bin/bash
# Run the Tiny Tapeout layout flow locally, in build/.
# Needs podman, and a Python environment with librelane==3.1.0 and the
# requirements of tt-support-tools. TT_TOOLS points at a tt-support-tools clone.
# TILES and DENSITY override info.yaml and config.json; DIR is the build folder.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
dir=build/${DIR:-harden}
rm -rf "$dir"
mkdir -p "$dir"
tar c --exclude=./build --exclude=.git --exclude=./.direnv . | tar x -C "$dir"
cp -r "$TT_TOOLS" "$dir/tt"
cd "$dir"
[ -z "${TILES:-}" ] || sed -i "s/^  tiles: \"[^\"]*\"/  tiles: \"$TILES\"/" info.yaml
[ -z "${DENSITY:-}" ] || sed -i "s/\"PL_TARGET_DENSITY_PCT\": [0-9]*/\"PL_TARGET_DENSITY_PCT\": $DENSITY/" src/config.json
git init -q && git add -A >/dev/null 2>&1
git -c user.name=local -c user.email=local@localhost commit -qm local
git remote add origin https://github.com/example/local
export OPENLANE_CONTAINER_ENGINE=$(command -v podman) CI=1
export PDK_ROOT=${PDK_ROOT:-$root/build/pdk}
python tt/tt_tool.py --create-user-config --pdk ihp-sg13cmos5l
python tt/tt_tool.py --harden --pdk ihp-sg13cmos5l
