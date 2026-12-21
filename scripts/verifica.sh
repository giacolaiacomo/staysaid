#!/bin/bash
cd "$(dirname "$0")/.." || exit 1
rc=0
swift build -c release || rc=1
swift test || rc=1
exit $rc
