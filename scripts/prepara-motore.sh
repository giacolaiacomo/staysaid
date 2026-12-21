#!/bin/bash
# Scarica transcribe.cpp al commit provato e ne costruisce la libreria per macOS.
set -euo pipefail
cd "$(dirname "$0")/.."
C=fcdf11ce393741db1bf7a84c9d3b6d74c6684866
D=terze/transcribe.cpp
if [ ! -d "$D/.git" ]; then mkdir -p terze; git clone -q https://github.com/handy-computer/transcribe.cpp.git "$D"; fi
git -C "$D" checkout -q --detach "$C"
git -C "$D" submodule update -q --init --recursive
TRANSCRIBE_XCFRAMEWORK_SLICES=macos MACOS_MIN_OS_VERSION=15.0 "$D/scripts/ci/build_xcframework.sh"
