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
if [ "$BUILD_EXIT" != "0" ]; then
  echo "::error::AE build failed exit $BUILD_EXIT - logs bundled in artifact for diagnosis, DO NOT INSTALL"
  # Bundle logs even without ipa so failure is inspectable; exit 0 so
  # upload-artifact runs. Green job != verified: check logs first.
  rm -rf /tmp/ae-bundle && mkdir -p /tmp/ae-bundle
  cp /tmp/ae-sim.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-tests.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-selftest.log /tmp/ae-bundle/ 2>/dev/null || true
  cp /tmp/ae-build.log /tmp/ae-bundle/ 2>/dev/null || true
  cp jarvis-edit/AE-unsigned.ipa /tmp/ae-bundle/ 2>/dev/null || true
  echo "BUILD FAILED exit $BUILD_EXIT" > /tmp/ae-bundle/BUILD-FAILED.txt
  (cd /tmp/ae-bundle && zip -r "$OLDPWD/jarvis-pop/JarvisPop-unsigned.ipa" .)
fi
exit 0
