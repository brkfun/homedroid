#!/usr/bin/env bash
set -euo pipefail
mkdir -p dl out
HV="${HD_RELEASE:-v0.9.8.1-beta}"
HB="https://github.com/sudiptacmd/homedroid/releases/download/${HV}"
HA="homedroid-${HV#v}-x86_64.apk"
curl -fsSL -o dl/hd-release.apk "${HB}/${HA}"
curl -fsSL -o dl/hd.sums "${HB}/SHA256SUMS"
want=$(grep " \*\?${HA}\$" dl/hd.sums | awk '{print $1}')
got=$(sha256sum dl/hd-release.apk | awk '{print $1}')
[ -n "$want" ] && [ "$want" = "$got" ] || { echo "homedroid release sha mismatch"; exit 1; }
echo "homedroid ${HV} x86_64 release sha256 ok ${got}" | tee out/natives.txt
J=hd/app/src/main/jniLibs/x86_64
mkdir -p "$J"
unzip -q -o -j dl/hd-release.apk 'lib/x86_64/*' -d "$J"
ls -l "$J" | tee -a out/natives.txt
git -C hd log -1 --format='branch head %H %s' | tee -a out/natives.txt
git -C hd diff --stat origin/HEAD...HEAD 2>/dev/null | tail -1 | tee -a out/natives.txt || true
