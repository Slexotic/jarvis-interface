#!/bin/bash
# On the jarvis-edit branch only: the inherited Jarvis Pop workflow calls this
# script, so build AE (AfterEdit) instead and place the .ipa where that workflow
# uploads it from. The jarvis-pop branch keeps its own original script.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "AE (AfterEdit) build via inherited workflow"
bash jarvis-edit/build.sh
cp jarvis-edit/AE-unsigned.ipa jarvis-pop/JarvisPop-unsigned.ipa
cp jarvis-edit/AE-unsigned.ipa /tmp/AE-unsigned.ipa
# Best-effort: publish the .ipa to the jarvis-edit-ipa branch so it can be
# downloaded without artifact auth. Failure here must not fail the build.
set +e
git config user.name "github-actions"
git config user.email "actions@github.com"
git fetch origin jarvis-edit-ipa
git checkout -B jarvis-edit-ipa origin/jarvis-edit-ipa 2>/dev/null || git checkout --orphan jarvis-edit-ipa
git rm -rf . >/dev/null 2>&1
cp /tmp/AE-unsigned.ipa AE-unsigned.ipa
cp /tmp/ae-sim.png ae-sim.png 2>/dev/null || true
cp /tmp/ae-sim.log ae-sim.log 2>/dev/null || true
git add AE-unsigned.ipa ae-sim.png ae-sim.log 2>/dev/null || git add AE-unsigned.ipa
git commit -m "AE unsigned IPA build"
git push origin jarvis-edit-ipa
echo "publish step done (best effort)"
exit 0
