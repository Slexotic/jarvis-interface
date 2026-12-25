#!/bin/bash
# On the jarvis-edit branch only: the inherited Jarvis Pop workflow calls this
# script, so build AE (AfterEdit) instead and place the .ipa where that workflow
# uploads it from. The jarvis-pop branch keeps its own original script.
# Always publishes build log (+ .ipa/screenshot when present) to the
# jarvis-edit-ipa branch, since Actions logs need admin auth to download.
cd "$(dirname "$0")/.."
echo "AE (AfterEdit) build via inherited workflow"
bash jarvis-edit/build.sh
BUILD_EXIT=$?
echo "build exit: $BUILD_EXIT"
if [ -f jarvis-edit/AE-unsigned.ipa ]; then
  cp jarvis-edit/AE-unsigned.ipa jarvis-pop/JarvisPop-unsigned.ipa
  cp jarvis-edit/AE-unsigned.ipa /tmp/AE-unsigned.ipa
fi
set +e
git config user.name "github-actions"
git config user.email "actions@github.com"
git fetch origin jarvis-edit-ipa
git checkout -B jarvis-edit-ipa origin/jarvis-edit-ipa 2>/dev/null || git checkout --orphan jarvis-edit-ipa
git rm -rf . >/dev/null 2>&1
cp /tmp/AE-unsigned.ipa AE-unsigned.ipa 2>/dev/null
cp /tmp/ae-sim.png ae-sim.png 2>/dev/null
cp /tmp/ae-sim.log ae-sim.log 2>/dev/null
cp /tmp/ae-build.log ae-build.log 2>/dev/null
git add -A
git commit -m "AE build artifacts (exit $BUILD_EXIT)"
git push origin jarvis-edit-ipa
echo "publish step done (best effort)"
exit $BUILD_EXIT
