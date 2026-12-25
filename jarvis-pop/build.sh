#!/bin/bash
# On the ae-capcut branch only: the inherited Jarvis Pop workflow calls
# this script, so build AE Cap (CapCut-look copy of AE) instead. The
# artifact file JarvisPop-unsigned.ipa is a zip bundle containing
# AE-Cap-unsigned.ipa plus test evidence (unit-test log, simulator
# screenshots + log, build log). Unzip it to get the installable
# AE-Cap-unsigned.ipa. Original AE lives on branch jarvis-edit, untouched.
cd "$(dirname "$0")/.."
echo "AE Cap build via inherited workflow"
bash ae-capcut/build.sh
BUILD_EXIT=$?
echo "build exit: $BUILD_EXIT"
if [ -f ae-capcut/AE-Cap-unsigned.ipa ]; then
  rm -rf /tmp/aecap-bundle && mkdir -p /tmp/aecap-bundle
  cp ae-capcut/AE-Cap-unsigned.ipa /tmp/aecap-bundle/
  cp /tmp/aecap-sim.png /tmp/aecap-bundle/ 2>/dev/null || true
  cp /tmp/aecap-home.png /tmp/aecap-bundle/ 2>/dev/null || true
  cp /tmp/aecap-sim.log /tmp/aecap-bundle/ 2>/dev/null || true
  cp /tmp/aecap-tests.log /tmp/aecap-bundle/ 2>/dev/null || true
  cp /tmp/aecap-build.log /tmp/aecap-bundle/ 2>/dev/null || true
  cp /tmp/ae-selftest.log /tmp/aecap-bundle/ 2>/dev/null || true
  if [ $BUILD_EXIT -ne 0 ]; then echo "BUILD FAILED if [ $BUILD_EXIT -ne 0 ] && [ -f jarvis-pop/JarvisPop-unsigned.ipa ]; then echo "::error::AE Cap build failed exit $BUILD_EXIT - logs/IPA bundled in artifact, DO NOT INSTALL"; exit 0; fi
exit $BUILD_EXIT - DO NOT INSTALL" > /tmp/aecap-bundle/BUILD-FAILED.txt; fi
  ROOT="$PWD"; (cd /tmp/aecap-bundle && zip -r "$ROOT/jarvis-pop/JarvisPop-unsigned.ipa" .)
  ls -lh jarvis-pop/JarvisPop-unsigned.ipa
fi
if [ $BUILD_EXIT -eq 0 ] && [ ! -f jarvis-pop/JarvisPop-unsigned.ipa ]; then echo "::error::bundle missing after successful build"; exit 1; fi
if [ $BUILD_EXIT -ne 0 ] && [ -f jarvis-pop/JarvisPop-unsigned.ipa ]; then echo "::error::AE Cap build failed exit $BUILD_EXIT - logs/IPA bundled in artifact, DO NOT INSTALL"; exit 0; fi
exit $BUILD_EXIT
