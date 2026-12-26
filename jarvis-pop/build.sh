#!/bin/bash
# On the cap branch only: inherited workflow calls this; build Cap.
cd "$(dirname "$0")/.."
echo "Cap build via inherited workflow"
bash cap/build.sh
BUILD_EXIT=$?
echo "build exit: $BUILD_EXIT"
rm -rf /tmp/cap-bundle && mkdir -p /tmp/cap-bundle
cp cap/Cap-unsigned.ipa /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-sim.png /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-home.png /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-sim.log /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-tests.log /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-build.log /tmp/cap-bundle/ 2>/dev/null || true
cp /tmp/cap-selftest.log /tmp/cap-bundle/ 2>/dev/null || true
if [ $BUILD_EXIT -ne 0 ]; then echo "BUILD FAILED - DO NOT INSTALL" > /tmp/cap-bundle/BUILD-FAILED.txt; fi
ROOT="$PWD"; (cd /tmp/cap-bundle && zip -r "$ROOT/jarvis-pop/JarvisPop-unsigned.ipa" .)
ls -lh jarvis-pop/JarvisPop-unsigned.ipa
if [ $BUILD_EXIT -ne 0 ]; then echo "::error::Cap build failed exit $BUILD_EXIT - logs bundled, DO NOT INSTALL"; exit 0; fi
exit $BUILD_EXIT
