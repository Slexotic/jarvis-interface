#!/bin/bash
# On the jarvis-edit branch only: the inherited Jarvis Pop workflow calls
# this script, so build AE (AfterEdit) instead. The artifact file
# JarvisPop-unsigned.ipa is a zip bundle containing AE-unsigned.ipa plus
# test evidence (unit-test log, simulator screenshot + log, build log),
# so verification can be inspected, not just claimed. Unzip it to get
# the installable AE-unsigned.ipa.
cd "$(dirname "$0")/.."
echo "AE (AfterEdit) build via inherited workflow"
bash jarvis-edit/build.sh
BUILD_EXIT=$?
echo "build exit: $BUILD_EXIT"
if [ -f jarvis-edit/AE-unsigned.ipa ]; then
  rm -rf /tmp/ae-bundle && mkdir -p /tmp/ae-bundle
  cp jarvis-edit/AE-unsigned.ipa /tmp/ae-bundle/
  cp /tmp/ae-sim.png /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-home.png /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-sim.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-tests.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-selftest.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-build.log /tmp/ae-bundle/ 2>/dev/null || true
  (cd /tmp/ae-bundle && zip -r "$OLDPWD/jarvis-pop/JarvisPop-unsigned.ipa" .)
  ls -lh jarvis-pop/JarvisPop-unsigned.ipa
fi
exit $BUILD_EXIT
